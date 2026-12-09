package adapter

import (
	"bufio"
	"context"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"sync"
	"time"

	"github.com/pocketide/pocketide/bridge/internal/models"
	"github.com/pocketide/pocketide/bridge/internal/policy"
	"github.com/pocketide/pocketide/bridge/internal/workspace"
	"github.com/pocketide/pocketide/protocol/codec"
	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
)

type cliSession struct {
	sid           string
	chatID        string
	workspaceID   string
	workspacePath string
	model         string
	mode          pb.AgentMode
	effort        string
	cancelRun     context.CancelFunc
	queue         []string
	active        bool
}

type pendingApproval struct {
	requestID     string
	sid           string
	workspacePath string
	toolName      string
	command       string
	decisionCh    chan approvalOutcome
}

type approvalOutcome struct {
	decision pb.PermissionDecision
	scope    pb.ApprovalScope
	reason   string
}

// CursorCliAdapter implements AgentAdapter against Cursor CLI (`agent -p --output-format stream-json --stream-partial-output`),
// with first-class support for custom OpenAI-compatible model endpoints and bridge-enforced tool approvals.
type CursorCliAdapter struct {
	workspaces *workspace.Manager
	models     *models.Registry
	policy     *policy.Engine
	emit       func(sid string, env *pb.Envelope)

	mu        sync.Mutex
	sessions  map[string]*cliSession
	approvals map[string]*pendingApproval
}

func NewCursorCliAdapter(
	ws *workspace.Manager,
	reg *models.Registry,
	pol *policy.Engine,
	emit func(sid string, env *pb.Envelope),
) *CursorCliAdapter {
	return &CursorCliAdapter{
		workspaces: ws,
		models:     reg,
		policy:     pol,
		emit:       emit,
		sessions:   map[string]*cliSession{},
		approvals:  map[string]*pendingApproval{},
	}
}

func (a *CursorCliAdapter) Name() string { return "cursor-cli" }

func (a *CursorCliAdapter) Capabilities() Capabilities {
	return Capabilities{
		StreamingDeltas:     true,
		ThinkingDeltas:      true,
		InteractiveApproval: true,
		WorktreeSessions:    true,
		CloudHandoff:        true,
		SupportedModes: []pb.AgentMode{
			pb.AgentMode_AGENT_MODE_ASK,
			pb.AgentMode_AGENT_MODE_PLAN,
			pb.AgentMode_AGENT_MODE_AUTO,
			pb.AgentMode_AGENT_MODE_MANUAL_APPROVE,
		},
	}
}

func (a *CursorCliAdapter) ListWorkspaces(_ context.Context) ([]*pb.WorkspaceInfo, error) {
	return a.workspaces.ListWorkspaces(), nil
}

func (a *CursorCliAdapter) ListModels(_ context.Context) ([]*pb.ModelInfo, error) {
	return a.models.List(), nil
}

func (a *CursorCliAdapter) StartSession(ctx context.Context, req StartSessionRequest) (string, error) {
	wsPath := req.WorkspacePath
	wsName := req.WorkspaceID
	if wsPath == "" && req.WorkspaceID != "" {
		if p, err := a.workspaces.WorkspacePath(req.WorkspaceID); err == nil {
			wsPath = p
		}
	}
	if req.CreateWorktree && req.WorkspaceID != "" {
		branch := req.Branch
		if branch == "" {
			branch = fmt.Sprintf("pocketide/%d", time.Now().Unix())
		}
		if wt, err := a.workspaces.CreateWorktree(ctx, req.WorkspaceID, branch); err == nil {
			wsPath = wt
		}
	}

	sid := fmt.Sprintf("s_%d", time.Now().UnixNano()%10_000_000)
	modelID := req.Model
	if modelID == "" {
		modelID = "composer-2.5"
	}
	mode := req.Mode
	if mode == pb.AgentMode_AGENT_MODE_UNSPECIFIED {
		mode = pb.AgentMode_AGENT_MODE_MANUAL_APPROVE
	}

	sess := &cliSession{
		sid:           sid,
		workspaceID:   req.WorkspaceID,
		workspacePath: wsPath,
		model:         modelID,
		mode:          mode,
		effort:        req.ReasoningEffort,
	}
	a.mu.Lock()
	a.sessions[sid] = sess
	a.mu.Unlock()

	title := strings.TrimSpace(req.Prompt)
	if len(title) > 56 {
		title = title[:56]
	}
	if title == "" {
		title = "New Cursor Session"
	}

	a.emit(sid, &pb.Envelope{
		V:        codec.ProtocolVersion,
		Sid:      sid,
		Type:     "session.started",
		TsOrigin: time.Now().UnixMilli(),
		Payload: &pb.Envelope_SessionStarted{
			SessionStarted: &pb.SessionStarted{
				WorkspaceId:   req.WorkspaceID,
				WorkspaceName: wsName,
				WorkspacePath: wsPath,
				Title:         title,
				Model:         modelID,
				Mode:          mode,
				Adapter:       a.Name(),
				GitBranch:     req.Branch,
			},
		},
	})

	if strings.TrimSpace(req.Prompt) != "" {
		go func() {
			_ = a.SendPrompt(context.Background(), sid, req.Prompt, req.Attachments)
		}()
	}
	return sid, nil
}

func (a *CursorCliAdapter) SendPrompt(ctx context.Context, sid string, text string, _ []*pb.Attachment) error {
	a.mu.Lock()
	sess, ok := a.sessions[sid]
	if !ok {
		a.mu.Unlock()
		return fmt.Errorf("session %s not found", sid)
	}
	if sess.active {
		sess.queue = append(sess.queue, text)
		a.mu.Unlock()
		return nil
	}
	sess.active = true
	runCtx, cancel := context.WithCancel(ctx)
	sess.cancelRun = cancel
	modelID := sess.model
	mode := sess.mode
	effort := sess.effort
	wsPath := sess.workspacePath
	chatID := sess.chatID
	a.mu.Unlock()

	defer func() {
		cancel()
		var nextPrompt string
		a.mu.Lock()
		sess.active = false
		sess.cancelRun = nil
		if len(sess.queue) > 0 {
			nextPrompt = sess.queue[0]
			sess.queue = sess.queue[1:]
		}
		a.mu.Unlock()
		if nextPrompt != "" {
			go func() { _ = a.SendPrompt(context.Background(), sid, nextPrompt, nil) }()
		}
	}()

	a.emitStatus(sid, pb.SessionState_SESSION_STATE_THINKING, "Processing prompt with "+modelID)

	// Handle explicit `/run <cmd>` through bridge policy & approval engine.
	if strings.HasPrefix(strings.TrimSpace(text), "/run ") {
		cmdStr := strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(text), "/run "))
		return a.executeGatedShell(runCtx, sess, cmdStr)
	}

	// 1. If the selected model is a custom model with an OpenAI-compatible endpoint, stream directly.
	if mInfo, keyEnv := a.models.Get(modelID); mInfo != nil && mInfo.Endpoint != "" {
		return a.runCustomModelTurn(runCtx, sid, mInfo, keyEnv, mode, effort, text)
	}

	// 2. Otherwise drive Cursor CLI (`agent -p --output-format stream-json --stream-partial-output`).
	bin := models.FindCursorCLIBinary()
	if bin == "" {
		a.emit(sid, &pb.Envelope{
			V:        codec.ProtocolVersion,
			Sid:      sid,
			Type:     "error",
			TsOrigin: time.Now().UnixMilli(),
			Payload: &pb.Envelope_Error{
				Error: &pb.ErrorEvent{
					Code:        "CURSOR_CLI_NOT_INSTALLED",
					Message:     "Cursor CLI (`agent`) is not installed on this workstation. Install it or select a Custom Model endpoint in Model Picker.",
					Recoverable: true,
					Retryable:   false,
				},
			},
		})
		a.emitStatus(sid, pb.SessionState_SESSION_STATE_ERROR, "Cursor CLI not found")
		return nil
	}

	args := []string{"-p", "--output-format", "stream-json", "--stream-partial-output"}
	if chatID != "" {
		args = append(args, "--resume", chatID)
	}
	if wsPath != "" {
		args = append(args, "--workspace", wsPath)
	}
	if modelID != "" && modelID != "auto" {
		args = append(args, "--model", modelID)
	}
	switch mode {
	case pb.AgentMode_AGENT_MODE_ASK:
		args = append(args, "--mode=ask")
	case pb.AgentMode_AGENT_MODE_PLAN:
		args = append(args, "--mode=plan")
	case pb.AgentMode_AGENT_MODE_AUTO:
		args = append(args, "--force")
	}
	args = append(args, text)

	cmd := exec.CommandContext(runCtx, bin, args...)
	if wsPath != "" {
		cmd.Dir = wsPath
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}

	msgID := fmt.Sprintf("m_%d", time.Now().UnixMilli())
	scanner := bufio.NewScanner(stdout)
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for scanner.Scan() {
		evs, err := ParseCursorCLILine(sid, msgID, scanner.Bytes())
		if err != nil {
			continue
		}
		for _, ev := range evs {
			a.scrubAndEmit(sid, ev)
		}
	}
	if err := cmd.Wait(); err != nil && runCtx.Err() == nil {
		a.emit(sid, &pb.Envelope{
			V:        codec.ProtocolVersion,
			Sid:      sid,
			Type:     "error",
			TsOrigin: time.Now().UnixMilli(),
			Payload: &pb.Envelope_Error{
				Error: &pb.ErrorEvent{
					Code:        "CLI_EXIT_ERROR",
					Message:     fmt.Sprintf("Cursor CLI exited with error: %v", err),
					Recoverable: true,
				},
			},
		})
		a.emitStatus(sid, pb.SessionState_SESSION_STATE_ERROR, "Agent exited with error")
	}
	return nil
}

func (a *CursorCliAdapter) runCustomModelTurn(
	ctx context.Context,
	sid string,
	model *pb.ModelInfo,
	apiKeyEnv string,
	mode pb.AgentMode,
	effort string,
	prompt string,
) error {
	apiKey := ""
	if apiKeyEnv != "" {
		apiKey = os.Getenv(apiKeyEnv)
	}
	if apiKey == "" {
		apiKey = os.Getenv("POCKETIDE_CUSTOM_API_KEY")
	}
	if apiKey == "" {
		apiKey = os.Getenv("OPENCODEX_API_KEY")
	}
	msgID := fmt.Sprintf("m_%d", time.Now().UnixMilli())
	started := time.Now()
	sys := fmt.Sprintf("You are PocketIDE's coding assistant operating in %s mode on custom model %s.", mode.String(), model.DisplayName)
	full, err := models.StreamOpenAICompatible(ctx, model, apiKey, sys, prompt, effort, func(chunk string) {
		a.scrubAndEmit(sid, &pb.Envelope{
			V:        codec.ProtocolVersion,
			Sid:      sid,
			Type:     "message.delta",
			TsOrigin: time.Now().UnixMilli(),
			Payload: &pb.Envelope_MessageDelta{
				MessageDelta: &pb.MessageDelta{MessageId: msgID, Role: "assistant", Text: chunk},
			},
		})
	})
	if err != nil {
		a.emit(sid, &pb.Envelope{
			V:        codec.ProtocolVersion,
			Sid:      sid,
			Type:     "error",
			TsOrigin: time.Now().UnixMilli(),
			Payload: &pb.Envelope_Error{
				Error: &pb.ErrorEvent{
					Code:        "CUSTOM_MODEL_ERROR",
					Message:     err.Error(),
					Recoverable: true,
					Retryable:   true,
				},
			},
		})
		a.emitStatus(sid, pb.SessionState_SESSION_STATE_ERROR, "Custom model error")
		return err
	}
	a.scrubAndEmit(sid, &pb.Envelope{
		V:        codec.ProtocolVersion,
		Sid:      sid,
		Type:     "message.done",
		TsOrigin: time.Now().UnixMilli(),
		Payload: &pb.Envelope_MessageDone{
			MessageDone: &pb.MessageDone{
				MessageId:  msgID,
				Role:       "assistant",
				FullText:   full,
				Model:      model.Id,
				DurationMs: uint64(time.Since(started).Milliseconds()),
				StopReason: "end_turn",
			},
		},
	})
	a.emitStatus(sid, pb.SessionState_SESSION_STATE_DONE, "Completed")
	return nil
}

// RequestPermission blocks until the phone responds or approval timeout expires (used by both `/run` and `.cursor/hooks.json` IPC).
func (a *CursorCliAdapter) RequestPermission(ctx context.Context, sid, wsPath, toolName, title, command, diffPreview string) (pb.PermissionDecision, pb.ApprovalScope, string, error) {
	pre, preReason := a.policy.EvaluatePreApproval(sid, wsPath, toolName, command)
	if pre == "allow" {
		return pb.PermissionDecision_PERMISSION_DECISION_APPROVE, pb.ApprovalScope_APPROVAL_SCOPE_ONCE, preReason, nil
	}
	if pre == "deny" {
		return pb.PermissionDecision_PERMISSION_DECISION_DENY, pb.ApprovalScope_APPROVAL_SCOPE_ONCE, preReason, nil
	}

	risk, riskReason := policy.ClassifyRisk(toolName, command)
	reqID := fmt.Sprintf("perm_%d", time.Now().UnixNano()%1_000_000)
	timeoutSec := a.policy.Rules().ApprovalTimeoutSec
	expires := time.Now().Add(time.Duration(timeoutSec) * time.Second)

	pa := &pendingApproval{
		requestID:     reqID,
		sid:           sid,
		workspacePath: wsPath,
		toolName:      toolName,
		command:       command,
		decisionCh:    make(chan approvalOutcome, 1),
	}
	a.mu.Lock()
	a.approvals[reqID] = pa
	a.mu.Unlock()
	defer func() {
		a.mu.Lock()
		delete(a.approvals, reqID)
		a.mu.Unlock()
	}()

	a.emitStatus(sid, pb.SessionState_SESSION_STATE_WAITING_APPROVAL, title)
	a.emit(sid, &pb.Envelope{
		V:        codec.ProtocolVersion,
		Sid:      sid,
		Type:     "permission.requested",
		TsOrigin: time.Now().UnixMilli(),
		Payload: &pb.Envelope_PermissionRequested{
			PermissionRequested: &pb.PermissionRequested{
				RequestId:         reqID,
				ToolName:          toolName,
				Title:             title,
				Summary:           command,
				RiskLevel:         risk,
				RiskReason:        riskReason,
				Command:           command,
				DiffPreview:       diffPreview,
				AllowedScopes:     policy.AllowedScopesForRisk(risk),
				ExpiresAtMs:       expires.UnixMilli(),
				RequiresBiometric: risk == pb.RiskLevel_RISK_LEVEL_DESTRUCTIVE || risk == pb.RiskLevel_RISK_LEVEL_NETWORK,
			},
		},
	})

	timer := time.NewTimer(time.Duration(timeoutSec) * time.Second)
	defer timer.Stop()
	select {
	case out := <-pa.decisionCh:
		return out.decision, out.scope, out.reason, nil
	case <-timer.C:
		a.emit(sid, &pb.Envelope{
			V:        codec.ProtocolVersion,
			Sid:      sid,
			Type:     "permission.resolved",
			TsOrigin: time.Now().UnixMilli(),
			Payload: &pb.Envelope_PermissionResolved{
				PermissionResolved: &pb.PermissionResolved{
					RequestId:  reqID,
					Decision:   pb.PermissionDecision_PERMISSION_DECISION_DENY,
					Scope:      pb.ApprovalScope_APPROVAL_SCOPE_ONCE,
					ResolvedBy: "timeout",
					Reason:     "Approval request expired",
				},
			},
		})
		return pb.PermissionDecision_PERMISSION_DECISION_DENY, pb.ApprovalScope_APPROVAL_SCOPE_ONCE, "timeout", nil
	case <-ctx.Done():
		return pb.PermissionDecision_PERMISSION_DECISION_DENY, pb.ApprovalScope_APPROVAL_SCOPE_ONCE, "cancelled", ctx.Err()
	}
}

func (a *CursorCliAdapter) executeGatedShell(ctx context.Context, sess *cliSession, command string) error {
	decision, _, reason, err := a.RequestPermission(ctx, sess.sid, sess.workspacePath, "shell", "Run shell command", command, "")
	if err != nil {
		return err
	}
	if decision != pb.PermissionDecision_PERMISSION_DECISION_APPROVE {
		a.emitStatus(sess.sid, pb.SessionState_SESSION_STATE_DONE, "Command denied: "+reason)
		return nil
	}
	a.emitStatus(sess.sid, pb.SessionState_SESSION_STATE_RUNNING_TOOL, "Running "+command)
	termID := fmt.Sprintf("term_%d", time.Now().UnixMilli())
	var buf strings.Builder
	started := time.Now()
	err = a.workspaces.RunCommand(ctx, sess.workspaceID, termID, command, func(chunk []byte, isStderr bool) {
		buf.Write(chunk)
		a.emit(sess.sid, &pb.Envelope{
			V:        codec.ProtocolVersion,
			Sid:      sess.sid,
			Type:     "terminal.data",
			TsOrigin: time.Now().UnixMilli(),
			Payload: &pb.Envelope_TerminalData{
				TerminalData: &pb.TerminalData{TerminalId: termID, Title: command, Data: chunk, IsStderr: isStderr},
			},
		})
	})
	dur := uint64(time.Since(started).Milliseconds())
	if strings.Contains(command, "go test") {
		a.emit(sess.sid, &pb.Envelope{
			V:        codec.ProtocolVersion,
			Sid:      sess.sid,
			Type:     "test.result",
			TsOrigin: time.Now().UnixMilli(),
			Payload:  &pb.Envelope_TestResult{TestResult: workspace.ParseGoTestOutput(command, buf.String(), dur)},
		})
	}
	if err != nil {
		a.emitStatus(sess.sid, pb.SessionState_SESSION_STATE_ERROR, err.Error())
		return err
	}
	a.emitStatus(sess.sid, pb.SessionState_SESSION_STATE_DONE, "Command completed")
	return nil
}

func (a *CursorCliAdapter) Interrupt(_ context.Context, sid string) error {
	a.mu.Lock()
	sess, ok := a.sessions[sid]
	if ok && sess.cancelRun != nil {
		sess.cancelRun()
	}
	a.mu.Unlock()
	if ok {
		a.emitStatus(sid, pb.SessionState_SESSION_STATE_STOPPED, "Interrupted by user")
	}
	return nil
}

func (a *CursorCliAdapter) RespondPermission(_ context.Context, sid, requestID string, decision pb.PermissionDecision, scope pb.ApprovalScope, reason string) error {
	a.mu.Lock()
	pa, ok := a.approvals[requestID]
	a.mu.Unlock()
	if !ok {
		return fmt.Errorf("approval request %s not found or expired", requestID)
	}
	if err := a.policy.ValidateApprovalDecision(pa.sid, pa.workspacePath, pa.toolName, pa.command, decision, scope); err != nil {
		return err
	}
	select {
	case pa.decisionCh <- approvalOutcome{decision: decision, scope: scope, reason: reason}:
	default:
	}
	a.emit(pa.sid, &pb.Envelope{
		V:        codec.ProtocolVersion,
		Sid:      pa.sid,
		Type:     "permission.resolved",
		TsOrigin: time.Now().UnixMilli(),
		Payload: &pb.Envelope_PermissionResolved{
			PermissionResolved: &pb.PermissionResolved{
				RequestId:  requestID,
				Decision:   decision,
				Scope:      scope,
				ResolvedBy: "phone",
				Reason:     reason,
			},
		},
	})
	return nil
}

func (a *CursorCliAdapter) SetMode(_ context.Context, sid string, mode pb.AgentMode) error {
	a.mu.Lock()
	if sess, ok := a.sessions[sid]; ok {
		sess.mode = mode
	}
	a.mu.Unlock()
	return nil
}

func (a *CursorCliAdapter) SetModel(_ context.Context, sid string, modelID string) error {
	a.mu.Lock()
	if sess, ok := a.sessions[sid]; ok {
		sess.model = modelID
	}
	a.mu.Unlock()
	return nil
}

func (a *CursorCliAdapter) Events(_ context.Context, _ string, _ uint64) (<-chan *pb.Envelope, error) {
	ch := make(chan *pb.Envelope)
	close(ch)
	return ch, nil
}

func (a *CursorCliAdapter) emitStatus(sid string, st pb.SessionState, detail string) {
	a.emit(sid, &pb.Envelope{
		V:        codec.ProtocolVersion,
		Sid:      sid,
		Type:     "session.status",
		TsOrigin: time.Now().UnixMilli(),
		Payload: &pb.Envelope_SessionStatus{
			SessionStatus: &pb.SessionStatusEvent{State: st, Detail: detail},
		},
	})
}

func (a *CursorCliAdapter) scrubAndEmit(sid string, env *pb.Envelope) {
	if md := env.GetMessageDelta(); md != nil {
		md.Text = policy.RedactSecrets(md.Text)
	}
	if done := env.GetMessageDone(); done != nil {
		done.FullText = policy.RedactSecrets(done.FullText)
	}
	a.emit(sid, env)
}
