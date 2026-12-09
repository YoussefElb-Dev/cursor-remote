package adapter

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"time"

	"github.com/pocketide/pocketide/protocol/codec"
	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
)

// CursorCloudAdapter (Phase 2, F093/F042) drives Cursor Cloud Agents API v1 (`https://api.cursor.com/v1/agents`)
// with SSE live streaming (`/runs/{runId}/stream`) and mid-run steering (`delivery: "steer"`).
type CursorCloudAdapter struct {
	baseURL string
	apiKey  string
	client  *http.Client
	emit    func(sid string, env *pb.Envelope)
}

func NewCursorCloudAdapter(apiKey string, emit func(sid string, env *pb.Envelope)) *CursorCloudAdapter {
	if apiKey == "" {
		apiKey = os.Getenv("CURSOR_API_KEY")
	}
	return &CursorCloudAdapter{
		baseURL: "https://api.cursor.com",
		apiKey:  apiKey,
		client:  &http.Client{Timeout: 30 * time.Second},
		emit:    emit,
	}
}

func (c *CursorCloudAdapter) Name() string { return "cursor-cloud" }

func (c *CursorCloudAdapter) Capabilities() Capabilities {
	return Capabilities{
		StreamingDeltas:     true,
		ThinkingDeltas:      true,
		InteractiveApproval: false,
		WorktreeSessions:    false,
		CloudHandoff:        true,
		SupportedModes:      []pb.AgentMode{pb.AgentMode_AGENT_MODE_AUTO, pb.AgentMode_AGENT_MODE_PLAN},
	}
}

func (c *CursorCloudAdapter) ListWorkspaces(_ context.Context) ([]*pb.WorkspaceInfo, error) { return nil, nil }
func (c *CursorCloudAdapter) ListModels(_ context.Context) ([]*pb.ModelInfo, error)         { return nil, nil }

func (c *CursorCloudAdapter) StartSession(ctx context.Context, req StartSessionRequest) (string, error) {
	if c.apiKey == "" {
		return "", fmt.Errorf("CURSOR_API_KEY is required for Cursor Cloud Agents")
	}
	payload := map[string]any{
		"prompt": map[string]any{"text": req.Prompt},
		"model":  req.Model,
	}
	body, _ := json.Marshal(payload)
	hReq, err := http.NewRequestWithContext(ctx, http.MethodPost, c.baseURL+"/v1/agents", bytes.NewReader(body))
	if err != nil {
		return "", err
	}
	hReq.Header.Set("Authorization", "Bearer "+c.apiKey)
	hReq.Header.Set("Content-Type", "application/json")
	resp, err := c.client.Do(hReq)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return "", fmt.Errorf("cursor cloud API HTTP %d: %s", resp.StatusCode, strings.TrimSpace(string(msg)))
	}
	var created struct {
		ID    string `json:"id"`
		RunID string `json:"runId"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&created); err != nil {
		return "", err
	}
	if created.ID != "" && created.RunID != "" {
		go c.streamRunSSE(context.Background(), created.ID, created.RunID)
	}
	return created.ID, nil
}

func (c *CursorCloudAdapter) SendPrompt(ctx context.Context, sid string, text string, _ []*pb.Attachment) error {
	if c.apiKey == "" {
		return fmt.Errorf("CURSOR_API_KEY not configured")
	}
	payload := map[string]any{"prompt": map[string]any{"text": text}, "delivery": "steer"}
	body, _ := json.Marshal(payload)
	hReq, err := http.NewRequestWithContext(ctx, http.MethodPost, fmt.Sprintf("%s/v1/agents/%s/runs", c.baseURL, sid), bytes.NewReader(body))
	if err != nil {
		return err
	}
	hReq.Header.Set("Authorization", "Bearer "+c.apiKey)
	hReq.Header.Set("Content-Type", "application/json")
	resp, err := c.client.Do(hReq)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		return fmt.Errorf("cloud follow-up HTTP %d", resp.StatusCode)
	}
	return nil
}

func (c *CursorCloudAdapter) Interrupt(ctx context.Context, sid string) error {
	if c.apiKey == "" {
		return nil
	}
	hReq, _ := http.NewRequestWithContext(ctx, http.MethodPost, fmt.Sprintf("%s/v0/agents/%s/stop", c.baseURL, sid), nil)
	hReq.Header.Set("Authorization", "Bearer "+c.apiKey)
	resp, err := c.client.Do(hReq)
	if resp != nil {
		_ = resp.Body.Close()
	}
	return err
}

func (c *CursorCloudAdapter) RespondPermission(_ context.Context, _, _ string, _ pb.PermissionDecision, _ pb.ApprovalScope, _ string) error {
	return nil
}
func (c *CursorCloudAdapter) SetMode(_ context.Context, _ string, _ pb.AgentMode) error { return nil }
func (c *CursorCloudAdapter) SetModel(_ context.Context, _ string, _ string) error      { return nil }
func (c *CursorCloudAdapter) Events(_ context.Context, _ string, _ uint64) (<-chan *pb.Envelope, error) {
	ch := make(chan *pb.Envelope)
	close(ch)
	return ch, nil
}

func (c *CursorCloudAdapter) streamRunSSE(ctx context.Context, agentID, runID string) {
	u := fmt.Sprintf("%s/v1/agents/%s/runs/%s/stream", c.baseURL, agentID, runID)
	hReq, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return
	}
	hReq.Header.Set("Authorization", "Bearer "+c.apiKey)
	hReq.Header.Set("Accept", "text/event-stream")
	resp, err := (&http.Client{}).Do(hReq)
	if err != nil || resp.StatusCode != http.StatusOK {
		if resp != nil {
			_ = resp.Body.Close()
		}
		return
	}
	defer resp.Body.Close()
	msgID := "cloud_" + runID
	scanner := bufio.NewScanner(resp.Body)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if !strings.HasPrefix(line, "data:") {
			continue
		}
		data := strings.TrimSpace(strings.TrimPrefix(line, "data:"))
		var ev struct {
			Type string `json:"type"`
			Text string `json:"text"`
		}
		if err := json.Unmarshal([]byte(data), &ev); err == nil && ev.Text != "" {
			c.emit(agentID, &pb.Envelope{
				V:        codec.ProtocolVersion,
				Sid:      agentID,
				Type:     "message.delta",
				TsOrigin: time.Now().UnixMilli(),
				Payload:  &pb.Envelope_MessageDelta{MessageDelta: &pb.MessageDelta{MessageId: msgID, Role: "assistant", Text: ev.Text}},
			})
		}
	}
}

// ClaudeCodeAdapter (Phase 3) drives `claude -p --output-format=stream-json` behind AgentAdapter.
type ClaudeCodeAdapter struct {
	emit func(sid string, env *pb.Envelope)
}

func NewClaudeCodeAdapter(emit func(sid string, env *pb.Envelope)) *ClaudeCodeAdapter {
	return &ClaudeCodeAdapter{emit: emit}
}

func (c *ClaudeCodeAdapter) Name() string { return "claude-code" }
func (c *ClaudeCodeAdapter) Capabilities() Capabilities {
	return Capabilities{StreamingDeltas: true, ThinkingDeltas: true, InteractiveApproval: true, WorktreeSessions: true,
		SupportedModes: []pb.AgentMode{pb.AgentMode_AGENT_MODE_PLAN, pb.AgentMode_AGENT_MODE_AUTO, pb.AgentMode_AGENT_MODE_MANUAL_APPROVE}}
}
func (c *ClaudeCodeAdapter) ListWorkspaces(_ context.Context) ([]*pb.WorkspaceInfo, error) { return nil, nil }
func (c *ClaudeCodeAdapter) ListModels(_ context.Context) ([]*pb.ModelInfo, error)         { return nil, nil }
func (c *ClaudeCodeAdapter) StartSession(ctx context.Context, req StartSessionRequest) (string, error) {
	sid := fmt.Sprintf("claude_%d", time.Now().UnixNano()%1_000_000)
	go func() { _ = c.SendPrompt(ctx, sid, req.Prompt, req.Attachments) }()
	return sid, nil
}
func (c *ClaudeCodeAdapter) SendPrompt(ctx context.Context, sid string, text string, _ []*pb.Attachment) error {
	bin, err := exec.LookPath("claude")
	if err != nil {
		return fmt.Errorf("claude CLI not installed")
	}
	cmd := exec.CommandContext(ctx, bin, "-p", "--output-format=stream-json", text)
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	msgID := fmt.Sprintf("cm_%d", time.Now().UnixMilli())
	scanner := bufio.NewScanner(stdout)
	for scanner.Scan() {
		evs, _ := ParseCursorCLILine(sid, msgID, scanner.Bytes())
		for _, ev := range evs {
			c.emit(sid, ev)
		}
	}
	return cmd.Wait()
}
func (c *ClaudeCodeAdapter) Interrupt(_ context.Context, _ string) error { return nil }
func (c *ClaudeCodeAdapter) RespondPermission(_ context.Context, _, _ string, _ pb.PermissionDecision, _ pb.ApprovalScope, _ string) error {
	return nil
}
func (c *ClaudeCodeAdapter) SetMode(_ context.Context, _ string, _ pb.AgentMode) error { return nil }
func (c *ClaudeCodeAdapter) SetModel(_ context.Context, _ string, _ string) error      { return nil }
func (c *ClaudeCodeAdapter) Events(_ context.Context, _ string, _ uint64) (<-chan *pb.Envelope, error) {
	ch := make(chan *pb.Envelope)
	close(ch)
	return ch, nil
}

// CodexCliAdapter (Phase 3) drives OpenAI Codex CLI (`codex exec --json`) behind AgentAdapter.
type CodexCliAdapter struct {
	emit func(sid string, env *pb.Envelope)
}

func NewCodexCliAdapter(emit func(sid string, env *pb.Envelope)) *CodexCliAdapter {
	return &CodexCliAdapter{emit: emit}
}

func (c *CodexCliAdapter) Name() string { return "codex-cli" }
func (c *CodexCliAdapter) Capabilities() Capabilities {
	return Capabilities{StreamingDeltas: true, InteractiveApproval: true, WorktreeSessions: true,
		SupportedModes: []pb.AgentMode{pb.AgentMode_AGENT_MODE_PLAN, pb.AgentMode_AGENT_MODE_AUTO, pb.AgentMode_AGENT_MODE_MANUAL_APPROVE}}
}
func (c *CodexCliAdapter) ListWorkspaces(_ context.Context) ([]*pb.WorkspaceInfo, error) { return nil, nil }
func (c *CodexCliAdapter) ListModels(_ context.Context) ([]*pb.ModelInfo, error)         { return nil, nil }
func (c *CodexCliAdapter) StartSession(_ context.Context, _ StartSessionRequest) (string, error) {
	return fmt.Sprintf("codex_%d", time.Now().UnixNano()%1_000_000), nil
}
func (c *CodexCliAdapter) SendPrompt(ctx context.Context, sid string, text string, _ []*pb.Attachment) error {
	bin, err := exec.LookPath("codex")
	if err != nil {
		return fmt.Errorf("codex CLI not installed")
	}
	cmd := exec.CommandContext(ctx, bin, "exec", "--json", text)
	out, err := cmd.CombinedOutput()
	if err != nil {
		return err
	}
	c.emit(sid, &pb.Envelope{
		V: codec.ProtocolVersion, Sid: sid, Type: "message.done", TsOrigin: time.Now().UnixMilli(),
		Payload: &pb.Envelope_MessageDone{MessageDone: &pb.MessageDone{MessageId: "codex_1", Role: "assistant", FullText: string(out)}},
	})
	return nil
}
func (c *CodexCliAdapter) Interrupt(_ context.Context, _ string) error { return nil }
func (c *CodexCliAdapter) RespondPermission(_ context.Context, _, _ string, _ pb.PermissionDecision, _ pb.ApprovalScope, _ string) error {
	return nil
}
func (c *CodexCliAdapter) SetMode(_ context.Context, _ string, _ pb.AgentMode) error { return nil }
func (c *CodexCliAdapter) SetModel(_ context.Context, _ string, _ string) error      { return nil }
func (c *CodexCliAdapter) Events(_ context.Context, _ string, _ uint64) (<-chan *pb.Envelope, error) {
	ch := make(chan *pb.Envelope)
	close(ch)
	return ch, nil
}
