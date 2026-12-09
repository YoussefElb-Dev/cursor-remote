package codec

import (
	"encoding/json"
	"fmt"
	"strings"

	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
	"google.golang.org/protobuf/proto"
)

const ProtocolVersion uint32 = 1

type jsonEnvelope struct {
	V              uint32          `json:"v"`
	SID            string          `json:"sid"`
	Seq            uint64          `json:"seq"`
	Type           string          `json:"type"`
	TsOrigin       int64           `json:"ts_origin"`
	IdempotencyKey string          `json:"idempotency_key,omitempty"`
	Payload        json.RawMessage `json:"payload"`
}

// MarshalProtobuf encodes an Envelope as binary Protobuf bytes.
func MarshalProtobuf(env *pb.Envelope) ([]byte, error) {
	if env == nil {
		return nil, fmt.Errorf("envelope is nil")
	}
	return proto.Marshal(env)
}

// UnmarshalProtobuf decodes binary Protobuf bytes into an Envelope.
func UnmarshalProtobuf(data []byte) (*pb.Envelope, error) {
	var env pb.Envelope
	if err := proto.Unmarshal(data, &env); err != nil {
		return nil, fmt.Errorf("unmarshal protobuf envelope: %w", err)
	}
	if env.V == 0 {
		return nil, fmt.Errorf("envelope missing protocol version v")
	}
	if env.Type == "" {
		return nil, fmt.Errorf("envelope missing type")
	}
	return &env, nil
}

// MarshalJSON encodes an Envelope into the canonical PocketIDE JSON debug format.
func MarshalJSON(env *pb.Envelope) ([]byte, error) {
	if env == nil {
		return nil, fmt.Errorf("envelope is nil")
	}
	payloadBytes, err := marshalPayloadJSON(env)
	if err != nil {
		return nil, err
	}
	wire := jsonEnvelope{
		V:              env.V,
		SID:            env.Sid,
		Seq:            env.Seq,
		Type:           env.Type,
		TsOrigin:       env.TsOrigin,
		IdempotencyKey: env.IdempotencyKey,
		Payload:        payloadBytes,
	}
	return json.Marshal(wire)
}

// UnmarshalJSON decodes canonical PocketIDE JSON into a typed protobuf Envelope.
// Unrecognized event types are preserved in UnknownPayload for forward compatibility.
func UnmarshalJSON(data []byte) (*pb.Envelope, error) {
	var wire jsonEnvelope
	if err := json.Unmarshal(data, &wire); err != nil {
		return nil, fmt.Errorf("unmarshal json envelope: %w", err)
	}
	if wire.V == 0 {
		return nil, fmt.Errorf("json envelope missing version v")
	}
	if wire.Type == "" {
		return nil, fmt.Errorf("json envelope missing type")
	}
	env := &pb.Envelope{
		V:              wire.V,
		Sid:            wire.SID,
		Seq:            wire.Seq,
		Type:           wire.Type,
		TsOrigin:       wire.TsOrigin,
		IdempotencyKey: wire.IdempotencyKey,
	}
	if err := unmarshalPayloadJSON(env, wire.Payload); err != nil {
		return nil, err
	}
	return env, nil
}

func agentModeToString(m pb.AgentMode) string {
	switch m {
	case pb.AgentMode_AGENT_MODE_ASK:
		return "ask"
	case pb.AgentMode_AGENT_MODE_PLAN:
		return "plan"
	case pb.AgentMode_AGENT_MODE_AUTO:
		return "auto"
	case pb.AgentMode_AGENT_MODE_MANUAL_APPROVE:
		return "manual_approve"
	default:
		return ""
	}
}

func parseAgentMode(s string) pb.AgentMode {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "ask":
		return pb.AgentMode_AGENT_MODE_ASK
	case "plan":
		return pb.AgentMode_AGENT_MODE_PLAN
	case "auto":
		return pb.AgentMode_AGENT_MODE_AUTO
	case "manual_approve", "manual":
		return pb.AgentMode_AGENT_MODE_MANUAL_APPROVE
	default:
		return pb.AgentMode_AGENT_MODE_UNSPECIFIED
	}
}

func sessionStateToString(s pb.SessionState) string {
	switch s {
	case pb.SessionState_SESSION_STATE_IDLE:
		return "idle"
	case pb.SessionState_SESSION_STATE_THINKING:
		return "thinking"
	case pb.SessionState_SESSION_STATE_RUNNING_TOOL:
		return "running_tool"
	case pb.SessionState_SESSION_STATE_WAITING_APPROVAL:
		return "waiting_approval"
	case pb.SessionState_SESSION_STATE_WAITING_INPUT:
		return "waiting_input"
	case pb.SessionState_SESSION_STATE_DONE:
		return "done"
	case pb.SessionState_SESSION_STATE_ERROR:
		return "error"
	case pb.SessionState_SESSION_STATE_STOPPED:
		return "stopped"
	default:
		return ""
	}
}

func parseSessionState(s string) pb.SessionState {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "idle":
		return pb.SessionState_SESSION_STATE_IDLE
	case "thinking":
		return pb.SessionState_SESSION_STATE_THINKING
	case "running_tool":
		return pb.SessionState_SESSION_STATE_RUNNING_TOOL
	case "waiting_approval":
		return pb.SessionState_SESSION_STATE_WAITING_APPROVAL
	case "waiting_input":
		return pb.SessionState_SESSION_STATE_WAITING_INPUT
	case "done":
		return pb.SessionState_SESSION_STATE_DONE
	case "error":
		return pb.SessionState_SESSION_STATE_ERROR
	case "stopped":
		return pb.SessionState_SESSION_STATE_STOPPED
	default:
		return pb.SessionState_SESSION_STATE_UNSPECIFIED
	}
}

func subscriptionLevelToString(l pb.SubscriptionLevel) string {
	switch l {
	case pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_LIVE:
		return "live"
	case pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_SUMMARY:
		return "summary"
	case pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_NONE:
		return "none"
	default:
		return ""
	}
}

func parseSubscriptionLevel(s string) pb.SubscriptionLevel {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "live":
		return pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_LIVE
	case "summary":
		return pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_SUMMARY
	case "none":
		return pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_NONE
	default:
		return pb.SubscriptionLevel_SUBSCRIPTION_LEVEL_UNSPECIFIED
	}
}

func riskLevelToString(r pb.RiskLevel) string {
	switch r {
	case pb.RiskLevel_RISK_LEVEL_READ_ONLY:
		return "read_only"
	case pb.RiskLevel_RISK_LEVEL_WRITE:
		return "write"
	case pb.RiskLevel_RISK_LEVEL_NETWORK:
		return "network"
	case pb.RiskLevel_RISK_LEVEL_DESTRUCTIVE:
		return "destructive"
	default:
		return ""
	}
}

func parseRiskLevel(s string) pb.RiskLevel {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "read_only":
		return pb.RiskLevel_RISK_LEVEL_READ_ONLY
	case "write":
		return pb.RiskLevel_RISK_LEVEL_WRITE
	case "network":
		return pb.RiskLevel_RISK_LEVEL_NETWORK
	case "destructive":
		return pb.RiskLevel_RISK_LEVEL_DESTRUCTIVE
	default:
		return pb.RiskLevel_RISK_LEVEL_UNSPECIFIED
	}
}

func decisionToString(d pb.PermissionDecision) string {
	switch d {
	case pb.PermissionDecision_PERMISSION_DECISION_APPROVE:
		return "approve"
	case pb.PermissionDecision_PERMISSION_DECISION_DENY:
		return "deny"
	default:
		return ""
	}
}

func parseDecision(s string) pb.PermissionDecision {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "approve":
		return pb.PermissionDecision_PERMISSION_DECISION_APPROVE
	case "deny":
		return pb.PermissionDecision_PERMISSION_DECISION_DENY
	default:
		return pb.PermissionDecision_PERMISSION_DECISION_UNSPECIFIED
	}
}

func scopeToString(sc pb.ApprovalScope) string {
	switch sc {
	case pb.ApprovalScope_APPROVAL_SCOPE_ONCE:
		return "once"
	case pb.ApprovalScope_APPROVAL_SCOPE_SESSION:
		return "session"
	case pb.ApprovalScope_APPROVAL_SCOPE_FOLDER:
		return "folder"
	case pb.ApprovalScope_APPROVAL_SCOPE_ALWAYS:
		return "always"
	default:
		return ""
	}
}

func parseScope(s string) pb.ApprovalScope {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "once":
		return pb.ApprovalScope_APPROVAL_SCOPE_ONCE
	case "session":
		return pb.ApprovalScope_APPROVAL_SCOPE_SESSION
	case "folder":
		return pb.ApprovalScope_APPROVAL_SCOPE_FOLDER
	case "always":
		return pb.ApprovalScope_APPROVAL_SCOPE_ALWAYS
	default:
		return pb.ApprovalScope_APPROVAL_SCOPE_UNSPECIFIED
	}
}

func fileChangeKindToString(k pb.FileChangeKind) string {
	switch k {
	case pb.FileChangeKind_FILE_CHANGE_KIND_ADDED:
		return "added"
	case pb.FileChangeKind_FILE_CHANGE_KIND_MODIFIED:
		return "modified"
	case pb.FileChangeKind_FILE_CHANGE_KIND_DELETED:
		return "deleted"
	case pb.FileChangeKind_FILE_CHANGE_KIND_RENAMED:
		return "renamed"
	default:
		return ""
	}
}

func parseFileChangeKind(s string) pb.FileChangeKind {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "added":
		return pb.FileChangeKind_FILE_CHANGE_KIND_ADDED
	case "modified":
		return pb.FileChangeKind_FILE_CHANGE_KIND_MODIFIED
	case "deleted":
		return pb.FileChangeKind_FILE_CHANGE_KIND_DELETED
	case "renamed":
		return pb.FileChangeKind_FILE_CHANGE_KIND_RENAMED
	default:
		return pb.FileChangeKind_FILE_CHANGE_KIND_UNSPECIFIED
	}
}

type jsonAttachment struct {
	ID            string `json:"id,omitempty"`
	Name          string `json:"name,omitempty"`
	MimeType      string `json:"mime_type,omitempty"`
	SizeBytes     uint64 `json:"size_bytes,omitempty"`
	Data          []byte `json:"data,omitempty"`
	WorkspacePath string `json:"workspace_path,omitempty"`
}

func attachmentsToJSON(in []*pb.Attachment) []jsonAttachment {
	if len(in) == 0 {
		return nil
	}
	out := make([]jsonAttachment, len(in))
	for i, a := range in {
		out[i] = jsonAttachment{
			ID:            a.Id,
			Name:          a.Name,
			MimeType:      a.MimeType,
			SizeBytes:     a.SizeBytes,
			Data:          a.Data,
			WorkspacePath: a.WorkspacePath,
		}
	}
	return out
}

func attachmentsFromJSON(in []jsonAttachment) []*pb.Attachment {
	if len(in) == 0 {
		return nil
	}
	out := make([]*pb.Attachment, len(in))
	for i, a := range in {
		out[i] = &pb.Attachment{
			Id:            a.ID,
			Name:          a.Name,
			MimeType:      a.MimeType,
			SizeBytes:     a.SizeBytes,
			Data:          a.Data,
			WorkspacePath: a.WorkspacePath,
		}
	}
	return out
}

type jsonModelInfo struct {
	ID                      string   `json:"id"`
	DisplayName             string   `json:"display_name"`
	SpeedLabel              string   `json:"speed_label,omitempty"`
	ContextWindow           uint32   `json:"context_window,omitempty"`
	CostLabel               string   `json:"cost_label,omitempty"`
	SupportsReasoningEffort bool     `json:"supports_reasoning_effort,omitempty"`
	Provider                string   `json:"provider,omitempty"`
	ProviderLabel           string   `json:"provider_label,omitempty"`
	Endpoint                string   `json:"endpoint,omitempty"`
	IsCustom                bool     `json:"is_custom,omitempty"`
	IsPinned                bool     `json:"is_pinned,omitempty"`
	IsEnabled               bool     `json:"is_enabled,omitempty"`
	SupportedEfforts        []string `json:"supported_efforts,omitempty"`
	SupportsVision          bool     `json:"supports_vision,omitempty"`
	Source                  string   `json:"source,omitempty"`
}

func modelToJSON(m *pb.ModelInfo) jsonModelInfo {
	if m == nil {
		return jsonModelInfo{}
	}
	return jsonModelInfo{
		ID: m.Id, DisplayName: m.DisplayName, SpeedLabel: m.SpeedLabel, ContextWindow: m.ContextWindow,
		CostLabel: m.CostLabel, SupportsReasoningEffort: m.SupportsReasoningEffort,
		Provider: m.Provider, ProviderLabel: m.ProviderLabel, Endpoint: m.Endpoint,
		IsCustom: m.IsCustom, IsPinned: m.IsPinned, IsEnabled: m.IsEnabled,
		SupportedEfforts: m.SupportedEfforts, SupportsVision: m.SupportsVision, Source: m.Source,
	}
}

func modelFromJSON(m jsonModelInfo) *pb.ModelInfo {
	return &pb.ModelInfo{
		Id: m.ID, DisplayName: m.DisplayName, SpeedLabel: m.SpeedLabel, ContextWindow: m.ContextWindow,
		CostLabel: m.CostLabel, SupportsReasoningEffort: m.SupportsReasoningEffort,
		Provider: m.Provider, ProviderLabel: m.ProviderLabel, Endpoint: m.Endpoint,
		IsCustom: m.IsCustom, IsPinned: m.IsPinned, IsEnabled: m.IsEnabled,
		SupportedEfforts: m.SupportedEfforts, SupportsVision: m.SupportsVision, Source: m.Source,
	}
}

type jsonWorkspaceInfo struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Path      string `json:"path"`
	GitBranch string `json:"git_branch,omitempty"`
	IsDirty   bool   `json:"is_dirty,omitempty"`
}

type jsonSessionSummary struct {
	SID              string `json:"sid"`
	MachineID        string `json:"machine_id,omitempty"`
	WorkspaceID      string `json:"workspace_id,omitempty"`
	WorkspaceName    string `json:"workspace_name,omitempty"`
	Title            string `json:"title,omitempty"`
	Model            string `json:"model,omitempty"`
	Mode             string `json:"mode,omitempty"`
	State            string `json:"state,omitempty"`
	LastLine         string `json:"last_line,omitempty"`
	LastSeq          uint64 `json:"last_seq,omitempty"`
	UpdatedAtMs      int64  `json:"updated_at_ms,omitempty"`
	PendingApprovals uint32 `json:"pending_approvals,omitempty"`
	Adapter          string `json:"adapter,omitempty"`
}

type jsonDiffHunk struct {
	HunkID   string `json:"hunk_id"`
	OldStart uint32 `json:"old_start"`
	OldLines uint32 `json:"old_lines"`
	NewStart uint32 `json:"new_start"`
	NewLines uint32 `json:"new_lines"`
	Content  string `json:"content"`
}

type jsonTestCase struct {
	Name           string `json:"name"`
	Suite          string `json:"suite,omitempty"`
	Status         string `json:"status"`
	DurationMs     uint64 `json:"duration_ms,omitempty"`
	FailureMessage string `json:"failure_message,omitempty"`
	StackTrace     string `json:"stack_trace,omitempty"`
	FilePath       string `json:"file_path,omitempty"`
	Line           uint32 `json:"line,omitempty"`
}

func marshalPayloadJSON(env *pb.Envelope) (json.RawMessage, error) {
	switch p := env.Payload.(type) {
	case *pb.Envelope_HandshakeRequest:
		return json.Marshal(struct {
			MinV               uint32 `json:"min_v"`
			MaxV               uint32 `json:"max_v"`
			ClientID           string `json:"client_id,omitempty"`
			ClientName         string `json:"client_name,omitempty"`
			TsClientSend       int64  `json:"ts_client_send,omitempty"`
			ClientEphemeralPub []byte `json:"client_ephemeral_pub,omitempty"`
			Framing            string `json:"framing,omitempty"`
		}{
			MinV: p.HandshakeRequest.MinV, MaxV: p.HandshakeRequest.MaxV,
			ClientID: p.HandshakeRequest.ClientId, ClientName: p.HandshakeRequest.ClientName,
			TsClientSend: p.HandshakeRequest.TsClientSend, ClientEphemeralPub: p.HandshakeRequest.ClientEphemeralPub,
			Framing: p.HandshakeRequest.Framing,
		})
	case *pb.Envelope_HandshakeResponse:
		ws := make([]jsonWorkspaceInfo, len(p.HandshakeResponse.Workspaces))
		for i, w := range p.HandshakeResponse.Workspaces {
			ws[i] = jsonWorkspaceInfo{ID: w.Id, Name: w.Name, Path: w.Path, GitBranch: w.GitBranch, IsDirty: w.IsDirty}
		}
		models := make([]jsonModelInfo, len(p.HandshakeResponse.Models))
		for i, m := range p.HandshakeResponse.Models {
			models[i] = modelToJSON(m)
		}
		return json.Marshal(struct {
			NegotiatedV        uint32              `json:"negotiated_v"`
			MachineID          string              `json:"machine_id,omitempty"`
			MachineName        string              `json:"machine_name,omitempty"`
			BridgeVersion      string              `json:"bridge_version,omitempty"`
			TsClientSend       int64               `json:"ts_client_send,omitempty"`
			TsServerRecv       int64               `json:"ts_server_recv,omitempty"`
			TsServerSend       int64               `json:"ts_server_send,omitempty"`
			BridgeEphemeralPub []byte              `json:"bridge_ephemeral_pub,omitempty"`
			Capabilities       []string            `json:"capabilities,omitempty"`
			Workspaces         []jsonWorkspaceInfo `json:"workspaces,omitempty"`
			Models             []jsonModelInfo     `json:"models,omitempty"`
		}{
			NegotiatedV: p.HandshakeResponse.NegotiatedV, MachineID: p.HandshakeResponse.MachineId,
			MachineName: p.HandshakeResponse.MachineName, BridgeVersion: p.HandshakeResponse.BridgeVersion,
			TsClientSend: p.HandshakeResponse.TsClientSend, TsServerRecv: p.HandshakeResponse.TsServerRecv,
			TsServerSend: p.HandshakeResponse.TsServerSend, BridgeEphemeralPub: p.HandshakeResponse.BridgeEphemeralPub,
			Capabilities: p.HandshakeResponse.Capabilities, Workspaces: ws, Models: models,
		})
	case *pb.Envelope_Heartbeat:
		return json.Marshal(struct {
			TsClientSend   int64  `json:"ts_client_send,omitempty"`
			TsServerRecv   int64  `json:"ts_server_recv,omitempty"`
			TsServerSend   int64  `json:"ts_server_send,omitempty"`
			Online         bool   `json:"online"`
			ActiveSessions uint32 `json:"active_sessions"`
		}{
			TsClientSend: p.Heartbeat.TsClientSend, TsServerRecv: p.Heartbeat.TsServerRecv,
			TsServerSend: p.Heartbeat.TsServerSend, Online: p.Heartbeat.Online, ActiveSessions: p.Heartbeat.ActiveSessions,
		})
	case *pb.Envelope_CommandAck:
		return json.Marshal(struct {
			IdempotencyKey string `json:"idempotency_key"`
			CommandType    string `json:"command_type"`
			Accepted       bool   `json:"accepted"`
			ErrorCode      string `json:"error_code,omitempty"`
			ErrorMessage   string `json:"error_message,omitempty"`
			ResultingSID   string `json:"resulting_sid,omitempty"`
			TsBridgeRecv   int64  `json:"ts_bridge_recv,omitempty"`
			ResponseJSON   string `json:"response_json,omitempty"`
		}{
			IdempotencyKey: p.CommandAck.IdempotencyKey, CommandType: p.CommandAck.CommandType,
			Accepted: p.CommandAck.Accepted, ErrorCode: p.CommandAck.ErrorCode, ErrorMessage: p.CommandAck.ErrorMessage,
			ResultingSID: p.CommandAck.ResultingSid, TsBridgeRecv: p.CommandAck.TsBridgeRecv, ResponseJSON: p.CommandAck.ResponseJson,
		})
	case *pb.Envelope_SubscriptionSet:
		return json.Marshal(struct {
			SID   string `json:"sid"`
			Level string `json:"level"`
		}{SID: p.SubscriptionSet.Sid, Level: subscriptionLevelToString(p.SubscriptionSet.Level)})
	case *pb.Envelope_SessionListRequest:
		return json.Marshal(struct {
			WorkspaceID string `json:"workspace_id,omitempty"`
		}{WorkspaceID: p.SessionListRequest.WorkspaceId})
	case *pb.Envelope_SessionListResponse:
		sess := make([]jsonSessionSummary, len(p.SessionListResponse.Sessions))
		for i, s := range p.SessionListResponse.Sessions {
			sess[i] = jsonSessionSummary{
				SID: s.Sid, MachineID: s.MachineId, WorkspaceID: s.WorkspaceId, WorkspaceName: s.WorkspaceName,
				Title: s.Title, Model: s.Model, Mode: agentModeToString(s.Mode), State: sessionStateToString(s.State),
				LastLine: s.LastLine, LastSeq: s.LastSeq, UpdatedAtMs: s.UpdatedAtMs, PendingApprovals: s.PendingApprovals, Adapter: s.Adapter,
			}
		}
		return json.Marshal(struct {
			Sessions []jsonSessionSummary `json:"sessions"`
		}{Sessions: sess})
	case *pb.Envelope_SessionStarted:
		return json.Marshal(struct {
			WorkspaceID   string `json:"workspace_id"`
			WorkspaceName string `json:"workspace_name"`
			WorkspacePath string `json:"workspace_path,omitempty"`
			Title         string `json:"title"`
			Model         string `json:"model"`
			Mode          string `json:"mode"`
			Adapter       string `json:"adapter,omitempty"`
			GitBranch     string `json:"git_branch,omitempty"`
			WorktreePath  string `json:"worktree_path,omitempty"`
		}{
			WorkspaceID: p.SessionStarted.WorkspaceId, WorkspaceName: p.SessionStarted.WorkspaceName,
			WorkspacePath: p.SessionStarted.WorkspacePath, Title: p.SessionStarted.Title,
			Model: p.SessionStarted.Model, Mode: agentModeToString(p.SessionStarted.Mode),
			Adapter: p.SessionStarted.Adapter, GitBranch: p.SessionStarted.GitBranch, WorktreePath: p.SessionStarted.WorktreePath,
		})
	case *pb.Envelope_SessionStatus:
		return json.Marshal(struct {
			State            string `json:"state"`
			Detail           string `json:"detail,omitempty"`
			ActiveToolCalls  uint32 `json:"active_tool_calls"`
			PendingApprovals uint32 `json:"pending_approvals"`
		}{
			State: sessionStateToString(p.SessionStatus.State), Detail: p.SessionStatus.Detail,
			ActiveToolCalls: p.SessionStatus.ActiveToolCalls, PendingApprovals: p.SessionStatus.PendingApprovals,
		})
	case *pb.Envelope_MessageDelta:
		return json.Marshal(struct {
			MessageID      string `json:"message_id,omitempty"`
			Role           string `json:"role,omitempty"`
			Text           string `json:"text"`
			Coalesced      bool   `json:"coalesced,omitempty"`
			CoalescedCount uint32 `json:"coalesced_count,omitempty"`
		}{
			MessageID: p.MessageDelta.MessageId, Role: p.MessageDelta.Role, Text: p.MessageDelta.Text,
			Coalesced: p.MessageDelta.Coalesced, CoalescedCount: p.MessageDelta.CoalescedCount,
		})
	case *pb.Envelope_MessageDone:
		return json.Marshal(struct {
			MessageID       string `json:"message_id"`
			Role            string `json:"role"`
			FullText        string `json:"full_text"`
			ThinkingSummary string `json:"thinking_summary,omitempty"`
			Model           string `json:"model,omitempty"`
			DurationMs      uint64 `json:"duration_ms,omitempty"`
			StopReason      string `json:"stop_reason,omitempty"`
		}{
			MessageID: p.MessageDone.MessageId, Role: p.MessageDone.Role, FullText: p.MessageDone.FullText,
			ThinkingSummary: p.MessageDone.ThinkingSummary, Model: p.MessageDone.Model,
			DurationMs: p.MessageDone.DurationMs, StopReason: p.MessageDone.StopReason,
		})
	case *pb.Envelope_ToolCallStarted:
		return json.Marshal(struct {
			CallID        string `json:"call_id"`
			ToolName      string `json:"tool_name"`
			Title         string `json:"title"`
			Summary       string `json:"summary,omitempty"`
			ArgumentsJSON string `json:"arguments_json,omitempty"`
		}{
			CallID: p.ToolCallStarted.CallId, ToolName: p.ToolCallStarted.ToolName,
			Title: p.ToolCallStarted.Title, Summary: p.ToolCallStarted.Summary, ArgumentsJSON: p.ToolCallStarted.ArgumentsJson,
		})
	case *pb.Envelope_ToolCallOutput:
		return json.Marshal(struct {
			CallID   string `json:"call_id"`
			Chunk    string `json:"chunk"`
			IsStderr bool   `json:"is_stderr"`
		}{CallID: p.ToolCallOutput.CallId, Chunk: p.ToolCallOutput.Chunk, IsStderr: p.ToolCallOutput.IsStderr})
	case *pb.Envelope_ToolCallDone:
		return json.Marshal(struct {
			CallID        string `json:"call_id"`
			ToolName      string `json:"tool_name"`
			Success       bool   `json:"success"`
			DurationMs    uint64 `json:"duration_ms"`
			OutputPreview string `json:"output_preview,omitempty"`
			ErrorMessage  string `json:"error_message,omitempty"`
		}{
			CallID: p.ToolCallDone.CallId, ToolName: p.ToolCallDone.ToolName, Success: p.ToolCallDone.Success,
			DurationMs: p.ToolCallDone.DurationMs, OutputPreview: p.ToolCallDone.OutputPreview, ErrorMessage: p.ToolCallDone.ErrorMessage,
		})
	case *pb.Envelope_PermissionRequested:
		scopes := make([]string, len(p.PermissionRequested.AllowedScopes))
		for i, sc := range p.PermissionRequested.AllowedScopes {
			scopes[i] = scopeToString(sc)
		}
		return json.Marshal(struct {
			RequestID         string   `json:"request_id"`
			CallID            string   `json:"call_id,omitempty"`
			ToolName          string   `json:"tool_name"`
			Title             string   `json:"title"`
			Summary           string   `json:"summary,omitempty"`
			RiskLevel         string   `json:"risk_level"`
			RiskReason        string   `json:"risk_reason,omitempty"`
			Command           string   `json:"command,omitempty"`
			FilePath          string   `json:"file_path,omitempty"`
			DiffPreview       string   `json:"diff_preview,omitempty"`
			AllowedScopes     []string `json:"allowed_scopes,omitempty"`
			ExpiresAtMs       int64    `json:"expires_at_ms,omitempty"`
			RequiresBiometric bool     `json:"requires_biometric"`
		}{
			RequestID: p.PermissionRequested.RequestId, CallID: p.PermissionRequested.CallId,
			ToolName: p.PermissionRequested.ToolName, Title: p.PermissionRequested.Title,
			Summary: p.PermissionRequested.Summary, RiskLevel: riskLevelToString(p.PermissionRequested.RiskLevel),
			RiskReason: p.PermissionRequested.RiskReason, Command: p.PermissionRequested.Command,
			FilePath: p.PermissionRequested.FilePath, DiffPreview: p.PermissionRequested.DiffPreview,
			AllowedScopes: scopes, ExpiresAtMs: p.PermissionRequested.ExpiresAtMs,
			RequiresBiometric: p.PermissionRequested.RequiresBiometric,
		})
	case *pb.Envelope_PermissionResolved:
		return json.Marshal(struct {
			RequestID  string `json:"request_id"`
			Decision   string `json:"decision"`
			Scope      string `json:"scope,omitempty"`
			ResolvedBy string `json:"resolved_by,omitempty"`
			Reason     string `json:"reason,omitempty"`
		}{
			RequestID: p.PermissionResolved.RequestId, Decision: decisionToString(p.PermissionResolved.Decision),
			Scope: scopeToString(p.PermissionResolved.Scope), ResolvedBy: p.PermissionResolved.ResolvedBy, Reason: p.PermissionResolved.Reason,
		})
	case *pb.Envelope_DiffProposed:
		hunks := make([]jsonDiffHunk, len(p.DiffProposed.Hunks))
		for i, h := range p.DiffProposed.Hunks {
			hunks[i] = jsonDiffHunk{HunkID: h.HunkId, OldStart: h.OldStart, OldLines: h.OldLines, NewStart: h.NewStart, NewLines: h.NewLines, Content: h.Content}
		}
		return json.Marshal(struct {
			DiffID      string         `json:"diff_id"`
			FilePath    string         `json:"file_path"`
			Language    string         `json:"language,omitempty"`
			ChangeKind  string         `json:"change_kind"`
			Additions   uint32         `json:"additions"`
			Deletions   uint32         `json:"deletions"`
			UnifiedDiff string         `json:"unified_diff"`
			Hunks       []jsonDiffHunk `json:"hunks,omitempty"`
			TurnID      string         `json:"turn_id,omitempty"`
		}{
			DiffID: p.DiffProposed.DiffId, FilePath: p.DiffProposed.FilePath, Language: p.DiffProposed.Language,
			ChangeKind: fileChangeKindToString(p.DiffProposed.ChangeKind), Additions: p.DiffProposed.Additions,
			Deletions: p.DiffProposed.Deletions, UnifiedDiff: p.DiffProposed.UnifiedDiff, Hunks: hunks, TurnID: p.DiffProposed.TurnId,
		})
	case *pb.Envelope_FileChanged:
		return json.Marshal(struct {
			FilePath   string `json:"file_path"`
			ChangeKind string `json:"change_kind"`
			Additions  uint32 `json:"additions"`
			Deletions  uint32 `json:"deletions"`
			TurnID     string `json:"turn_id,omitempty"`
			SHA256     string `json:"sha256,omitempty"`
		}{
			FilePath: p.FileChanged.FilePath, ChangeKind: fileChangeKindToString(p.FileChanged.ChangeKind),
			Additions: p.FileChanged.Additions, Deletions: p.FileChanged.Deletions, TurnID: p.FileChanged.TurnId, SHA256: p.FileChanged.Sha256,
		})
	case *pb.Envelope_TerminalData:
		return json.Marshal(struct {
			TerminalID         string `json:"terminal_id"`
			Title              string `json:"title,omitempty"`
			Data               []byte `json:"data"`
			IsStderr           bool   `json:"is_stderr"`
			DroppedPriorFrames bool   `json:"dropped_prior_frames"`
			DroppedCount       uint32 `json:"dropped_count"`
		}{
			TerminalID: p.TerminalData.TerminalId, Title: p.TerminalData.Title, Data: p.TerminalData.Data,
			IsStderr: p.TerminalData.IsStderr, DroppedPriorFrames: p.TerminalData.DroppedPriorFrames, DroppedCount: p.TerminalData.DroppedCount,
		})
	case *pb.Envelope_TestResult:
		cases := make([]jsonTestCase, len(p.TestResult.Cases))
		for i, c := range p.TestResult.Cases {
			cases[i] = jsonTestCase{Name: c.Name, Suite: c.Suite, Status: c.Status, DurationMs: c.DurationMs, FailureMessage: c.FailureMessage, StackTrace: c.StackTrace, FilePath: c.FilePath, Line: c.Line}
		}
		return json.Marshal(struct {
			RunID      string         `json:"run_id"`
			Command    string         `json:"command"`
			Passed     uint32         `json:"passed"`
			Failed     uint32         `json:"failed"`
			Skipped    uint32         `json:"skipped"`
			DurationMs uint64         `json:"duration_ms"`
			Cases      []jsonTestCase `json:"cases,omitempty"`
		}{
			RunID: p.TestResult.RunId, Command: p.TestResult.Command, Passed: p.TestResult.Passed,
			Failed: p.TestResult.Failed, Skipped: p.TestResult.Skipped, DurationMs: p.TestResult.DurationMs, Cases: cases,
		})
	case *pb.Envelope_Screenshot:
		return json.Marshal(struct {
			ScreenshotID string `json:"screenshot_id"`
			Title        string `json:"title,omitempty"`
			MimeType     string `json:"mime_type"`
			Width        uint32 `json:"width"`
			Height       uint32 `json:"height"`
			SourceURL    string `json:"source_url,omitempty"`
			ImageData    []byte `json:"image_data"`
		}{
			ScreenshotID: p.Screenshot.ScreenshotId, Title: p.Screenshot.Title, MimeType: p.Screenshot.MimeType,
			Width: p.Screenshot.Width, Height: p.Screenshot.Height, SourceURL: p.Screenshot.SourceUrl, ImageData: p.Screenshot.ImageData,
		})
	case *pb.Envelope_UsageUpdated:
		return json.Marshal(struct {
			Model              string  `json:"model"`
			InputTokens        uint64  `json:"input_tokens"`
			OutputTokens       uint64  `json:"output_tokens"`
			CacheReadTokens    uint64  `json:"cache_read_tokens"`
			ContextTokensUsed  uint64  `json:"context_tokens_used"`
			ContextTokensLimit uint64  `json:"context_tokens_limit"`
			EstimatedCostUSD   float64 `json:"estimated_cost_usd"`
			RemainingBudgetUSD float64 `json:"remaining_budget_usd"`
		}{
			Model: p.UsageUpdated.Model, InputTokens: p.UsageUpdated.InputTokens, OutputTokens: p.UsageUpdated.OutputTokens,
			CacheReadTokens: p.UsageUpdated.CacheReadTokens, ContextTokensUsed: p.UsageUpdated.ContextTokensUsed,
			ContextTokensLimit: p.UsageUpdated.ContextTokensLimit, EstimatedCostUSD: p.UsageUpdated.EstimatedCostUsd,
			RemainingBudgetUSD: p.UsageUpdated.RemainingBudgetUsd,
		})
	case *pb.Envelope_Error:
		return json.Marshal(struct {
			Code        string `json:"code"`
			Message     string `json:"message"`
			Recoverable bool   `json:"recoverable"`
			Retryable   bool   `json:"retryable"`
			Detail      string `json:"detail,omitempty"`
		}{
			Code: p.Error.Code, Message: p.Error.Message, Recoverable: p.Error.Recoverable,
			Retryable: p.Error.Retryable, Detail: p.Error.Detail,
		})
	case *pb.Envelope_SessionStart:
		return json.Marshal(struct {
			WorkspaceID        string           `json:"workspace_id"`
			Prompt             string           `json:"prompt"`
			Model              string           `json:"model,omitempty"`
			Mode               string           `json:"mode,omitempty"`
			ReasoningEffort    string           `json:"reasoning_effort,omitempty"`
			CreateWorktree     bool             `json:"create_worktree"`
			Branch             string           `json:"branch,omitempty"`
			Attachments        []jsonAttachment `json:"attachments,omitempty"`
			CustomInstructions string           `json:"custom_instructions,omitempty"`
		}{
			WorkspaceID: p.SessionStart.WorkspaceId, Prompt: p.SessionStart.Prompt, Model: p.SessionStart.Model,
			Mode: agentModeToString(p.SessionStart.Mode), ReasoningEffort: p.SessionStart.ReasoningEffort,
			CreateWorktree: p.SessionStart.CreateWorktree, Branch: p.SessionStart.Branch,
			Attachments: attachmentsToJSON(p.SessionStart.Attachments), CustomInstructions: p.SessionStart.CustomInstructions,
		})
	case *pb.Envelope_SessionStop:
		return json.Marshal(struct {
			Force  bool   `json:"force"`
			Reason string `json:"reason,omitempty"`
		}{Force: p.SessionStop.Force, Reason: p.SessionStop.Reason})
	case *pb.Envelope_PromptSend:
		return json.Marshal(struct {
			Text           string           `json:"text"`
			Model          string           `json:"model,omitempty"`
			Mode           string           `json:"mode,omitempty"`
			Attachments    []jsonAttachment `json:"attachments,omitempty"`
			MentionedPaths []string         `json:"mentioned_paths,omitempty"`
			QueueIfRunning bool             `json:"queue_if_running"`
		}{
			Text: p.PromptSend.Text, Model: p.PromptSend.Model, Mode: agentModeToString(p.PromptSend.Mode),
			Attachments: attachmentsToJSON(p.PromptSend.Attachments), MentionedPaths: p.PromptSend.MentionedPaths,
			QueueIfRunning: p.PromptSend.QueueIfRunning,
		})
	case *pb.Envelope_PromptInterrupt:
		return json.Marshal(struct {
			Reason string `json:"reason,omitempty"`
		}{Reason: p.PromptInterrupt.Reason})
	case *pb.Envelope_PermissionRespond:
		return json.Marshal(struct {
			RequestID         string `json:"request_id"`
			Decision          string `json:"decision"`
			Scope             string `json:"scope,omitempty"`
			Reason            string `json:"reason,omitempty"`
			BiometricVerified bool   `json:"biometric_verified"`
		}{
			RequestID: p.PermissionRespond.RequestId, Decision: decisionToString(p.PermissionRespond.Decision),
			Scope: scopeToString(p.PermissionRespond.Scope), Reason: p.PermissionRespond.Reason,
			BiometricVerified: p.PermissionRespond.BiometricVerified,
		})
	case *pb.Envelope_ModeSet:
		return json.Marshal(struct {
			Mode string `json:"mode"`
		}{Mode: agentModeToString(p.ModeSet.Mode)})
	case *pb.Envelope_ModelSet:
		return json.Marshal(struct {
			Model           string `json:"model"`
			ReasoningEffort string `json:"reasoning_effort,omitempty"`
		}{Model: p.ModelSet.Model, ReasoningEffort: p.ModelSet.ReasoningEffort})
	case *pb.Envelope_TerminalInput:
		return json.Marshal(struct {
			TerminalID string `json:"terminal_id"`
			Data       []byte `json:"data"`
			Cols       uint32 `json:"cols,omitempty"`
			Rows       uint32 `json:"rows,omitempty"`
		}{TerminalID: p.TerminalInput.TerminalId, Data: p.TerminalInput.Data, Cols: p.TerminalInput.Cols, Rows: p.TerminalInput.Rows})
	case *pb.Envelope_FileRead:
		return json.Marshal(struct {
			WorkspaceID string `json:"workspace_id"`
			Path        string `json:"path"`
			StartLine   uint32 `json:"start_line,omitempty"`
			EndLine     uint32 `json:"end_line,omitempty"`
		}{WorkspaceID: p.FileRead.WorkspaceId, Path: p.FileRead.Path, StartLine: p.FileRead.StartLine, EndLine: p.FileRead.EndLine})
	case *pb.Envelope_GitStatus:
		return json.Marshal(struct {
			WorkspaceID string `json:"workspace_id"`
		}{WorkspaceID: p.GitStatus.WorkspaceId})
	case *pb.Envelope_GitCommit:
		return json.Marshal(struct {
			WorkspaceID string   `json:"workspace_id"`
			Message     string   `json:"message"`
			Paths       []string `json:"paths,omitempty"`
			StageAll    bool     `json:"stage_all"`
		}{WorkspaceID: p.GitCommit.WorkspaceId, Message: p.GitCommit.Message, Paths: p.GitCommit.Paths, StageAll: p.GitCommit.StageAll})
	case *pb.Envelope_Resume:
		return json.Marshal(struct {
			SID     string `json:"sid"`
			LastSeq uint64 `json:"last_seq"`
			Level   string `json:"level,omitempty"`
		}{SID: p.Resume.Sid, LastSeq: p.Resume.LastSeq, Level: subscriptionLevelToString(p.Resume.Level)})
	case *pb.Envelope_ModelsSync:
		models := make([]jsonModelInfo, len(p.ModelsSync.Models))
		for i, m := range p.ModelsSync.Models {
			models[i] = modelToJSON(m)
		}
		return json.Marshal(struct {
			Models []jsonModelInfo `json:"models"`
		}{Models: models})
	case *pb.Envelope_CustomModelUpsert:
		return json.Marshal(struct {
			Model     jsonModelInfo `json:"model"`
			APIKeyEnv string        `json:"api_key_env,omitempty"`
		}{Model: modelToJSON(p.CustomModelUpsert.Model), APIKeyEnv: p.CustomModelUpsert.ApiKeyEnv})
	case *pb.Envelope_CustomModelDelete:
		return json.Marshal(struct {
			ModelID string `json:"model_id"`
		}{ModelID: p.CustomModelDelete.ModelId})
	case *pb.Envelope_ModelsRefresh:
		return json.Marshal(struct {
			ProbeLocalEndpoints bool `json:"probe_local_endpoints"`
		}{ProbeLocalEndpoints: p.ModelsRefresh.ProbeLocalEndpoints})
	case *pb.Envelope_Unknown:
		return json.Marshal(struct {
			RawJSON  string `json:"raw_json,omitempty"`
			RawBytes []byte `json:"raw_bytes,omitempty"`
		}{RawJSON: p.Unknown.RawJson, RawBytes: p.Unknown.RawBytes})
	case nil:
		return json.RawMessage(`{}`), nil
	default:
		return nil, fmt.Errorf("unsupported payload type %T", p)
	}
}

func unmarshalPayloadJSON(env *pb.Envelope, raw json.RawMessage) error {
	if len(raw) == 0 {
		raw = json.RawMessage(`{}`)
	}
	switch env.Type {
	case "handshake.request":
		var v struct {
			MinV               uint32 `json:"min_v"`
			MaxV               uint32 `json:"max_v"`
			ClientID           string `json:"client_id"`
			ClientName         string `json:"client_name"`
			TsClientSend       int64  `json:"ts_client_send"`
			ClientEphemeralPub []byte `json:"client_ephemeral_pub"`
			Framing            string `json:"framing"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_HandshakeRequest{HandshakeRequest: &pb.HandshakeRequest{
			MinV: v.MinV, MaxV: v.MaxV, ClientId: v.ClientID, ClientName: v.ClientName,
			TsClientSend: v.TsClientSend, ClientEphemeralPub: v.ClientEphemeralPub, Framing: v.Framing,
		}}
	case "handshake.response":
		var v struct {
			NegotiatedV        uint32              `json:"negotiated_v"`
			MachineID          string              `json:"machine_id"`
			MachineName        string              `json:"machine_name"`
			BridgeVersion      string              `json:"bridge_version"`
			TsClientSend       int64               `json:"ts_client_send"`
			TsServerRecv       int64               `json:"ts_server_recv"`
			TsServerSend       int64               `json:"ts_server_send"`
			BridgeEphemeralPub []byte              `json:"bridge_ephemeral_pub"`
			Capabilities       []string            `json:"capabilities"`
			Workspaces         []jsonWorkspaceInfo `json:"workspaces"`
			Models             []jsonModelInfo     `json:"models"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		ws := make([]*pb.WorkspaceInfo, len(v.Workspaces))
		for i, w := range v.Workspaces {
			ws[i] = &pb.WorkspaceInfo{Id: w.ID, Name: w.Name, Path: w.Path, GitBranch: w.GitBranch, IsDirty: w.IsDirty}
		}
		models := make([]*pb.ModelInfo, len(v.Models))
		for i, m := range v.Models {
			models[i] = modelFromJSON(m)
		}
		env.Payload = &pb.Envelope_HandshakeResponse{HandshakeResponse: &pb.HandshakeResponse{
			NegotiatedV: v.NegotiatedV, MachineId: v.MachineID, MachineName: v.MachineName, BridgeVersion: v.BridgeVersion,
			TsClientSend: v.TsClientSend, TsServerRecv: v.TsServerRecv, TsServerSend: v.TsServerSend,
			BridgeEphemeralPub: v.BridgeEphemeralPub, Capabilities: v.Capabilities, Workspaces: ws, Models: models,
		}}
	case "heartbeat":
		var v struct {
			TsClientSend   int64  `json:"ts_client_send"`
			TsServerRecv   int64  `json:"ts_server_recv"`
			TsServerSend   int64  `json:"ts_server_send"`
			Online         bool   `json:"online"`
			ActiveSessions uint32 `json:"active_sessions"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_Heartbeat{Heartbeat: &pb.Heartbeat{
			TsClientSend: v.TsClientSend, TsServerRecv: v.TsServerRecv, TsServerSend: v.TsServerSend,
			Online: v.Online, ActiveSessions: v.ActiveSessions,
		}}
	case "command.ack":
		var v struct {
			IdempotencyKey string `json:"idempotency_key"`
			CommandType    string `json:"command_type"`
			Accepted       bool   `json:"accepted"`
			ErrorCode      string `json:"error_code"`
			ErrorMessage   string `json:"error_message"`
			ResultingSID   string `json:"resulting_sid"`
			TsBridgeRecv   int64  `json:"ts_bridge_recv"`
			ResponseJSON   string `json:"response_json"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_CommandAck{CommandAck: &pb.CommandAck{
			IdempotencyKey: v.IdempotencyKey, CommandType: v.CommandType, Accepted: v.Accepted,
			ErrorCode: v.ErrorCode, ErrorMessage: v.ErrorMessage, ResultingSid: v.ResultingSID,
			TsBridgeRecv: v.TsBridgeRecv, ResponseJson: v.ResponseJSON,
		}}
	case "subscription.set":
		var v struct {
			SID   string `json:"sid"`
			Level string `json:"level"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_SubscriptionSet{SubscriptionSet: &pb.SubscriptionSet{Sid: v.SID, Level: parseSubscriptionLevel(v.Level)}}
	case "session.list.request":
		var v struct {
			WorkspaceID string `json:"workspace_id"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_SessionListRequest{SessionListRequest: &pb.SessionListRequest{WorkspaceId: v.WorkspaceID}}
	case "session.list.response":
		var v struct {
			Sessions []jsonSessionSummary `json:"sessions"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		sess := make([]*pb.SessionSummary, len(v.Sessions))
		for i, s := range v.Sessions {
			sess[i] = &pb.SessionSummary{
				Sid: s.SID, MachineId: s.MachineID, WorkspaceId: s.WorkspaceID, WorkspaceName: s.WorkspaceName,
				Title: s.Title, Model: s.Model, Mode: parseAgentMode(s.Mode), State: parseSessionState(s.State),
				LastLine: s.LastLine, LastSeq: s.LastSeq, UpdatedAtMs: s.UpdatedAtMs, PendingApprovals: s.PendingApprovals, Adapter: s.Adapter,
			}
		}
		env.Payload = &pb.Envelope_SessionListResponse{SessionListResponse: &pb.SessionListResponse{Sessions: sess}}
	case "session.started":
		var v struct {
			WorkspaceID   string `json:"workspace_id"`
			WorkspaceName string `json:"workspace_name"`
			WorkspacePath string `json:"workspace_path"`
			Title         string `json:"title"`
			Model         string `json:"model"`
			Mode          string `json:"mode"`
			Adapter       string `json:"adapter"`
			GitBranch     string `json:"git_branch"`
			WorktreePath  string `json:"worktree_path"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_SessionStarted{SessionStarted: &pb.SessionStarted{
			WorkspaceId: v.WorkspaceID, WorkspaceName: v.WorkspaceName, WorkspacePath: v.WorkspacePath,
			Title: v.Title, Model: v.Model, Mode: parseAgentMode(v.Mode), Adapter: v.Adapter,
			GitBranch: v.GitBranch, WorktreePath: v.WorktreePath,
		}}
	case "session.status":
		var v struct {
			State            string `json:"state"`
			Detail           string `json:"detail"`
			ActiveToolCalls  uint32 `json:"active_tool_calls"`
			PendingApprovals uint32 `json:"pending_approvals"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_SessionStatus{SessionStatus: &pb.SessionStatusEvent{
			State: parseSessionState(v.State), Detail: v.Detail, ActiveToolCalls: v.ActiveToolCalls, PendingApprovals: v.PendingApprovals,
		}}
	case "message.delta":
		var v struct {
			MessageID      string `json:"message_id"`
			Role           string `json:"role"`
			Text           string `json:"text"`
			Coalesced      bool   `json:"coalesced"`
			CoalescedCount uint32 `json:"coalesced_count"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_MessageDelta{MessageDelta: &pb.MessageDelta{
			MessageId: v.MessageID, Role: v.Role, Text: v.Text, Coalesced: v.Coalesced, CoalescedCount: v.CoalescedCount,
		}}
	case "message.done":
		var v struct {
			MessageID       string `json:"message_id"`
			Role            string `json:"role"`
			FullText        string `json:"full_text"`
			ThinkingSummary string `json:"thinking_summary"`
			Model           string `json:"model"`
			DurationMs      uint64 `json:"duration_ms"`
			StopReason      string `json:"stop_reason"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_MessageDone{MessageDone: &pb.MessageDone{
			MessageId: v.MessageID, Role: v.Role, FullText: v.FullText, ThinkingSummary: v.ThinkingSummary,
			Model: v.Model, DurationMs: v.DurationMs, StopReason: v.StopReason,
		}}
	case "tool.call.started":
		var v struct {
			CallID        string `json:"call_id"`
			ToolName      string `json:"tool_name"`
			Title         string `json:"title"`
			Summary       string `json:"summary"`
			ArgumentsJSON string `json:"arguments_json"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_ToolCallStarted{ToolCallStarted: &pb.ToolCallStarted{
			CallId: v.CallID, ToolName: v.ToolName, Title: v.Title, Summary: v.Summary, ArgumentsJson: v.ArgumentsJSON,
		}}
	case "tool.call.output":
		var v struct {
			CallID   string `json:"call_id"`
			Chunk    string `json:"chunk"`
			IsStderr bool   `json:"is_stderr"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_ToolCallOutput{ToolCallOutput: &pb.ToolCallOutput{
			CallId: v.CallID, Chunk: v.Chunk, IsStderr: v.IsStderr,
		}}
	case "tool.call.done":
		var v struct {
			CallID        string `json:"call_id"`
			ToolName      string `json:"tool_name"`
			Success       bool   `json:"success"`
			DurationMs    uint64 `json:"duration_ms"`
			OutputPreview string `json:"output_preview"`
			ErrorMessage  string `json:"error_message"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_ToolCallDone{ToolCallDone: &pb.ToolCallDone{
			CallId: v.CallID, ToolName: v.ToolName, Success: v.Success, DurationMs: v.DurationMs,
			OutputPreview: v.OutputPreview, ErrorMessage: v.ErrorMessage,
		}}
	case "permission.requested":
		var v struct {
			RequestID         string   `json:"request_id"`
			CallID            string   `json:"call_id"`
			ToolName          string   `json:"tool_name"`
			Title             string   `json:"title"`
			Summary           string   `json:"summary"`
			RiskLevel         string   `json:"risk_level"`
			RiskReason        string   `json:"risk_reason"`
			Command           string   `json:"command"`
			FilePath          string   `json:"file_path"`
			DiffPreview       string   `json:"diff_preview"`
			AllowedScopes     []string `json:"allowed_scopes"`
			ExpiresAtMs       int64    `json:"expires_at_ms"`
			RequiresBiometric bool     `json:"requires_biometric"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		scopes := make([]pb.ApprovalScope, len(v.AllowedScopes))
		for i, s := range v.AllowedScopes {
			scopes[i] = parseScope(s)
		}
		env.Payload = &pb.Envelope_PermissionRequested{PermissionRequested: &pb.PermissionRequested{
			RequestId: v.RequestID, CallId: v.CallID, ToolName: v.ToolName, Title: v.Title, Summary: v.Summary,
			RiskLevel: parseRiskLevel(v.RiskLevel), RiskReason: v.RiskReason, Command: v.Command,
			FilePath: v.FilePath, DiffPreview: v.DiffPreview, AllowedScopes: scopes,
			ExpiresAtMs: v.ExpiresAtMs, RequiresBiometric: v.RequiresBiometric,
		}}
	case "permission.resolved":
		var v struct {
			RequestID  string `json:"request_id"`
			Decision   string `json:"decision"`
			Scope      string `json:"scope"`
			ResolvedBy string `json:"resolved_by"`
			Reason     string `json:"reason"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_PermissionResolved{PermissionResolved: &pb.PermissionResolved{
			RequestId: v.RequestID, Decision: parseDecision(v.Decision), Scope: parseScope(v.Scope),
			ResolvedBy: v.ResolvedBy, Reason: v.Reason,
		}}
	case "diff.proposed":
		var v struct {
			DiffID      string         `json:"diff_id"`
			FilePath    string         `json:"file_path"`
			Language    string         `json:"language"`
			ChangeKind  string         `json:"change_kind"`
			Additions   uint32         `json:"additions"`
			Deletions   uint32         `json:"deletions"`
			UnifiedDiff string         `json:"unified_diff"`
			Hunks       []jsonDiffHunk `json:"hunks"`
			TurnID      string         `json:"turn_id"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		hunks := make([]*pb.DiffHunk, len(v.Hunks))
		for i, h := range v.Hunks {
			hunks[i] = &pb.DiffHunk{HunkId: h.HunkID, OldStart: h.OldStart, OldLines: h.OldLines, NewStart: h.NewStart, NewLines: h.NewLines, Content: h.Content}
		}
		env.Payload = &pb.Envelope_DiffProposed{DiffProposed: &pb.DiffProposed{
			DiffId: v.DiffID, FilePath: v.FilePath, Language: v.Language, ChangeKind: parseFileChangeKind(v.ChangeKind),
			Additions: v.Additions, Deletions: v.Deletions, UnifiedDiff: v.UnifiedDiff, Hunks: hunks, TurnId: v.TurnID,
		}}
	case "file.changed":
		var v struct {
			FilePath   string `json:"file_path"`
			ChangeKind string `json:"change_kind"`
			Additions  uint32 `json:"additions"`
			Deletions  uint32 `json:"deletions"`
			TurnID     string `json:"turn_id"`
			SHA256     string `json:"sha256"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_FileChanged{FileChanged: &pb.FileChanged{
			FilePath: v.FilePath, ChangeKind: parseFileChangeKind(v.ChangeKind),
			Additions: v.Additions, Deletions: v.Deletions, TurnId: v.TurnID, Sha256: v.SHA256,
		}}
	case "terminal.data":
		var v struct {
			TerminalID         string `json:"terminal_id"`
			Title              string `json:"title"`
			Data               []byte `json:"data"`
			IsStderr           bool   `json:"is_stderr"`
			DroppedPriorFrames bool   `json:"dropped_prior_frames"`
			DroppedCount       uint32 `json:"dropped_count"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_TerminalData{TerminalData: &pb.TerminalData{
			TerminalId: v.TerminalID, Title: v.Title, Data: v.Data, IsStderr: v.IsStderr,
			DroppedPriorFrames: v.DroppedPriorFrames, DroppedCount: v.DroppedCount,
		}}
	case "test.result":
		var v struct {
			RunID      string         `json:"run_id"`
			Command    string         `json:"command"`
			Passed     uint32         `json:"passed"`
			Failed     uint32         `json:"failed"`
			Skipped    uint32         `json:"skipped"`
			DurationMs uint64         `json:"duration_ms"`
			Cases      []jsonTestCase `json:"cases"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		cases := make([]*pb.TestCaseResult, len(v.Cases))
		for i, c := range v.Cases {
			cases[i] = &pb.TestCaseResult{Name: c.Name, Suite: c.Suite, Status: c.Status, DurationMs: c.DurationMs, FailureMessage: c.FailureMessage, StackTrace: c.StackTrace, FilePath: c.FilePath, Line: c.Line}
		}
		env.Payload = &pb.Envelope_TestResult{TestResult: &pb.TestResult{
			RunId: v.RunID, Command: v.Command, Passed: v.Passed, Failed: v.Failed,
			Skipped: v.Skipped, DurationMs: v.DurationMs, Cases: cases,
		}}
	case "screenshot":
		var v struct {
			ScreenshotID string `json:"screenshot_id"`
			Title        string `json:"title"`
			MimeType     string `json:"mime_type"`
			Width        uint32 `json:"width"`
			Height       uint32 `json:"height"`
			SourceURL    string `json:"source_url"`
			ImageData    []byte `json:"image_data"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_Screenshot{Screenshot: &pb.ScreenshotEvent{
			ScreenshotId: v.ScreenshotID, Title: v.Title, MimeType: v.MimeType, Width: v.Width,
			Height: v.Height, SourceUrl: v.SourceURL, ImageData: v.ImageData,
		}}
	case "usage.updated":
		var v struct {
			Model              string  `json:"model"`
			InputTokens        uint64  `json:"input_tokens"`
			OutputTokens       uint64  `json:"output_tokens"`
			CacheReadTokens    uint64  `json:"cache_read_tokens"`
			ContextTokensUsed  uint64  `json:"context_tokens_used"`
			ContextTokensLimit uint64  `json:"context_tokens_limit"`
			EstimatedCostUSD   float64 `json:"estimated_cost_usd"`
			RemainingBudgetUSD float64 `json:"remaining_budget_usd"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_UsageUpdated{UsageUpdated: &pb.UsageUpdated{
			Model: v.Model, InputTokens: v.InputTokens, OutputTokens: v.OutputTokens, CacheReadTokens: v.CacheReadTokens,
			ContextTokensUsed: v.ContextTokensUsed, ContextTokensLimit: v.ContextTokensLimit,
			EstimatedCostUsd: v.EstimatedCostUSD, RemainingBudgetUsd: v.RemainingBudgetUSD,
		}}
	case "error":
		var v struct {
			Code        string `json:"code"`
			Message     string `json:"message"`
			Recoverable bool   `json:"recoverable"`
			Retryable   bool   `json:"retryable"`
			Detail      string `json:"detail"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_Error{Error: &pb.ErrorEvent{
			Code: v.Code, Message: v.Message, Recoverable: v.Recoverable, Retryable: v.Retryable, Detail: v.Detail,
		}}
	case "session.start":
		var v struct {
			WorkspaceID        string           `json:"workspace_id"`
			Prompt             string           `json:"prompt"`
			Model              string           `json:"model"`
			Mode               string           `json:"mode"`
			ReasoningEffort    string           `json:"reasoning_effort"`
			CreateWorktree     bool             `json:"create_worktree"`
			Branch             string           `json:"branch"`
			Attachments        []jsonAttachment `json:"attachments"`
			CustomInstructions string           `json:"custom_instructions"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_SessionStart{SessionStart: &pb.SessionStartCommand{
			WorkspaceId: v.WorkspaceID, Prompt: v.Prompt, Model: v.Model, Mode: parseAgentMode(v.Mode),
			ReasoningEffort: v.ReasoningEffort, CreateWorktree: v.CreateWorktree, Branch: v.Branch,
			Attachments: attachmentsFromJSON(v.Attachments), CustomInstructions: v.CustomInstructions,
		}}
	case "session.stop":
		var v struct {
			Force  bool   `json:"force"`
			Reason string `json:"reason"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_SessionStop{SessionStop: &pb.SessionStopCommand{Force: v.Force, Reason: v.Reason}}
	case "prompt.send":
		var v struct {
			Text           string           `json:"text"`
			Model          string           `json:"model"`
			Mode           string           `json:"mode"`
			Attachments    []jsonAttachment `json:"attachments"`
			MentionedPaths []string         `json:"mentioned_paths"`
			QueueIfRunning bool             `json:"queue_if_running"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_PromptSend{PromptSend: &pb.PromptSendCommand{
			Text: v.Text, Model: v.Model, Mode: parseAgentMode(v.Mode),
			Attachments: attachmentsFromJSON(v.Attachments), MentionedPaths: v.MentionedPaths, QueueIfRunning: v.QueueIfRunning,
		}}
	case "prompt.interrupt":
		var v struct {
			Reason string `json:"reason"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_PromptInterrupt{PromptInterrupt: &pb.PromptInterruptCommand{Reason: v.Reason}}
	case "permission.respond":
		var v struct {
			RequestID         string `json:"request_id"`
			Decision          string `json:"decision"`
			Scope             string `json:"scope"`
			Reason            string `json:"reason"`
			BiometricVerified bool   `json:"biometric_verified"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_PermissionRespond{PermissionRespond: &pb.PermissionRespondCommand{
			RequestId: v.RequestID, Decision: parseDecision(v.Decision), Scope: parseScope(v.Scope),
			Reason: v.Reason, BiometricVerified: v.BiometricVerified,
		}}
	case "mode.set":
		var v struct {
			Mode string `json:"mode"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_ModeSet{ModeSet: &pb.ModeSetCommand{Mode: parseAgentMode(v.Mode)}}
	case "model.set":
		var v struct {
			Model           string `json:"model"`
			ReasoningEffort string `json:"reasoning_effort"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_ModelSet{ModelSet: &pb.ModelSetCommand{Model: v.Model, ReasoningEffort: v.ReasoningEffort}}
	case "terminal.input":
		var v struct {
			TerminalID string `json:"terminal_id"`
			Data       []byte `json:"data"`
			Cols       uint32 `json:"cols"`
			Rows       uint32 `json:"rows"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_TerminalInput{TerminalInput: &pb.TerminalInputCommand{
			TerminalId: v.TerminalID, Data: v.Data, Cols: v.Cols, Rows: v.Rows,
		}}
	case "file.read":
		var v struct {
			WorkspaceID string `json:"workspace_id"`
			Path        string `json:"path"`
			StartLine   uint32 `json:"start_line"`
			EndLine     uint32 `json:"end_line"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_FileRead{FileRead: &pb.FileReadCommand{
			WorkspaceId: v.WorkspaceID, Path: v.Path, StartLine: v.StartLine, EndLine: v.EndLine,
		}}
	case "git.status":
		var v struct {
			WorkspaceID string `json:"workspace_id"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_GitStatus{GitStatus: &pb.GitStatusCommand{WorkspaceId: v.WorkspaceID}}
	case "git.commit":
		var v struct {
			WorkspaceID string   `json:"workspace_id"`
			Message     string   `json:"message"`
			Paths       []string `json:"paths"`
			StageAll    bool     `json:"stage_all"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_GitCommit{GitCommit: &pb.GitCommitCommand{
			WorkspaceId: v.WorkspaceID, Message: v.Message, Paths: v.Paths, StageAll: v.StageAll,
		}}
	case "resume":
		var v struct {
			SID     string `json:"sid"`
			LastSeq uint64 `json:"last_seq"`
			Level   string `json:"level"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_Resume{Resume: &pb.ResumeCommand{Sid: v.SID, LastSeq: v.LastSeq, Level: parseSubscriptionLevel(v.Level)}}
	case "models.sync":
		var v struct {
			Models []jsonModelInfo `json:"models"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		models := make([]*pb.ModelInfo, len(v.Models))
		for i, m := range v.Models {
			models[i] = modelFromJSON(m)
		}
		env.Payload = &pb.Envelope_ModelsSync{ModelsSync: &pb.ModelsSyncEvent{Models: models}}
	case "custom_model.upsert":
		var v struct {
			Model     jsonModelInfo `json:"model"`
			APIKeyEnv string        `json:"api_key_env"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_CustomModelUpsert{CustomModelUpsert: &pb.CustomModelUpsertCommand{Model: modelFromJSON(v.Model), ApiKeyEnv: v.APIKeyEnv}}
	case "custom_model.delete":
		var v struct {
			ModelID string `json:"model_id"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_CustomModelDelete{CustomModelDelete: &pb.CustomModelDeleteCommand{ModelId: v.ModelID}}
	case "models.refresh":
		var v struct {
			ProbeLocalEndpoints bool `json:"probe_local_endpoints"`
		}
		if err := json.Unmarshal(raw, &v); err != nil {
			return err
		}
		env.Payload = &pb.Envelope_ModelsRefresh{ModelsRefresh: &pb.ModelsRefreshCommand{ProbeLocalEndpoints: v.ProbeLocalEndpoints}}
	default:
		// Forward compatibility: preserve unrecognized future event types without failing.
		var u struct {
			RawJSON  string `json:"raw_json"`
			RawBytes []byte `json:"raw_bytes"`
		}
		if err := json.Unmarshal(raw, &u); err == nil && (u.RawJSON != "" || len(u.RawBytes) > 0) {
			env.Payload = &pb.Envelope_Unknown{Unknown: &pb.UnknownPayload{RawJson: u.RawJSON, RawBytes: u.RawBytes}}
		} else {
			env.Payload = &pb.Envelope_Unknown{Unknown: &pb.UnknownPayload{RawJson: string(raw)}}
		}
	}
	return nil
}
