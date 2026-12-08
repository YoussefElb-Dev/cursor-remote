import Foundation
import ActivityKit

public enum AppGroupConstants {
    public static let suiteName = "group.com.cursorremote.shared"
    public static let tasksKey = "cursor_remote_widget_tasks_v1"
    public static let pendingActionsKey = "cursor_remote_pending_actions_v1"
    public static let sharedInboxKey = "cursor_remote_share_inbox_v1"
    public static let hostOnlineKey = "cursor_remote_host_online_v1"
    public static let hostNameKey = "cursor_remote_host_name_v1"

    public static var sharedDefaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }
}

public enum CursorMode: String, Codable, CaseIterable, Identifiable {
    case agent, ask, plan, debug
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .agent: return "Agent"
        case .ask: return "Ask"
        case .plan: return "Plan"
        case .debug: return "Debug"
        }
    }
    public var iconName: String {
        switch self {
        case .agent: return "sparkles"
        case .ask: return "bubble.left.and.text.bubble.right"
        case .plan: return "list.bullet.rectangle.portrait"
        case .debug: return "ladybug"
        }
    }
}

public enum ReasoningEffort: String, Codable, CaseIterable, Identifiable {
    case minimal, low, medium, high, max
    public var id: String { rawValue }
    public var label: String { rawValue.capitalized }
}

public enum ConnectionRoute: String, Codable {
    case lan, relay, demo, offline
    public var label: String {
        switch self {
        case .lan: return "LAN Direct"
        case .relay: return "Encrypted Relay"
        case .demo: return "Sandbox Demo"
        case .offline: return "Offline"
        }
    }
}

public enum AgentTaskStatus: String, Codable, Hashable {
    case idle
    case thinking
    case streaming
    case runningTool
    case awaitingApproval
    case completed
    case failed
    case cancelled

    public var label: String {
        switch self {
        case .idle: return "Idle"
        case .thinking: return "Thinking"
        case .streaming: return "Streaming"
        case .runningTool: return "Running Tool"
        case .awaitingApproval: return "Permission Needed"
        case .completed: return "Completed"
        case .failed: return "Failed"
        case .cancelled: return "Stopped"
        }
    }
}

public enum PermissionRiskLevel: String, Codable, Hashable {
    case readOnly
    case fileEdit
    case network
    case destructiveShell

    public var label: String {
        switch self {
        case .readOnly: return "Read-Only"
        case .fileEdit: return "File Edit"
        case .network: return "Network"
        case .destructiveShell: return "Destructive Shell"
        }
    }
}

public enum PermissionDecision: String, Codable, Hashable {
    case approve
    case approveSession
    case deny
}

public struct ModelDescriptor: Codable, Identifiable, Hashable {
    public let id: String
    public let displayName: String
    public let provider: String
    public let providerLabel: String
    public let endpoint: String?
    public let contextWindow: Int
    public let supportsReasoningEffort: Bool
    public let supportedEfforts: [ReasoningEffort]?
    public let supportsVision: Bool
    public let supportsAudio: Bool?
    public let isCustom: Bool
    public let isEnabled: Bool
    public var isPinned: Bool?
    public let source: String

    public init(
        id: String,
        displayName: String,
        provider: String,
        providerLabel: String,
        endpoint: String? = nil,
        contextWindow: Int = 200_000,
        supportsReasoningEffort: Bool = true,
        supportedEfforts: [ReasoningEffort]? = [.low, .medium, .high],
        supportsVision: Bool = true,
        supportsAudio: Bool? = false,
        isCustom: Bool = false,
        isEnabled: Bool = true,
        isPinned: Bool? = false,
        source: String = "builtin"
    ) {
        self.id = id
        self.displayName = displayName
        self.provider = provider
        self.providerLabel = providerLabel
        self.endpoint = endpoint
        self.contextWindow = contextWindow
        self.supportsReasoningEffort = supportsReasoningEffort
        self.supportedEfforts = supportedEfforts
        self.supportsVision = supportsVision
        self.supportsAudio = supportsAudio
        self.isCustom = isCustom
        self.isEnabled = isEnabled
        self.isPinned = isPinned
        self.source = source
    }
}

public struct HostTelemetry: Codable, Hashable {
    public var cpuPercent: Int
    public var memoryUsedGb: Double
    public var memoryTotalGb: Double
    public var uptimeSec: Int
    public var keepAwakeEnabled: Bool
    public var cursorIdeConnected: Bool
    public var activeWindowCount: Int

    public init(
        cpuPercent: Int = 18,
        memoryUsedGb: Double = 14.2,
        memoryTotalGb: Double = 32.0,
        uptimeSec: Int = 18420,
        keepAwakeEnabled: Bool = true,
        cursorIdeConnected: Bool = true,
        activeWindowCount: Int = 2
    ) {
        self.cpuPercent = cpuPercent
        self.memoryUsedGb = memoryUsedGb
        self.memoryTotalGb = memoryTotalGb
        self.uptimeSec = uptimeSec
        self.keepAwakeEnabled = keepAwakeEnabled
        self.cursorIdeConnected = cursorIdeConnected
        self.activeWindowCount = activeWindowCount
    }
}

public struct HostInfo: Codable, Identifiable, Hashable {
    public var id: String { hostId }
    public let hostId: String
    public let hostName: String
    public let platform: String
    public let osVersion: String
    public let daemonVersion: String
    public let lanAddresses: [String]
    public let lanPort: Int
    public let relayUrl: String?
    public let publicKeyBase64: String
    public let fingerprint: String
    public var telemetry: HostTelemetry
}

public struct WorkspaceInfo: Codable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let path: String
    public var gitBranch: String?
    public var gitDirtyCount: Int
    public var isActive: Bool
    public var openTabs: [String]
    public var runningTerminals: Int
    public var activeTasksCount: Int
}

public struct MessageAttachment: Codable, Identifiable, Hashable {
    public let id: String
    public let kind: String
    public let fileName: String
    public let mimeType: String
    public let sizeBytes: Int
    public let dataBase64: String?
    public let savedWorkspacePath: String?
    public let transcript: String?
    public let durationSec: Double?

    public init(
        id: String = UUID().uuidString,
        kind: String,
        fileName: String,
        mimeType: String,
        sizeBytes: Int,
        dataBase64: String? = nil,
        savedWorkspacePath: String? = nil,
        transcript: String? = nil,
        durationSec: Double? = nil
    ) {
        self.id = id
        self.kind = kind
        self.fileName = fileName
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.dataBase64 = dataBase64
        self.savedWorkspacePath = savedWorkspacePath
        self.transcript = transcript
        self.durationSec = durationSec
    }
}

public struct PermissionRequest: Codable, Identifiable, Hashable {
    public let id: String
    public let sessionId: String
    public let workspaceId: String
    public let workspaceName: String
    public let toolName: String
    public let title: String
    public let summary: String
    public let commandOrDiff: String?
    public let filePaths: [String]?
    public let riskLevel: PermissionRiskLevel
    public let requiresBiometric: Bool
    public let createdAt: String
}

public struct AutoApproveRule: Codable, Identifiable, Hashable {
    public let id: String
    public var name: String
    public var toolPattern: String
    public var commandPattern: String?
    public var riskLevels: [PermissionRiskLevel]
    public var enabled: Bool
}

public struct AskQuestionOption: Codable, Identifiable, Hashable {
    public let id: String
    public let label: String
}

public struct AskQuestionItem: Codable, Identifiable, Hashable {
    public let id: String
    public let prompt: String
    public let allowMultiple: Bool
    public let options: [AskQuestionOption]
}

public struct AskQuestionPrompt: Codable, Identifiable, Hashable {
    public let id: String
    public let sessionId: String
    public let title: String?
    public let questions: [AskQuestionItem]
}

public struct PlanTodoItem: Codable, Identifiable, Hashable {
    public let id: String
    public let content: String
    public var status: String
}

public struct PlanReviewPayload: Codable, Identifiable, Hashable {
    public let id: String
    public let sessionId: String
    public let title: String
    public let markdown: String
    public var todos: [PlanTodoItem]
}

public struct ToolCallRecord: Codable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let summary: String
    public var status: String
    public let startedAt: String
    public var finishedAt: String?
    public var outputPreview: String?
}

public struct DiffStats: Codable, Hashable {
    public let filesChanged: Int
    public let additions: Int
    public let deletions: Int
}

public struct ChatMessage: Codable, Identifiable, Hashable {
    public let id: String
    public let sessionId: String
    public let role: String
    public var content: String
    public var thinkingSummary: String?
    public var modelId: String?
    public var mode: CursorMode?
    public var attachments: [MessageAttachment]?
    public var toolCalls: [ToolCallRecord]?
    public var diffStats: DiffStats?
    public let createdAt: String
    public var isStreaming: Bool?
}

public struct ChatSession: Codable, Identifiable, Hashable {
    public let id: String
    public var workspaceId: String
    public var title: String
    public var modelId: String
    public var mode: CursorMode
    public var reasoningEffort: ReasoningEffort
    public var maxMode: Bool
    public var status: AgentTaskStatus
    public var contextTokensUsed: Int
    public var contextTokensLimit: Int
    public var updatedAt: String
    public var unreadCount: Int
    public var isPinned: Bool?
    public var messages: [ChatMessage]

    public init(
        id: String,
        workspaceId: String,
        title: String,
        modelId: String,
        mode: CursorMode,
        reasoningEffort: ReasoningEffort,
        maxMode: Bool,
        status: AgentTaskStatus,
        contextTokensUsed: Int,
        contextTokensLimit: Int,
        updatedAt: String,
        unreadCount: Int,
        isPinned: Bool? = false,
        messages: [ChatMessage]
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.title = title
        self.modelId = modelId
        self.mode = mode
        self.reasoningEffort = reasoningEffort
        self.maxMode = maxMode
        self.status = status
        self.contextTokensUsed = contextTokensUsed
        self.contextTokensLimit = contextTokensLimit
        self.updatedAt = updatedAt
        self.unreadCount = unreadCount
        self.isPinned = isPinned
        self.messages = messages
    }
}

public struct PendingApprovalSummary: Codable, Hashable {
    public let requestId: String
    public let title: String
    public let toolName: String
    public let riskLevel: PermissionRiskLevel
}

public struct LiveActivitySnapshot: Codable, Identifiable, Hashable {
    public var id: String { taskId }
    public let taskId: String
    public let sessionId: String
    public let workspaceName: String
    public let modelName: String
    public var status: AgentTaskStatus
    public var currentStep: String
    public var progress: Double
    public var activeTasksCount: Int
    public var pendingApprovalsCount: Int
    public var pendingApproval: PendingApprovalSummary?
    public let startedAt: String
    public var updatedAt: String
}

public struct FileNode: Codable, Identifiable, Hashable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let sizeBytes: Int?
    public let gitStatus: String?
    public let children: [FileNode]?
}

public struct GitDiffLine: Codable, Identifiable, Hashable {
    public var id: String { "\(type)-\(oldLine ?? -1)-\(newLine ?? -1)-\(content.prefix(16))" }
    public let type: String
    public let content: String
    public let oldLine: Int?
    public let newLine: Int?
}

public struct GitDiffHunk: Codable, Identifiable, Hashable {
    public let id: String
    public let header: String
    public let oldStart: Int
    public let newStart: Int
    public let lines: [GitDiffLine]
}

public struct GitDiffFile: Codable, Identifiable, Hashable {
    public var id: String { path }
    public let path: String
    public let status: String
    public let additions: Int
    public let deletions: Int
    public let hunks: [GitDiffHunk]
}

public struct TerminalSessionInfo: Codable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let cwd: String
    public var isRunning: Bool
    public var lastExitCode: Int?
    public var recentOutput: String
}

public struct DiagnosticItem: Codable, Identifiable, Hashable {
    public let id: String
    public let filePath: String
    public let line: Int
    public let column: Int
    public let severity: String
    public let source: String
    public let message: String
}

public struct McpToolEntry: Codable, Identifiable, Hashable {
    public var id: String { name }
    public let name: String
    public var enabled: Bool
}

public struct McpServerStatus: Codable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let status: String
    public var tools: [McpToolEntry]
}

public struct CursorRuleInfo: Codable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let path: String
    public let scope: String
    public var enabled: Bool
}

public struct PairingQrPayload: Codable, Hashable {
    public let v: Int
    public let hostId: String
    public let hostName: String
    public let lanUrl: String
    public let relayUrl: String?
    public let hostPublicKey: String
    public let pairingCode: String
    public let fingerprint: String
    public let expiresAt: String
}

public struct EncryptedEnvelope: Codable {
    public let v: Int
    public let type: String
    public let sessionId: String
    public let senderId: String
    public let nonceBase64: String
    public let ciphertextBase64: String
    public let tagBase64: String
    public let ts: Int64
}

public struct QueuedWidgetAction: Codable, Identifiable, Hashable {
    public let id: String
    public let action: String
    public let targetId: String
    public let createdAt: Date

    public init(id: String = UUID().uuidString, action: String, targetId: String, createdAt: Date = Date()) {
        self.id = id
        self.action = action
        self.targetId = targetId
        self.createdAt = createdAt
    }
}

public struct CursorRemoteActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var modelName: String
        public var status: AgentTaskStatus
        public var currentStep: String
        public var progress: Double
        public var activeTasksCount: Int
        public var pendingApprovalsCount: Int
        public var pendingRequestId: String?
        public var pendingTitle: String?
        public var pendingToolName: String?
        public var pendingRiskLevel: PermissionRiskLevel?
        public var startedAt: Date
        public var updatedAt: Date

        public init(
            modelName: String,
            status: AgentTaskStatus,
            currentStep: String,
            progress: Double,
            activeTasksCount: Int,
            pendingApprovalsCount: Int,
            pendingRequestId: String? = nil,
            pendingTitle: String? = nil,
            pendingToolName: String? = nil,
            pendingRiskLevel: PermissionRiskLevel? = nil,
            startedAt: Date = Date(),
            updatedAt: Date = Date()
        ) {
            self.modelName = modelName
            self.status = status
            self.currentStep = currentStep
            self.progress = progress
            self.activeTasksCount = activeTasksCount
            self.pendingApprovalsCount = pendingApprovalsCount
            self.pendingRequestId = pendingRequestId
            self.pendingTitle = pendingTitle
            self.pendingToolName = pendingToolName
            self.pendingRiskLevel = pendingRiskLevel
            self.startedAt = startedAt
            self.updatedAt = updatedAt
        }
    }

    public var taskId: String
    public var sessionId: String
    public var workspaceName: String

    public init(taskId: String, sessionId: String, workspaceName: String) {
        self.taskId = taskId
        self.sessionId = sessionId
        self.workspaceName = workspaceName
    }
}

public enum SharedStateBridge {
    public static func saveSnapshots(_ snapshots: [LiveActivitySnapshot], hostName: String, isOnline: Bool) {
        let defaults = AppGroupConstants.sharedDefaults
        if let data = try? JSONEncoder().encode(snapshots) {
            defaults.set(data, forKey: AppGroupConstants.tasksKey)
        }
        defaults.set(hostName, forKey: AppGroupConstants.hostNameKey)
        defaults.set(isOnline, forKey: AppGroupConstants.hostOnlineKey)
    }

    public static func loadSnapshots() -> [LiveActivitySnapshot] {
        let defaults = AppGroupConstants.sharedDefaults
        guard let data = defaults.data(forKey: AppGroupConstants.tasksKey),
              let decoded = try? JSONDecoder().decode([LiveActivitySnapshot].self, from: data) else {
            return sampleSnapshots()
        }
        return decoded.isEmpty ? sampleSnapshots() : decoded
    }

    public static func isHostOnline() -> Bool {
        let defaults = AppGroupConstants.sharedDefaults
        if defaults.object(forKey: AppGroupConstants.hostOnlineKey) == nil { return true }
        return defaults.bool(forKey: AppGroupConstants.hostOnlineKey)
    }

    public static func hostName() -> String {
        AppGroupConstants.sharedDefaults.string(forKey: AppGroupConstants.hostNameKey) ?? "MacBook-Pro-Workstation"
    }

    public static func enqueueAction(_ action: QueuedWidgetAction) {
        var list = loadQueuedActions()
        list.append(action)
        if let data = try? JSONEncoder().encode(list) {
            AppGroupConstants.sharedDefaults.set(data, forKey: AppGroupConstants.pendingActionsKey)
        }
        applyOptimisticActionToSnapshots(action)
    }

    public static func loadQueuedActions() -> [QueuedWidgetAction] {
        guard let data = AppGroupConstants.sharedDefaults.data(forKey: AppGroupConstants.pendingActionsKey),
              let decoded = try? JSONDecoder().decode([QueuedWidgetAction].self, from: data) else {
            return []
        }
        return decoded
    }

    public static func consumeQueuedActions() -> [QueuedWidgetAction] {
        let actions = loadQueuedActions()
        AppGroupConstants.sharedDefaults.removeObject(forKey: AppGroupConstants.pendingActionsKey)
        return actions
    }

    public static func saveSharedInboxText(_ text: String) {
        AppGroupConstants.sharedDefaults.set(text, forKey: AppGroupConstants.sharedInboxKey)
    }

    public static func consumeSharedInboxText() -> String? {
        let text = AppGroupConstants.sharedDefaults.string(forKey: AppGroupConstants.sharedInboxKey)
        AppGroupConstants.sharedDefaults.removeObject(forKey: AppGroupConstants.sharedInboxKey)
        return text
    }

    private static func applyOptimisticActionToSnapshots(_ action: QueuedWidgetAction) {
        var snapshots = loadSnapshots()
        for idx in snapshots.indices {
            if action.action == "approve" || action.action == "deny" {
                if snapshots[idx].pendingApproval?.requestId == action.targetId {
                    snapshots[idx].pendingApproval = nil
                    snapshots[idx].pendingApprovalsCount = max(0, snapshots[idx].pendingApprovalsCount - 1)
                    snapshots[idx].status = action.action == "approve" ? .runningTool : .cancelled
                    snapshots[idx].currentStep = action.action == "approve" ? "Approved — continuing execution" : "Permission denied from widget"
                    snapshots[idx].progress = action.action == "approve" ? 0.72 : 1.0
                }
            } else if action.action == "abort" && snapshots[idx].sessionId == action.targetId {
                snapshots[idx].status = .cancelled
                snapshots[idx].currentStep = "Stopped remotely"
                snapshots[idx].progress = 1.0
            }
        }
        saveSnapshots(snapshots, hostName: hostName(), isOnline: isHostOnline())
    }

    public static func sampleSnapshots() -> [LiveActivitySnapshot] {
        let now = ISO8601DateFormatter().string(from: Date())
        return [
            LiveActivitySnapshot(
                taskId: "demo-task-1",
                sessionId: "demo-session-1",
                workspaceName: "cursor-remote-ios",
                modelName: "Gemini 4 Neon",
                status: .awaitingApproval,
                currentStep: "Approve shell: npm run test",
                progress: 0.62,
                activeTasksCount: 2,
                pendingApprovalsCount: 1,
                pendingApproval: PendingApprovalSummary(
                    requestId: "demo-perm-1",
                    title: "Run Workspace Test Suite",
                    toolName: "Shell",
                    riskLevel: .fileEdit
                ),
                startedAt: now,
                updatedAt: now
            ),
            LiveActivitySnapshot(
                taskId: "demo-task-2",
                sessionId: "demo-session-2",
                workspaceName: "payments-api",
                modelName: "Claude 4 Sonnet",
                status: .streaming,
                currentStep: "Refactoring Stripe webhook handler",
                progress: 0.84,
                activeTasksCount: 2,
                pendingApprovalsCount: 1,
                pendingApproval: nil,
                startedAt: now,
                updatedAt: now
            )
        ]
    }
}
