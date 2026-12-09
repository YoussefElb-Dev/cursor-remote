package adapter

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os/exec"
	"sync"
	"sync/atomic"
	"time"

	"github.com/pocketide/pocketide/bridge/internal/models"
	"github.com/pocketide/pocketide/protocol/codec"
	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
)

// AcpAdapter speaks Agent Client Protocol (JSON-RPC 2.0 over stdio) with `agent acp`
// or any ACP-compatible coding agent.
type AcpAdapter struct {
	emit func(sid string, env *pb.Envelope)

	mu       sync.Mutex
	sessions map[string]*acpProcess
	nextID   atomic.Int64
}

type acpProcess struct {
	sid    string
	cmd    *exec.Cmd
	stdin  io.WriteCloser
	cancel context.CancelFunc
}

func NewAcpAdapter(emit func(sid string, env *pb.Envelope)) *AcpAdapter {
	return &AcpAdapter{
		emit:     emit,
		sessions: map[string]*acpProcess{},
	}
}

func (a *AcpAdapter) Name() string { return "cursor-acp" }

func (a *AcpAdapter) Capabilities() Capabilities {
	return Capabilities{
		StreamingDeltas:     true,
		ThinkingDeltas:      true,
		InteractiveApproval: true,
		WorktreeSessions:    true,
		SupportedModes: []pb.AgentMode{
			pb.AgentMode_AGENT_MODE_ASK,
			pb.AgentMode_AGENT_MODE_PLAN,
			pb.AgentMode_AGENT_MODE_AUTO,
			pb.AgentMode_AGENT_MODE_MANUAL_APPROVE,
		},
	}
}

func (a *AcpAdapter) ListWorkspaces(_ context.Context) ([]*pb.WorkspaceInfo, error) { return nil, nil }
func (a *AcpAdapter) ListModels(_ context.Context) ([]*pb.ModelInfo, error)         { return nil, nil }

func (a *AcpAdapter) StartSession(ctx context.Context, req StartSessionRequest) (string, error) {
	bin := models.FindCursorCLIBinary()
	if bin == "" {
		return "", fmt.Errorf("Cursor CLI (`agent acp`) is not installed")
	}
	sid := fmt.Sprintf("acp_%d", time.Now().UnixNano()%1_000_000)
	cctx, cancel := context.WithCancel(ctx)
	cmd := exec.CommandContext(cctx, bin, "acp")
	if req.WorkspacePath != "" {
		cmd.Dir = req.WorkspacePath
	}
	stdin, err := cmd.StdinPipe()
	if err != nil {
		cancel()
		return "", err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		cancel()
		return "", err
	}
	if err := cmd.Start(); err != nil {
		cancel()
		return "", err
	}
	proc := &acpProcess{sid: sid, cmd: cmd, stdin: stdin, cancel: cancel}
	a.mu.Lock()
	a.sessions[sid] = proc
	a.mu.Unlock()

	go a.readLoop(sid, stdout)
	_ = a.sendJSONRPC(proc, "initialize", map[string]any{
		"protocolVersion": 1,
		"clientInfo":      map[string]string{"name": "pocketide-bridge", "version": "1.0.0"},
	})
	if req.Prompt != "" {
		_ = a.SendPrompt(ctx, sid, req.Prompt, req.Attachments)
	}
	return sid, nil
}

func (a *AcpAdapter) SendPrompt(_ context.Context, sid string, text string, _ []*pb.Attachment) error {
	a.mu.Lock()
	proc, ok := a.sessions[sid]
	a.mu.Unlock()
	if !ok {
		return fmt.Errorf("acp session %s not found", sid)
	}
	return a.sendJSONRPC(proc, "session/prompt", map[string]any{
		"sessionId": sid,
		"prompt":    []map[string]string{{"type": "text", "text": text}},
	})
}

func (a *AcpAdapter) Interrupt(_ context.Context, sid string) error {
	a.mu.Lock()
	proc, ok := a.sessions[sid]
	a.mu.Unlock()
	if !ok {
		return nil
	}
	_ = a.sendJSONRPC(proc, "session/cancel", map[string]any{"sessionId": sid})
	return nil
}

func (a *AcpAdapter) RespondPermission(_ context.Context, sid, requestID string, decision pb.PermissionDecision, _ pb.ApprovalScope, _ string) error {
	a.mu.Lock()
	proc, ok := a.sessions[sid]
	a.mu.Unlock()
	if !ok {
		return nil
	}
	choice := "reject_once"
	if decision == pb.PermissionDecision_PERMISSION_DECISION_APPROVE {
		choice = "allow_once"
	}
	return a.sendJSONRPC(proc, "session/permission_response", map[string]any{
		"requestId": requestID,
		"outcome":   choice,
	})
}

func (a *AcpAdapter) SetMode(_ context.Context, _ string, _ pb.AgentMode) error { return nil }
func (a *AcpAdapter) SetModel(_ context.Context, _ string, _ string) error      { return nil }
func (a *AcpAdapter) Events(_ context.Context, _ string, _ uint64) (<-chan *pb.Envelope, error) {
	ch := make(chan *pb.Envelope)
	close(ch)
	return ch, nil
}

func (a *AcpAdapter) sendJSONRPC(proc *acpProcess, method string, params any) error {
	id := a.nextID.Add(1)
	msg := map[string]any{
		"jsonrpc": "2.0",
		"id":      id,
		"method":  method,
		"params":  params,
	}
	b, err := json.Marshal(msg)
	if err != nil {
		return err
	}
	_, err = proc.stdin.Write(append(b, '\n'))
	return err
}

func (a *AcpAdapter) readLoop(sid string, r io.Reader) {
	scanner := bufio.NewScanner(r)
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)
	msgID := fmt.Sprintf("acp_m_%d", time.Now().UnixMilli())
	for scanner.Scan() {
		var rpc struct {
			Method string          `json:"method"`
			Params json.RawMessage `json:"params"`
		}
		if err := json.Unmarshal(scanner.Bytes(), &rpc); err != nil {
			continue
		}
		if rpc.Method == "session/update" {
			var upd struct {
				Text string `json:"text"`
			}
			if err := json.Unmarshal(rpc.Params, &upd); err == nil && upd.Text != "" {
				a.emit(sid, &pb.Envelope{
					V:        codec.ProtocolVersion,
					Sid:      sid,
					Type:     "message.delta",
					TsOrigin: time.Now().UnixMilli(),
					Payload: &pb.Envelope_MessageDelta{
						MessageDelta: &pb.MessageDelta{MessageId: msgID, Role: "assistant", Text: upd.Text},
					},
				})
			}
		}
	}
}
