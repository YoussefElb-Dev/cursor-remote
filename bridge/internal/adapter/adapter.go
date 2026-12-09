package adapter

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"time"

	"github.com/pocketide/pocketide/protocol/codec"
	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
)

// Capabilities describes what an AgentAdapter supports so the bridge and iOS UI
// adapt cleanly across Cursor CLI, Cursor Cloud, ACP, Claude Code, and Codex.
type Capabilities struct {
	StreamingDeltas     bool
	ThinkingDeltas      bool
	InteractiveApproval bool
	WorktreeSessions    bool
	CloudHandoff        bool
	SupportedModes      []pb.AgentMode
}

type StartSessionRequest struct {
	WorkspaceID        string
	WorkspacePath      string
	Prompt             string
	Model              string
	Mode               pb.AgentMode
	ReasoningEffort    string
	CreateWorktree     bool
	Branch             string
	Attachments        []*pb.Attachment
	CustomInstructions string
}

// AgentAdapter is the single bridge boundary between PocketIDE and any coding agent.
type AgentAdapter interface {
	Name() string
	Capabilities() Capabilities
	ListWorkspaces(ctx context.Context) ([]*pb.WorkspaceInfo, error)
	ListModels(ctx context.Context) ([]*pb.ModelInfo, error)
	StartSession(ctx context.Context, req StartSessionRequest) (string, error)
	SendPrompt(ctx context.Context, sid string, text string, attachments []*pb.Attachment) error
	Interrupt(ctx context.Context, sid string) error
	RespondPermission(ctx context.Context, sid, requestID string, decision pb.PermissionDecision, scope pb.ApprovalScope, reason string) error
	SetMode(ctx context.Context, sid string, mode pb.AgentMode) error
	SetModel(ctx context.Context, sid string, modelID string) error
	Events(ctx context.Context, sid string, fromSeq uint64) (<-chan *pb.Envelope, error)
}

// ParseCursorCLILine maps a single NDJSON line from
// `agent -p --output-format stream-json --stream-partial-output`
// into zero or more normalized PocketIDE envelopes.
func ParseCursorCLILine(sid string, messageID string, line []byte) ([]*pb.Envelope, error) {
	trimmed := strings.TrimSpace(string(line))
	if trimmed == "" {
		return nil, nil
	}

	var raw struct {
		Type        string          `json:"type"`
		Subtype     string          `json:"subtype"`
		Model       string          `json:"model"`
		SessionID   string          `json:"session_id"`
		CWD         string          `json:"cwd"`
		Text        string          `json:"text"`
		TimestampMs int64           `json:"timestamp_ms"`
		CallID      string          `json:"call_id"`
		DurationMs  uint64          `json:"duration_ms"`
		IsError     bool            `json:"is_error"`
		Result      string          `json:"result"`
		ToolCall    json.RawMessage `json:"tool_call"`
		Message     *struct {
			Role    string `json:"role"`
			Content []struct {
				Type string `json:"type"`
				Text string `json:"text"`
			} `json:"content"`
		} `json:"message"`
	}
	if err := json.Unmarshal([]byte(trimmed), &raw); err != nil {
		return nil, fmt.Errorf("parse cursor cli ndjson: %w", err)
	}

	ts := raw.TimestampMs
	if ts == 0 {
		ts = time.Now().UnixMilli()
	}

	switch raw.Type {
	case "system":
		if raw.Subtype == "init" {
			return []*pb.Envelope{{
				V:        codec.ProtocolVersion,
				Sid:      sid,
				Type:     "session.status",
				TsOrigin: ts,
				Payload: &pb.Envelope_SessionStatus{
					SessionStatus: &pb.SessionStatusEvent{
						State:  pb.SessionState_SESSION_STATE_THINKING,
						Detail: fmt.Sprintf("Initialized %s (%s)", raw.Model, raw.SessionID),
					},
				},
			}}, nil
		}
		return nil, nil

	case "thinking":
		if raw.Subtype == "delta" && raw.Text != "" {
			return []*pb.Envelope{{
				V:        codec.ProtocolVersion,
				Sid:      sid,
				Type:     "message.delta",
				TsOrigin: ts,
				Payload: &pb.Envelope_MessageDelta{
					MessageDelta: &pb.MessageDelta{
						MessageId: messageID,
						Role:      "thinking",
						Text:      raw.Text,
					},
				},
			}}, nil
		}
		return nil, nil

	case "assistant":
		// With --stream-partial-output, incremental chunks carry timestamp_ms.
		// Aggregated boundary flushes omit timestamp_ms and are skipped to prevent duplicate text.
		if raw.TimestampMs == 0 || raw.Message == nil {
			return nil, nil
		}
		var sb strings.Builder
		for _, block := range raw.Message.Content {
			if block.Type == "text" {
				sb.WriteString(block.Text)
			}
		}
		if sb.Len() == 0 {
			return nil, nil
		}
		return []*pb.Envelope{{
			V:        codec.ProtocolVersion,
			Sid:      sid,
			Type:     "message.delta",
			TsOrigin: ts,
			Payload: &pb.Envelope_MessageDelta{
				MessageDelta: &pb.MessageDelta{
					MessageId: messageID,
					Role:      "assistant",
					Text:      sb.String(),
				},
			},
		}}, nil

	case "tool_call":
		toolName, argsJSON := classifyCursorToolCall(raw.ToolCall)
		if raw.Subtype == "started" {
			return []*pb.Envelope{{
				V:        codec.ProtocolVersion,
				Sid:      sid,
				Type:     "tool.call.started",
				TsOrigin: ts,
				Payload: &pb.Envelope_ToolCallStarted{
					ToolCallStarted: &pb.ToolCallStarted{
						CallId:        raw.CallID,
						ToolName:      toolName,
						Title:         toolName,
						ArgumentsJson: argsJSON,
					},
				},
			}}, nil
		}
		if raw.Subtype == "completed" {
			return []*pb.Envelope{{
				V:        codec.ProtocolVersion,
				Sid:      sid,
				Type:     "tool.call.done",
				TsOrigin: ts,
				Payload: &pb.Envelope_ToolCallDone{
					ToolCallDone: &pb.ToolCallDone{
						CallId:        raw.CallID,
						ToolName:      toolName,
						Success:       !raw.IsError,
						DurationMs:    raw.DurationMs,
						OutputPreview: argsJSON,
					},
				},
			}}, nil
		}
		return nil, nil

	case "result":
		if raw.IsError || raw.Subtype == "error" {
			code := "CLI_ERROR"
			lower := strings.ToLower(raw.Result)
			if strings.Contains(lower, "headless") && strings.Contains(lower, "disabled") {
				code = "HEADLESS_DISABLED"
			} else if strings.Contains(lower, "policy") || strings.Contains(lower, "admin") {
				code = "ADMIN_POLICY_RESTRICTED"
			}
			return []*pb.Envelope{{
				V:        codec.ProtocolVersion,
				Sid:      sid,
				Type:     "error",
				TsOrigin: ts,
				Payload: &pb.Envelope_Error{
					Error: &pb.ErrorEvent{
						Code:        code,
						Message:     raw.Result,
						Recoverable: false,
						Retryable:   false,
					},
				},
			}}, nil
		}
		return []*pb.Envelope{
			{
				V:        codec.ProtocolVersion,
				Sid:      sid,
				Type:     "message.done",
				TsOrigin: ts,
				Payload: &pb.Envelope_MessageDone{
					MessageDone: &pb.MessageDone{
						MessageId:  messageID,
						Role:       "assistant",
						FullText:   raw.Result,
						DurationMs: raw.DurationMs,
						StopReason: "end_turn",
					},
				},
			},
			{
				V:        codec.ProtocolVersion,
				Sid:      sid,
				Type:     "session.status",
				TsOrigin: ts,
				Payload: &pb.Envelope_SessionStatus{
					SessionStatus: &pb.SessionStatusEvent{
						State:  pb.SessionState_SESSION_STATE_DONE,
						Detail: "Turn completed",
					},
				},
			},
		}, nil

	case "user":
		return nil, nil

	default:
		return []*pb.Envelope{{
			V:        codec.ProtocolVersion,
			Sid:      sid,
			Type:     "cursor.raw." + raw.Type,
			TsOrigin: ts,
			Payload: &pb.Envelope_Unknown{
				Unknown: &pb.UnknownPayload{RawJson: trimmed},
			},
		}}, nil
	}
}

func classifyCursorToolCall(raw json.RawMessage) (string, string) {
	if len(raw) == 0 {
		return "tool", "{}"
	}
	var m map[string]json.RawMessage
	if err := json.Unmarshal(raw, &m); err != nil {
		return "tool", string(raw)
	}
	for k, v := range m {
		switch k {
		case "readToolCall":
			return "read_file", string(v)
		case "editToolCall", "writeToolCall":
			return "edit_file", string(v)
		case "shellToolCall", "bashToolCall":
			return "shell", string(v)
		case "grepToolCall", "searchToolCall":
			return "search", string(v)
		default:
			return k, string(v)
		}
	}
	return "tool", string(raw)
}
