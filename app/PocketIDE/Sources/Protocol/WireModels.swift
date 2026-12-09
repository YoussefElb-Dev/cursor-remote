import Foundation

// MARK: - Framing Constants

public enum WireFrameTag: UInt8, Sendable {
    case protobuf = 0x01
    case json = 0x02
    case encrypted = 0x03
}

public enum TransportPathKind: String, Codable, Sendable {
    case directLAN = "LAN Direct"
    case directP2P = "P2P Direct"
    case relayWSS = "Relay E2EE"
    case demo = "Demo Mode"
}

// MARK: - Canonical Wire Enums

public enum AgentMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case ask = "ask"
    case plan = "plan"
    case manualApprove = "manual_approve"
    case auto = "auto"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ask: return "Ask"
        case .plan: return "Plan"
        case .manualApprove: return "Manual"
        case .auto: return "Auto"
        }
    }

    public var iconName: String {
        switch self {
        case .ask: return "questionmark.bubble"
        case .plan: return "list.bullet.rectangle"
        case .manualApprove: return "hand.raised"
        case .auto: return "bolt.fill"
        }
    }
}

public enum SessionState: String, Codable, Sendable {
    case idle = "idle"
    case thinking = "thinking"
    case runningTool = "running_tool"
    case waitingApproval = "waiting_approval"
    case waitingInput = "waiting_input"
    case done = "done"
    case error = "error"
    case stopped = "stopped"

    public var displayName: String {
        switch self {
        case .idle: return "Idle"
        case .thinking: return "Thinking"
        case .runningTool: return "Running Tool"
        case .waitingApproval: return "Needs Approval"
        case .waitingInput: return "Waiting Input"
        case .done: return "Done"
        case .error: return "Error"
        case .stopped: return "Stopped"
        }
    }

    public var isActive: Bool {
        self == .thinking || self == .runningTool || self == .waitingApproval
    }
}

public enum SubscriptionLevel: String, Codable, CaseIterable, Sendable {
    case live = "live"
    case summary = "summary"
    case none = "none"

    public var displayName: String {
        switch self {
        case .live: return "Live"
        case .summary: return "Summary"
        case .none: return "Muted"
        }
    }
}

public enum RiskLevel: String, Codable, Sendable {
    case readOnly = "read_only"
    case write = "write"
    case network = "network"
    case destructive = "destructive"

    public var displayName: String {
        switch self {
        case .readOnly: return "Read Only"
        case .write: return "Write"
        case .network: return "Network"
        case .destructive: return "Destructive"
        }
    }
}

public enum PermissionDecision: String, Codable, Sendable {
    case approve = "approve"
    case deny = "deny"
}

public enum ApprovalScope: String, Codable, CaseIterable, Sendable, Identifiable {
    case once = "once"
    case session = "session"
    case folder = "folder"
    case always = "always"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .once: return "Once"
        case .session: return "This Session"
        case .folder: return "This Folder"
        case .always: return "Always"
        }
    }

    /// Client-side mirror of D011 policy rule: destructive commands NEVER allow `always`.
    public static func sanitizedScopes(for risk: RiskLevel, serverAllowed: [ApprovalScope]) -> [ApprovalScope] {
        let base = serverAllowed.isEmpty ? [.once, .session, .folder] : serverAllowed
        if risk == .destructive {
            let filtered = base.filter { $0 != .always }
            return filtered.isEmpty ? [.once] : filtered
        }
        return base
    }
}

// MARK: - Generic JSON Value (Forward-Compatible Unknown Events)

public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([JSONValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: JSONValue].self) {
            self = .object(obj)
        } else {
            self = .null
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let n): try container.encode(n)
        case .bool(let b): try container.encode(b)
        case .object(let o): try container.encode(o)
        case .array(let a): try container.encode(a)
        case .null: try container.encodeNil()
        }
    }
}

// MARK: - Canonical Wire Envelope

public struct WireEnvelope: Codable, Sendable {
    public var v: UInt32
    public var sid: String
    public var seq: UInt64
    public var type: String
    public var tsOrigin: Int64
    public var idempotencyKey: String?
    public var payload: JSONValue

    enum CodingKeys: String, CodingKey {
        case v, sid, seq, type, payload
        case tsOrigin = "ts_origin"
        case idempotencyKey = "idempotency_key"
    }

    public init(
        v: UInt32 = 1,
        sid: String = "",
        seq: UInt64 = 0,
        type: String,
        tsOrigin: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        idempotencyKey: String? = nil,
        payload: JSONValue = .object([:])
    ) {
        self.v = v
        self.sid = sid
        self.seq = seq
        self.type = type
        self.tsOrigin = tsOrigin
        self.idempotencyKey = idempotencyKey
        self.payload = payload
    }

    public func decodePayload<T: Decodable>(_ type: T.Type) throws -> T {
        let data = try JSONEncoder().encode(payload)
        return try JSONDecoder().decode(T.self, from: data)
    }

    public static func make<T: Encodable>(
        type: String,
        sid: String = "",
        idempotencyKey: String? = UUID().uuidString,
        payload: T
    ) throws -> WireEnvelope {
        let data = try JSONEncoder().encode(payload)
        let jsonValue = try JSONDecoder().decode(JSONValue.self, from: data)
        return WireEnvelope(
            v: 1,
            sid: sid,
            seq: 0,
            type: type,
            tsOrigin: Int64(Date().timeIntervalSince1970 * 1000),
            idempotencyKey: idempotencyKey,
            payload: jsonValue
        )
    }
}

// MARK: - Shared Domain Models

public struct ModelInfo: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var displayName: String
    public var speedLabel: String?
    public var contextWindow: UInt32?
    public var costLabel: String?
    public var supportsReasoningEffort: Bool?
    public var provider: String?
    public var providerLabel: String?
    public var endpoint: String?
    public var isCustom: Bool?
    public var isPinned: Bool?
    public var isEnabled: Bool?
    public var supportedEfforts: [String]?
    public var supportsVision: Bool?
    public var source: String?

    enum CodingKeys: String, CodingKey {
        case id, provider, endpoint, source
        case displayName = "display_name"
        case speedLabel = "speed_label"
        case contextWindow = "context_window"
        case costLabel = "cost_label"
        case supportsReasoningEffort = "supports_reasoning_effort"
        case providerLabel = "provider_label"
        case isCustom = "is_custom"
        case isPinned = "is_pinned"
        case isEnabled = "is_enabled"
        case supportedEfforts = "supported_efforts"
        case supportsVision = "supports_vision"
    }

    public var formattedContext: String {
        guard let ctx = contextWindow, ctx > 0 else { return "200k" }
        if ctx >= 1_000_000 { return "\(ctx / 1_000_000)M" }
        return "\(ctx / 1000)k"
    }
}

public struct WorkspaceInfo: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var path: String
    public var gitBranch: String?
    public var isDirty: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, path
        case gitBranch = "git_branch"
        case isDirty = "is_dirty"
    }
}

public struct SessionSummary: Codable, Identifiable, Equatable, Sendable {
    public var sid: String
    public var machineId: String?
    public var workspaceId: String?
    public var workspaceName: String?
    public var title: String?
    public var model: String?
    public var mode: AgentMode?
    public var state: SessionState?
    public var lastLine: String?
    public var lastSeq: UInt64?
    public var updatedAtMs: Int64?
    public var pendingApprovals: UInt32?
    public var adapter: String?

    public var id: String { sid }

    enum CodingKeys: String, CodingKey {
        case sid, title, model, mode, state, adapter
        case machineId = "machine_id"
        case workspaceId = "workspace_id"
        case workspaceName = "workspace_name"
        case lastLine = "last_line"
        case lastSeq = "last_seq"
        case updatedAtMs = "updated_at_ms"
        case pendingApprovals = "pending_approvals"
    }
}

public struct WireAttachment: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var mimeType: String
    public var sizeBytes: UInt64
    public var data: Data?
    public var workspacePath: String?

    enum CodingKeys: String, CodingKey {
        case id, name, data
        case mimeType = "mime_type"
        case sizeBytes = "size_bytes"
        case workspacePath = "workspace_path"
    }
}

// MARK: - Control & Event Payloads

public struct HandshakeRequestPayload: Codable, Sendable {
    public var minV: UInt32 = 1
    public var maxV: UInt32 = 1
    public var clientId: String
    public var clientName: String
    public var tsClientSend: Int64
    public var clientEphemeralPub: Data?
    public var framing: String = "json"

    enum CodingKeys: String, CodingKey {
        case framing
        case minV = "min_v"
        case maxV = "max_v"
        case clientId = "client_id"
        case clientName = "client_name"
        case tsClientSend = "ts_client_send"
        case clientEphemeralPub = "client_ephemeral_pub"
    }
}

public struct HandshakeResponsePayload: Codable, Sendable {
    public var negotiatedV: UInt32
    public var machineId: String?
    public var machineName: String?
    public var bridgeVersion: String?
    public var tsClientSend: Int64?
    public var tsServerRecv: Int64?
    public var tsServerSend: Int64?
    public var bridgeEphemeralPub: Data?
    public var capabilities: [String]?
    public var workspaces: [WorkspaceInfo]?
    public var models: [ModelInfo]?

    enum CodingKeys: String, CodingKey {
        case capabilities, workspaces, models
        case negotiatedV = "negotiated_v"
        case machineId = "machine_id"
        case machineName = "machine_name"
        case bridgeVersion = "bridge_version"
        case tsClientSend = "ts_client_send"
        case tsServerRecv = "ts_server_recv"
        case tsServerSend = "ts_server_send"
        case bridgeEphemeralPub = "bridge_ephemeral_pub"
    }
}

public struct HeartbeatPayload: Codable, Sendable {
    public var tsClientSend: Int64?
    public var tsServerRecv: Int64?
    public var tsServerSend: Int64?
    public var online: Bool?
    public var activeSessions: UInt32?

    enum CodingKeys: String, CodingKey {
        case online
        case tsClientSend = "ts_client_send"
        case tsServerRecv = "ts_server_recv"
        case tsServerSend = "ts_server_send"
        case activeSessions = "active_sessions"
    }
}

public struct CommandAckPayload: Codable, Sendable {
    public var idempotencyKey: String
    public var commandType: String
    public var accepted: Bool
    public var errorCode: String?
    public var errorMessage: String?
    public var resultingSid: String?
    public var tsBridgeRecv: Int64?
    public var responseJson: String?

    enum CodingKeys: String, CodingKey {
        case accepted
        case idempotencyKey = "idempotency_key"
        case commandType = "command_type"
        case errorCode = "error_code"
        case errorMessage = "error_message"
        case resultingSid = "resulting_sid"
        case tsBridgeRecv = "ts_bridge_recv"
        case responseJson = "response_json"
    }
}

public struct SessionListResponsePayload: Codable, Sendable {
    public var sessions: [SessionSummary]
}

public struct SessionStartedPayload: Codable, Sendable {
    public var workspaceId: String
    public var workspaceName: String
    public var workspacePath: String?
    public var title: String
    public var model: String
    public var mode: AgentMode?
    public var adapter: String?
    public var gitBranch: String?
    public var worktreePath: String?

    enum CodingKeys: String, CodingKey {
        case title, model, mode, adapter
        case workspaceId = "workspace_id"
        case workspaceName = "workspace_name"
        case workspacePath = "workspace_path"
        case gitBranch = "git_branch"
        case worktreePath = "worktree_path"
    }
}

public struct SessionStatusPayload: Codable, Sendable {
    public var state: SessionState
    public var detail: String?
    public var activeToolCalls: UInt32?
    public var pendingApprovals: UInt32?

    enum CodingKeys: String, CodingKey {
        case state, detail
        case activeToolCalls = "active_tool_calls"
        case pendingApprovals = "pending_approvals"
    }
}

public struct MessageDeltaPayload: Codable, Sendable {
    public var messageId: String?
    public var role: String?
    public var text: String
    public var coalesced: Bool?
    public var coalescedCount: UInt32?

    enum CodingKeys: String, CodingKey {
        case role, text, coalesced
        case messageId = "message_id"
        case coalescedCount = "coalesced_count"
    }
}

public struct MessageDonePayload: Codable, Sendable {
    public var messageId: String
    public var role: String
    public var fullText: String
    public var thinkingSummary: String?
    public var model: String?
    public var durationMs: UInt64?
    public var stopReason: String?

    enum CodingKeys: String, CodingKey {
        case role, model
        case messageId = "message_id"
        case fullText = "full_text"
        case thinkingSummary = "thinking_summary"
        case durationMs = "duration_ms"
        case stopReason = "stop_reason"
    }
}

public struct ToolCallStartedPayload: Codable, Sendable {
    public var callId: String
    public var toolName: String
    public var title: String
    public var summary: String?
    public var argumentsJson: String?

    enum CodingKeys: String, CodingKey {
        case title, summary
        case callId = "call_id"
        case toolName = "tool_name"
        case argumentsJson = "arguments_json"
    }
}

public struct ToolCallOutputPayload: Codable, Sendable {
    public var callId: String
    public var chunk: String
    public var isStderr: Bool?

    enum CodingKeys: String, CodingKey {
        case chunk
        case callId = "call_id"
        case isStderr = "is_stderr"
    }
}

public struct ToolCallDonePayload: Codable, Sendable {
    public var callId: String
    public var toolName: String
    public var success: Bool
    public var durationMs: UInt64?
    public var outputPreview: String?
    public var errorMessage: String?

    enum CodingKeys: String, CodingKey {
        case success
        case callId = "call_id"
        case toolName = "tool_name"
        case durationMs = "duration_ms"
        case outputPreview = "output_preview"
        case errorMessage = "error_message"
    }
}

public struct PermissionRequestedPayload: Codable, Identifiable, Equatable, Sendable {
    public var requestId: String
    public var callId: String?
    public var toolName: String
    public var title: String
    public var summary: String?
    public var riskLevel: RiskLevel
    public var riskReason: String?
    public var command: String?
    public var filePath: String?
    public var diffPreview: String?
    public var allowedScopes: [ApprovalScope]?
    public var expiresAtMs: Int64?
    public var requiresBiometric: Bool?
    public var sid: String?

    public var id: String { requestId }

    enum CodingKeys: String, CodingKey {
        case title, summary, command, sid
        case requestId = "request_id"
        case callId = "call_id"
        case toolName = "tool_name"
        case riskLevel = "risk_level"
        case riskReason = "risk_reason"
        case filePath = "file_path"
        case diffPreview = "diff_preview"
        case allowedScopes = "allowed_scopes"
        case expiresAtMs = "expires_at_ms"
        case requiresBiometric = "requires_biometric"
    }
}

public struct PermissionResolvedPayload: Codable, Sendable {
    public var requestId: String
    public var decision: PermissionDecision
    public var scope: ApprovalScope?
    public var resolvedBy: String?
    public var reason: String?

    enum CodingKeys: String, CodingKey {
        case decision, scope, reason
        case requestId = "request_id"
        case resolvedBy = "resolved_by"
    }
}

public struct DiffHunk: Codable, Identifiable, Equatable, Sendable {
    public var hunkId: String
    public var oldStart: UInt32
    public var oldLines: UInt32
    public var newStart: UInt32
    public var newLines: UInt32
    public var content: String

    public var id: String { hunkId }

    enum CodingKeys: String, CodingKey {
        case content
        case hunkId = "hunk_id"
        case oldStart = "old_start"
        case oldLines = "old_lines"
        case newStart = "new_start"
        case newLines = "new_lines"
    }
}

public struct DiffProposedPayload: Codable, Identifiable, Equatable, Sendable {
    public var diffId: String
    public var filePath: String
    public var language: String?
    public var changeKind: String
    public var additions: UInt32
    public var deletions: UInt32
    public var unifiedDiff: String
    public var hunks: [DiffHunk]?
    public var turnId: String?

    public var id: String { diffId }

    enum CodingKeys: String, CodingKey {
        case language, additions, deletions, hunks
        case diffId = "diff_id"
        case filePath = "file_path"
        case changeKind = "change_kind"
        case unifiedDiff = "unified_diff"
        case turnId = "turn_id"
    }
}

public struct FileChangedPayload: Codable, Equatable, Sendable {
    public var filePath: String
    public var changeKind: String
    public var additions: UInt32
    public var deletions: UInt32
    public var turnId: String?
    public var sha256: String?

    enum CodingKeys: String, CodingKey {
        case additions, deletions, sha256
        case filePath = "file_path"
        case changeKind = "change_kind"
        case turnId = "turn_id"
    }
}

public struct TerminalDataPayload: Codable, Sendable {
    public var terminalId: String
    public var title: String?
    public var data: Data
    public var isStderr: Bool?
    public var droppedPriorFrames: Bool?
    public var droppedCount: UInt32?

    enum CodingKeys: String, CodingKey {
        case title, data
        case terminalId = "terminal_id"
        case isStderr = "is_stderr"
        case droppedPriorFrames = "dropped_prior_frames"
        case droppedCount = "dropped_count"
    }
}

public struct TestCaseResultItem: Codable, Identifiable, Equatable, Sendable {
    public var name: String
    public var suite: String?
    public var status: String
    public var durationMs: UInt64?
    public var failureMessage: String?
    public var stackTrace: String?
    public var filePath: String?
    public var line: UInt32?

    public var id: String { "\(suite ?? "")::\(name)" }

    enum CodingKeys: String, CodingKey {
        case name, suite, status, line
        case durationMs = "duration_ms"
        case failureMessage = "failure_message"
        case stackTrace = "stack_trace"
        case filePath = "file_path"
    }
}

public struct TestResultPayload: Codable, Identifiable, Equatable, Sendable {
    public var runId: String
    public var command: String
    public var passed: UInt32
    public var failed: UInt32
    public var skipped: UInt32
    public var durationMs: UInt64
    public var cases: [TestCaseResultItem]?

    public var id: String { runId }

    enum CodingKeys: String, CodingKey {
        case command, passed, failed, skipped, cases
        case runId = "run_id"
        case durationMs = "duration_ms"
    }
}

public struct ScreenshotPayload: Codable, Identifiable, Equatable, Sendable {
    public var screenshotId: String
    public var title: String?
    public var mimeType: String
    public var width: UInt32
    public var height: UInt32
    public var sourceUrl: String?
    public var imageData: Data

    public var id: String { screenshotId }

    enum CodingKeys: String, CodingKey {
        case title, width, height
        case screenshotId = "screenshot_id"
        case mimeType = "mime_type"
        case sourceUrl = "source_url"
        case imageData = "image_data"
    }
}

public struct UsageUpdatedPayload: Codable, Equatable, Sendable {
    public var model: String
    public var inputTokens: UInt64
    public var outputTokens: UInt64
    public var cacheReadTokens: UInt64
    public var contextTokensUsed: UInt64
    public var contextTokensLimit: UInt64
    public var estimatedCostUsd: Double
    public var remainingBudgetUsd: Double

    enum CodingKeys: String, CodingKey {
        case model
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cacheReadTokens = "cache_read_tokens"
        case contextTokensUsed = "context_tokens_used"
        case contextTokensLimit = "context_tokens_limit"
        case estimatedCostUsd = "estimated_cost_usd"
        case remainingBudgetUsd = "remaining_budget_usd"
    }
}

public struct ErrorEventPayload: Codable, Sendable {
    public var code: String
    public var message: String
    public var recoverable: Bool
    public var retryable: Bool
    public var detail: String?
}

public struct ModelsSyncPayload: Codable, Sendable {
    public var models: [ModelInfo]
}

// MARK: - Command Payloads

public struct SessionStartCommandPayload: Codable, Sendable {
    public var workspaceId: String
    public var prompt: String
    public var model: String
    public var mode: AgentMode
    public var reasoningEffort: String?
    public var createWorktree: Bool
    public var branch: String?
    public var attachments: [WireAttachment]?
    public var customInstructions: String?

    enum CodingKeys: String, CodingKey {
        case prompt, model, mode, branch, attachments
        case workspaceId = "workspace_id"
        case reasoningEffort = "reasoning_effort"
        case createWorktree = "create_worktree"
        case customInstructions = "custom_instructions"
    }
}

public struct PromptSendCommandPayload: Codable, Sendable {
    public var text: String
    public var model: String?
    public var mode: AgentMode?
    public var attachments: [WireAttachment]?
    public var mentionedPaths: [String]?
    public var queueIfRunning: Bool

    enum CodingKeys: String, CodingKey {
        case text, model, mode, attachments
        case mentionedPaths = "mentioned_paths"
        case queueIfRunning = "queue_if_running"
    }
}

public struct PermissionRespondCommandPayload: Codable, Sendable {
    public var requestId: String
    public var decision: PermissionDecision
    public var scope: ApprovalScope
    public var reason: String?
    public var biometricVerified: Bool

    enum CodingKeys: String, CodingKey {
        case decision, scope, reason
        case requestId = "request_id"
        case biometricVerified = "biometric_verified"
    }
}

public struct ResumeCommandPayload: Codable, Sendable {
    public var sid: String
    public var lastSeq: UInt64
    public var level: SubscriptionLevel

    enum CodingKeys: String, CodingKey {
        case sid, level
        case lastSeq = "last_seq"
    }
}

public struct SubscriptionSetPayload: Codable, Sendable {
    public var sid: String
    public var level: SubscriptionLevel
}

public struct CustomModelUpsertPayload: Codable, Sendable {
    public var model: ModelInfo
    public var apiKeyEnv: String?

    enum CodingKeys: String, CodingKey {
        case model
        case apiKeyEnv = "api_key_env"
    }
}

public struct CustomModelDeletePayload: Codable, Sendable {
    public var modelId: String
    enum CodingKeys: String, CodingKey { case modelId = "model_id" }
}

public struct ModelsRefreshPayload: Codable, Sendable {
    public var probeLocalEndpoints: Bool
    enum CodingKeys: String, CodingKey { case probeLocalEndpoints = "probe_local_endpoints" }
}

public struct FileReadCommandPayload: Codable, Sendable {
    public var workspaceId: String
    public var path: String
    public var startLine: UInt32?
    public var endLine: UInt32?

    enum CodingKeys: String, CodingKey {
        case path
        case workspaceId = "workspace_id"
        case startLine = "start_line"
        case endLine = "end_line"
    }
}

public struct GitStatusCommandPayload: Codable, Sendable {
    public var workspaceId: String
    enum CodingKeys: String, CodingKey { case workspaceId = "workspace_id" }
}

public struct GitCommitCommandPayload: Codable, Sendable {
    public var workspaceId: String
    public var message: String
    public var paths: [String]?
    public var stageAll: Bool

    enum CodingKeys: String, CodingKey {
        case message, paths
        case workspaceId = "workspace_id"
        case stageAll = "stage_all"
    }
}

public struct TerminalInputCommandPayload: Codable, Sendable {
    public var terminalId: String
    public var data: Data
    public var cols: UInt32?
    public var rows: UInt32?

    enum CodingKeys: String, CodingKey {
        case data, cols, rows
        case terminalId = "terminal_id"
    }
}

public struct PairingMachine: Codable, Identifiable, Equatable, Sendable {
    public var machineId: String
    public var machineName: String
    public var lanHost: String
    public var tcpPort: Int
    public var httpPort: Int
    public var relayURL: String
    public var bridgePubKeyB64: String
    public var sasCode: String
    public var pairedAt: Date

    public var id: String { machineId }
}
