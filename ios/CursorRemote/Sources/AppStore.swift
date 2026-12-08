import Foundation
import SwiftUI
import LocalAuthentication
import UIKit

enum MainTab: String, CaseIterable, Identifiable {
    case chat, workspace, activity, settings
    var id: String { rawValue }
}

struct ChatHistorySection: Identifiable {
    let id: String
    let title: String
    let sessions: [ChatSession]
}

@MainActor
final class CursorRemoteStore: ObservableObject {
    @Published var selectedTab: MainTab = .chat
    @Published var isSidebarOpen: Bool = false
    @Published var sidebarSearchText: String = ""
    @Published var sidebarWorkspaceFilterId: String? = nil

    @Published var accentPreset: AccentPreset = .bioMint {
        didSet { UserDefaults.standard.set(accentPreset.rawValue, forKey: "cursor_remote_accent") }
    }
    @Published var biometricLockEnabled: Bool = false {
        didSet { UserDefaults.standard.set(biometricLockEnabled, forKey: "cursor_remote_bio_lock") }
    }
    @Published var isAppLocked: Bool = false
    @Published var isDemoMode: Bool = true

    @Published var hosts: [HostInfo] = []
    @Published var activeHost: HostInfo
    @Published var models: [ModelDescriptor] = []
    @Published var selectedModelId: String = "Gemini2API/gemini-4-neon"
    @Published var selectedMode: CursorMode = .agent
    @Published var selectedEffort: ReasoningEffort = .high
    @Published var maxMode: Bool = false

    @Published var workspaces: [WorkspaceInfo] = []
    @Published var activeWorkspaceId: String = "ws-demo-1"
    @Published var sessions: [ChatSession] = []
    @Published var activeSessionId: String = "sess-demo-1"

    @Published var pendingPermissions: [PermissionRequest] = []
    @Published var activePermissionSheet: PermissionRequest?
    @Published var activePlanReview: PlanReviewPayload?
    @Published var activeQuestionPrompt: AskQuestionPrompt?

    @Published var fileTree: [FileNode] = []
    @Published var openFilePath: String?
    @Published var openFileContent: String = ""
    @Published var openFileLanguage: String = "typescript"
    @Published var diffBranch: String = "main"
    @Published var diffFiles: [GitDiffFile] = []
    @Published var terminals: [TerminalSessionInfo] = []
    @Published var diagnostics: [DiagnosticItem] = []
    @Published var mcpServers: [McpServerStatus] = []
    @Published var cursorRules: [CursorRuleInfo] = []
    @Published var autoApproveRules: [AutoApproveRule] = []

    @Published var liveSnapshots: [LiveActivitySnapshot] = []
    @Published var tasksCompletedCount: Int = 18
    @Published var avgApprovalSeconds: Double = 1.8
    @Published var composerText: String = ""
    @Published var pendingAttachments: [MessageAttachment] = []
    @Published var mentionedPaths: [String] = []
    @Published var toastMessage: String?

    // Editing an existing user message inline
    @Published var editingMessageId: String? = nil
    @Published var editingMessageDraft: String = ""

    // Sheets & Modals
    @Published var showModelPicker = false
    @Published var showPairingSheet = false
    @Published var showCommandPalette = false
    @Published var showVoiceOverlay = false
    @Published var showPaywall = false
    @Published var showMcpSheet = false
    @Published var showWorkspaceSheet = false
    @Published var showLiveControlSheet = false
    @Published var showSettingsSheet = false
    @Published var showToolsSheet = false

    let connection = RemoteConnectionClient()
    let voice = VoiceTranscriber()
    let liveActivity = LiveActivityManager()
    let storeKit = StoreManager()

    private var demoStreamTask: Task<Void, Never>?
    private var widgetPollTimer: Timer?

    private static var localSessionsFileURL: URL {
        let fm = FileManager.default
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cursor_remote_sessions_v2.json")
    }

    var accentColor: Color { accentPreset.color }

    var selectedModel: ModelDescriptor? {
        models.first(where: { $0.id == selectedModelId }) ?? models.first
    }

    var activeWorkspace: WorkspaceInfo? {
        workspaces.first(where: { $0.id == activeWorkspaceId }) ?? workspaces.first
    }

    var activeSession: ChatSession? {
        sessions.first(where: { $0.id == activeSessionId }) ?? sessions.first
    }

    var activeSessionBinding: Int? {
        sessions.firstIndex(where: { $0.id == activeSessionId })
    }

    var isActiveSessionRunning: Bool {
        guard let status = activeSession?.status else { return false }
        return status == .thinking || status == .streaming || status == .runningTool
    }

    var activeTasksTotal: Int {
        liveSnapshots.filter { $0.status == .thinking || $0.status == .streaming || $0.status == .runningTool || $0.status == .awaitingApproval }.count
    }

    init() {
        let defaultHost = HostInfo(
            hostId: "demo-host-1",
            hostName: "Youssef-Workstation",
            platform: "win32",
            osVersion: "Windows 11 Pro",
            daemonVersion: "2.0.0",
            lanAddresses: ["192.168.1.42"],
            lanPort: 48721,
            relayUrl: "wss://relay.cursorremote.app",
            publicKeyBase64: "DEMO-KEY",
            fingerprint: "A4:9F:2C:7E:11:8B",
            telemetry: HostTelemetry()
        )
        self.activeHost = defaultHost
        self.hosts = [defaultHost]

        if let savedAccent = UserDefaults.standard.string(forKey: "cursor_remote_accent"),
           let preset = AccentPreset(rawValue: savedAccent) {
            self.accentPreset = preset
        }
        let savedBioLock = UserDefaults.standard.bool(forKey: "cursor_remote_bio_lock")
        self.biometricLockEnabled = savedBioLock
        self.isAppLocked = savedBioLock

        seedDemoEnvironment()
        loadLocalSessionsIfAvailable()
        wireConnectionCallbacks()
        connection.startBonjourDiscovery()
        startWidgetActionPolling()
        syncExtensionsOnForeground()
        Task { await storeKit.loadProducts() }
    }

    func modelDisplayName(for modelId: String?) -> String {
        guard let modelId else { return selectedModel?.displayName ?? "Gemini 4 Neon" }
        if let found = models.first(where: { $0.id == modelId }) {
            return found.displayName
        }
        return modelId.components(separatedBy: "/").last ?? modelId
    }

    func groupedSessions(searchQuery: String, workspaceFilterId: String? = nil) -> [ChatHistorySection] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = sessions.filter { session in
            if let wsFilter = workspaceFilterId, session.workspaceId != wsFilter { return false }
            if query.isEmpty { return true }
            if session.title.lowercased().contains(query) { return true }
            if modelDisplayName(for: session.modelId).lowercased().contains(query) { return true }
            return session.messages.contains { $0.content.lowercased().contains(query) }
        }

        let iso = ISO8601DateFormatter()
        let cal = Calendar.current
        let now = Date()

        var pinned: [ChatSession] = []
        var today: [ChatSession] = []
        var yesterday: [ChatSession] = []
        var week: [ChatSession] = []
        var older: [ChatSession] = []

        let sorted = filtered.sorted { a, b in
            let aDate = iso.date(from: a.updatedAt) ?? .distantPast
            let bDate = iso.date(from: b.updatedAt) ?? .distantPast
            return aDate > bDate
        }

        for session in sorted {
            if session.isPinned == true {
                pinned.append(session)
                continue
            }
            let date = iso.date(from: session.updatedAt) ?? now
            if cal.isDateInToday(date) {
                today.append(session)
            } else if cal.isDateInYesterday(date) {
                yesterday.append(session)
            } else if let diff = cal.dateComponents([.day], from: date, to: now).day, diff <= 7 {
                week.append(session)
            } else {
                older.append(session)
            }
        }

        var sections: [ChatHistorySection] = []
        if !pinned.isEmpty { sections.append(ChatHistorySection(id: "pinned", title: "Pinned", sessions: pinned)) }
        if !today.isEmpty { sections.append(ChatHistorySection(id: "today", title: "Today", sessions: today)) }
        if !yesterday.isEmpty { sections.append(ChatHistorySection(id: "yesterday", title: "Yesterday", sessions: yesterday)) }
        if !week.isEmpty { sections.append(ChatHistorySection(id: "week", title: "Previous 7 Days", sessions: week)) }
        if !older.isEmpty { sections.append(ChatHistorySection(id: "older", title: "Older", sessions: older)) }
        return sections
    }

    private func loadLocalSessionsIfAvailable() {
        guard let data = try? Data(contentsOf: Self.localSessionsFileURL),
              let decoded = try? JSONDecoder().decode([ChatSession].self, from: data),
              !decoded.isEmpty else {
            saveLocalSessions()
            return
        }
        sessions = decoded
        if !sessions.contains(where: { $0.id == activeSessionId }), let first = sessions.first {
            selectSession(first, closeSidebar: false)
        }
    }

    func saveLocalSessions() {
        if let data = try? JSONEncoder().encode(sessions) {
            try? data.write(to: Self.localSessionsFileURL, options: .atomic)
        }
    }

    private func seedDemoEnvironment() {
        let iso = ISO8601DateFormatter()
        let now = Date()
        let tNow = iso.string(from: now)
        let t20m = iso.string(from: now.addingTimeInterval(-1200))
        let t2h = iso.string(from: now.addingTimeInterval(-7200))
        let tYesterday = iso.string(from: now.addingTimeInterval(-86_400 - 3600))
        let t3Days = iso.string(from: now.addingTimeInterval(-86_400 * 3))

        models = [
            ModelDescriptor(id: "Gemini2API/gemini-4-neon", displayName: "Gemini 4 Neon", provider: "local-proxy", providerLabel: "Gemini2API · Custom Proxy", endpoint: "http://127.0.0.1:8080/v1", contextWindow: 1_000_000, supportsReasoningEffort: true, supportedEfforts: [.low, .medium, .high, .max], supportsVision: true, supportsAudio: true, isCustom: true, isEnabled: true, isPinned: true, source: "local-proxy"),
            ModelDescriptor(id: "claude-4-sonnet", displayName: "Claude 4 Sonnet", provider: "cursor-builtin", providerLabel: "Cursor Built-In", contextWindow: 200_000, supportsReasoningEffort: true, supportedEfforts: [.low, .medium, .high, .max], supportsVision: true, isCustom: false, isEnabled: true, isPinned: true, source: "builtin"),
            ModelDescriptor(id: "OpenCodex/gpt-5.4", displayName: "GPT-5.4 (OpenCodex)", provider: "openai-compatible", providerLabel: "OpenCodex Custom", endpoint: "http://127.0.0.1:4141/v1", contextWindow: 256_000, supportsReasoningEffort: true, supportedEfforts: [.low, .medium, .high, .max], supportsVision: true, isCustom: true, isEnabled: true, isPinned: true, source: "cursor-settings"),
            ModelDescriptor(id: "gpt-5", displayName: "GPT-5", provider: "cursor-builtin", providerLabel: "Cursor Built-In", contextWindow: 256_000, supportsReasoningEffort: true, supportedEfforts: [.minimal, .low, .medium, .high], supportsVision: true, isCustom: false, isEnabled: true, isPinned: false, source: "builtin"),
            ModelDescriptor(id: "gemini-2.5-pro", displayName: "Gemini 2.5 Pro", provider: "cursor-builtin", providerLabel: "Cursor Built-In", contextWindow: 1_000_000, supportsReasoningEffort: true, supportedEfforts: [.low, .medium, .high], supportsVision: true, isCustom: false, isEnabled: true, isPinned: false, source: "builtin"),
            ModelDescriptor(id: "ollama/qwen3-coder:32b", displayName: "Qwen3 Coder 32B", provider: "ollama", providerLabel: "Local Ollama", endpoint: "http://127.0.0.1:11434/v1", contextWindow: 65_536, supportsReasoningEffort: false, supportedEfforts: nil, supportsVision: false, isCustom: true, isEnabled: true, isPinned: false, source: "ollama")
        ]

        workspaces = [
            WorkspaceInfo(id: "ws-demo-1", name: "Cursor Remote App", path: "C:/Users/youss/OneDrive/Documents/Cursor Remote App", gitBranch: "main", gitDirtyCount: 3, isActive: true, openTabs: ["ChatView.swift", "SidebarDrawerView.swift", "server.ts"], runningTerminals: 2, activeTasksCount: 1),
            WorkspaceInfo(id: "ws-demo-2", name: "payments-api", path: "C:/Users/youss/dev/payments-api", gitBranch: "feat/stripe-v4", gitDirtyCount: 1, isActive: false, openTabs: ["webhooks.ts", "ledger.test.ts"], runningTerminals: 1, activeTasksCount: 0)
        ]

        sessions = [
            ChatSession(
                id: "sess-demo-1",
                workspaceId: "ws-demo-1",
                title: "OLED ChatGPT × Gemini Redesign",
                modelId: "Gemini2API/gemini-4-neon",
                mode: .agent,
                reasoningEffort: .high,
                maxMode: false,
                status: .completed,
                contextTokensUsed: 18_420,
                contextTokensLimit: 1_000_000,
                updatedAt: tNow,
                unreadCount: 0,
                isPinned: true,
                messages: [
                    ChatMessage(
                        id: "m-101",
                        sessionId: "sess-demo-1",
                        role: "user",
                        content: "Redesign the iPhone app with a slide-over chat sidebar, pitch-black OLED glass composer, and per-chat custom model switching.",
                        thinkingSummary: nil,
                        modelId: "Gemini2API/gemini-4-neon",
                        mode: .agent,
                        attachments: nil,
                        toolCalls: nil,
                        diffStats: nil,
                        createdAt: t20m,
                        isStreaming: false
                    ),
                    ChatMessage(
                        id: "m-102",
                        sessionId: "sess-demo-1",
                        role: "assistant",
                        content: "Done — I replaced the 4-tab bar with a full-screen OLED chat canvas, interactive left slide-over sidebar, and liquid-glass floating pill composer.\n\n### What you can do now\n- **Swipe from the left edge** (or tap the top-left glass button) to browse, search, pin, rename, duplicate, or delete chats.\n- **Tap the model selector** at the top to switch between built-in Cursor models and your host's custom endpoints (`Gemini 4 Neon`, `OpenCodex`, `Ollama`) per chat.\n- **Edit any prompt inline** by tapping the pencil icon on your message bubble to branch and re-run.\n\n```swift\nstruct FloatingComposer: View {\n    var body: some View {\n        HStack(spacing: 10) {\n            PlusToolsButton()\n            PromptField(placeholder: \"Ask Cursor\")\n            VoiceOrSendControl()\n        }\n        .oledGlass(cornerRadius: 28)\n    }\n}\n```\n\nOpen the sidebar anytime to jump into **Workspace Explorer**, **Live Mission Control**, or **QR Host Pairing**.",
                        thinkingSummary: "Mapped ChatGPT's edge-swipe sidebar and Gemini's OLED glass pill onto CursorRemoteStore with full session persistence and E2EE RPC hooks.",
                        modelId: "Gemini2API/gemini-4-neon",
                        mode: .agent,
                        attachments: nil,
                        toolCalls: [
                            ToolCallRecord(id: "tc-1", name: "Write", summary: "SidebarDrawerView.swift", status: "completed", startedAt: t20m, finishedAt: tNow, outputPreview: "Created chronological chat drawer"),
                            ToolCallRecord(id: "tc-2", name: "StrReplace", summary: "ChatView.swift", status: "completed", startedAt: t20m, finishedAt: tNow, outputPreview: "Liquid-glass OLED composer + message actions")
                        ],
                        diffStats: DiffStats(filesChanged: 5, additions: 418, deletions: 162),
                        createdAt: tNow,
                        isStreaming: false
                    )
                ]
            ),
            ChatSession(
                id: "sess-demo-2",
                workspaceId: "ws-demo-1",
                title: "Fix E2EE WebSocket Reconnect & LAN Priority",
                modelId: "claude-4-sonnet",
                mode: .agent,
                reasoningEffort: .high,
                maxMode: false,
                status: .completed,
                contextTokensUsed: 11_240,
                contextTokensLimit: 200_000,
                updatedAt: t20m,
                unreadCount: 0,
                isPinned: false,
                messages: [
                    ChatMessage(id: "m-201", sessionId: "sess-demo-2", role: "user", content: "When pairing on Windows, make sure the daemon picks the Wi-Fi 192.168.x.x IP before WSL or Hyper-V adapters and pushes all chats right after pairing.", thinkingSummary: nil, modelId: "claude-4-sonnet", mode: .agent, attachments: nil, toolCalls: nil, diffStats: nil, createdAt: t2h, isStreaming: false),
                    ChatMessage(id: "m-202", sessionId: "sess-demo-2", role: "assistant", content: "Updated `getLocalIPv4Addresses()` in `desktop-daemon/src/server.ts` to rank physical LAN interfaces (`192.168.x.x`, `10.x.x.x`) ahead of virtual adapters (`vEthernet`, `WSL`, `Hyper-V`, `Docker`).\n\n```ts\nconst isVirtual = /vEthernet|WSL|Hyper-V|Docker/i.test(ifaceName);\nlet priority = isVirtual ? 50 : 10;\nif (!isVirtual && addr.address.startsWith('192.168.')) priority = 1;\n```\n\nRight after `pair.accepted`, the daemon now pushes encrypted `models.snapshot`, `workspaces.snapshot`, and `sessions.snapshot` frames automatically.", thinkingSummary: "Inspected networkInterfaces ranking and pair.accepted lifecycle in server.ts.", modelId: "claude-4-sonnet", mode: .agent, attachments: nil, toolCalls: [ToolCallRecord(id: "tc-201", name: "StrReplace", summary: "desktop-daemon/src/server.ts", status: "completed", startedAt: t2h, finishedAt: t20m, outputPreview: "Ranked LAN interfaces & auto-pushed snapshots")], diffStats: DiffStats(filesChanged: 2, additions: 54, deletions: 11), createdAt: t20m, isStreaming: false)
                ]
            ),
            ChatSession(
                id: "sess-demo-3",
                workspaceId: "ws-demo-1",
                title: "Dynamic Island Approve / Deny Architecture",
                modelId: "gpt-5",
                mode: .plan,
                reasoningEffort: .medium,
                maxMode: false,
                status: .completed,
                contextTokensUsed: 7_890,
                contextTokensLimit: 256_000,
                updatedAt: t2h,
                unreadCount: 0,
                isPinned: false,
                messages: [
                    ChatMessage(id: "m-301", sessionId: "sess-demo-3", role: "user", content: "How do the Dynamic Island Approve and Deny buttons work without opening the app?", thinkingSummary: nil, modelId: "gpt-5", mode: .plan, attachments: nil, toolCalls: nil, diffStats: nil, createdAt: t2h, isStreaming: false),
                    ChatMessage(id: "m-302", sessionId: "sess-demo-3", role: "assistant", content: "Both Live Activity buttons bind to `ApprovePermissionIntent` and `DenyPermissionIntent` (`LiveActivityIntent`) in `ios/Shared/CursorRemoteIntents.swift`.\n\n1. Tapping **Approve** or **Deny** enqueues a `QueuedWidgetAction` in the shared App Group (`group.com.cursorremote.shared`).\n2. `SharedStateBridge` optimistically updates the Live Activity progress bar and reloads WidgetKit timelines immediately.\n3. The main app drains the queue and dispatches the signed `permission.respond` E2EE RPC to your desktop daemon.", thinkingSummary: "Summarized LiveActivityIntent + AppGroup bridge flow.", modelId: "gpt-5", mode: .plan, attachments: nil, toolCalls: nil, diffStats: nil, createdAt: t2h, isStreaming: false)
                ]
            ),
            ChatSession(
                id: "sess-demo-4",
                workspaceId: "ws-demo-2",
                title: "Stripe Webhook Idempotency Guard",
                modelId: "OpenCodex/gpt-5.4",
                mode: .agent,
                reasoningEffort: .high,
                maxMode: false,
                status: .completed,
                contextTokensUsed: 24_110,
                contextTokensLimit: 256_000,
                updatedAt: tYesterday,
                unreadCount: 0,
                isPinned: false,
                messages: [
                    ChatMessage(id: "m-401", sessionId: "sess-demo-4", role: "user", content: "Add an idempotency key check on `invoice.payment_succeeded` so retries never double-credit user balances.", thinkingSummary: nil, modelId: "OpenCodex/gpt-5.4", mode: .agent, attachments: nil, toolCalls: nil, diffStats: nil, createdAt: tYesterday, isStreaming: false),
                    ChatMessage(id: "m-402", sessionId: "sess-demo-4", role: "assistant", content: "Wrapped the ledger insert inside a serializable transaction keyed on `stripe_event_id` with `ON CONFLICT DO NOTHING`.\n\n```sql\nINSERT INTO processed_events (stripe_event_id, processed_at)\nVALUES ($1, NOW())\nON CONFLICT (stripe_event_id) DO NOTHING\nRETURNING stripe_event_id;\n```\n\nIf zero rows return, the handler immediately replies `200 OK` without touching the balance ledger.", thinkingSummary: "Checked PostgreSQL unique constraints and Stripe retry semantics.", modelId: "OpenCodex/gpt-5.4", mode: .agent, attachments: nil, toolCalls: [ToolCallRecord(id: "tc-401", name: "Edit", summary: "webhooks.ts", status: "completed", startedAt: tYesterday, finishedAt: tYesterday, outputPreview: "Added transactional idempotency guard")], diffStats: DiffStats(filesChanged: 2, additions: 42, deletions: 8), createdAt: tYesterday, isStreaming: false)
                ]
            ),
            ChatSession(
                id: "sess-demo-5",
                workspaceId: "ws-demo-1",
                title: "Local Ollama Qwen3 Coder Tuning",
                modelId: "ollama/qwen3-coder:32b",
                mode: .ask,
                reasoningEffort: .medium,
                maxMode: false,
                status: .completed,
                contextTokensUsed: 5_320,
                contextTokensLimit: 65_536,
                updatedAt: t3Days,
                unreadCount: 0,
                isPinned: false,
                messages: [
                    ChatMessage(id: "m-501", sessionId: "sess-demo-5", role: "user", content: "What context length should I set for Qwen3 Coder 32B on 24GB VRAM?", thinkingSummary: nil, modelId: "ollama/qwen3-coder:32b", mode: .ask, attachments: nil, toolCalls: nil, diffStats: nil, createdAt: t3Days, isStreaming: false),
                    ChatMessage(id: "m-502", sessionId: "sess-demo-5", role: "assistant", content: "For Q4_K_M on a 24GB GPU, set `num_ctx: 32768` with KV cache quantization (`OLLAMA_KV_CACHE_TYPE=q8_0`) to keep ~100% GPU offload and maintain 45+ tok/s.", thinkingSummary: nil, modelId: "ollama/qwen3-coder:32b", mode: .ask, attachments: nil, toolCalls: nil, diffStats: nil, createdAt: t3Days, isStreaming: false)
                ]
            )
        ]

        activeSessionId = "sess-demo-1"

        fileTree = [
            FileNode(name: "ios", path: "ios", isDirectory: true, sizeBytes: nil, gitStatus: nil, children: [
                FileNode(name: "CursorRemoteApp.swift", path: "ios/CursorRemote/Sources/CursorRemoteApp.swift", isDirectory: false, sizeBytes: 4200, gitStatus: "modified", children: nil),
                FileNode(name: "SidebarDrawerView.swift", path: "ios/CursorRemote/Sources/SidebarDrawerView.swift", isDirectory: false, sizeBytes: 9600, gitStatus: "added", children: nil),
                FileNode(name: "ChatView.swift", path: "ios/CursorRemote/Sources/ChatView.swift", isDirectory: false, sizeBytes: 18400, gitStatus: "modified", children: nil),
                FileNode(name: "AppStore.swift", path: "ios/CursorRemote/Sources/AppStore.swift", isDirectory: false, sizeBytes: 22100, gitStatus: "modified", children: nil)
            ]),
            FileNode(name: "desktop-daemon", path: "desktop-daemon", isDirectory: true, sizeBytes: nil, gitStatus: nil, children: [
                FileNode(name: "server.ts", path: "desktop-daemon/src/server.ts", isDirectory: false, sizeBytes: 14200, gitStatus: "modified", children: nil),
                FileNode(name: "agentBridge.ts", path: "desktop-daemon/src/agentBridge.ts", isDirectory: false, sizeBytes: 15800, gitStatus: "modified", children: nil),
                FileNode(name: "modelDiscovery.ts", path: "desktop-daemon/src/modelDiscovery.ts", isDirectory: false, sizeBytes: 9120, gitStatus: nil, children: nil)
            ]),
            FileNode(name: "shared", path: "shared", isDirectory: true, sizeBytes: nil, gitStatus: nil, children: [
                FileNode(name: "schema.ts", path: "shared/protocol/src/schema.ts", isDirectory: false, sizeBytes: 8420, gitStatus: "modified", children: nil),
                FileNode(name: "crypto.ts", path: "shared/protocol/src/crypto.ts", isDirectory: false, sizeBytes: 3420, gitStatus: nil, children: nil)
            ])
        ]

        diffFiles = [
            GitDiffFile(path: "ios/CursorRemote/Sources/ChatView.swift", status: "modified", additions: 248, deletions: 112, hunks: [
                GitDiffHunk(id: "h-1", header: "@@ -14,9 +14,18 @@", oldStart: 14, newStart: 14, lines: [
                    GitDiffLine(type: "context", content: "struct ChatView: View {", oldLine: 14, newLine: 14),
                    GitDiffLine(type: "delete", content: "    // Legacy 4-tab layout", oldLine: 15, newLine: nil),
                    GitDiffLine(type: "add", content: "    // Full-screen OLED ChatGPT x Gemini canvas", oldLine: nil, newLine: 15),
                    GitDiffLine(type: "add", content: "    @EnvironmentObject var store: CursorRemoteStore", oldLine: nil, newLine: 16)
                ])
            ]),
            GitDiffFile(path: "desktop-daemon/src/agentBridge.ts", status: "modified", additions: 118, deletions: 14, hunks: [
                GitDiffHunk(id: "h-2", header: "@@ -32,6 +32,14 @@", oldStart: 32, newStart: 32, lines: [
                    GitDiffLine(type: "context", content: "export class AgentBridge {", oldLine: 32, newLine: 32),
                    GitDiffLine(type: "add", content: "  public async initializeSessions(...) {", oldLine: nil, newLine: 33),
                    GitDiffLine(type: "add", content: "    await this.importCursorAgentTranscripts(...);", oldLine: nil, newLine: 34)
                ])
            ])
        ]

        terminals = [
            TerminalSessionInfo(id: "term-1", name: "Cursor Companion", cwd: "Cursor Remote App", isRunning: true, lastExitCode: nil, recentOutput: "$ npm run dev:daemon\nCursor Remote Companion listening on ws://192.168.1.42:48721/ws\nLoaded 5 synced chats + 6 host models.\nBonjour mDNS published: _cursorremote._tcp"),
            TerminalSessionInfo(id: "term-2", name: "Test Suite", cwd: "Cursor Remote App", isRunning: false, lastExitCode: 0, recentOutput: "$ npm test\nPASS 9/9 protocol, session persistence & E2EE tests")
        ]

        diagnostics = [
            DiagnosticItem(id: "d-1", filePath: "ios/CursorRemote/Sources/ChatView.swift", line: 42, column: 12, severity: "info", source: "SwiftLint", message: "OLED pitch-black canvas verified (zero alpha leakage)")
        ]

        mcpServers = [
            McpServerStatus(id: "mcp-gh", name: "GitHub MCP", status: "connected", tools: [McpToolEntry(name: "create_pull_request", enabled: true), McpToolEntry(name: "list_workflow_runs", enabled: true)]),
            McpServerStatus(id: "mcp-pg", name: "Postgres Local", status: "connected", tools: [McpToolEntry(name: "query_readonly", enabled: true), McpToolEntry(name: "describe_schema", enabled: true)]),
            McpServerStatus(id: "mcp-figma", name: "Figma Design", status: "needsAuth", tools: [McpToolEntry(name: "fetch_frame", enabled: false)])
        ]

        cursorRules = [
            CursorRuleInfo(id: "r-1", name: "oled-design-system.mdc", path: ".cursor/rules/oled-design-system.mdc", scope: "workspace", enabled: true),
            CursorRuleInfo(id: "r-2", name: "strict-typescript.mdc", path: ".cursor/rules/strict-typescript.mdc", scope: "workspace", enabled: true),
            CursorRuleInfo(id: "r-3", name: "global-security.mdc", path: "~/.cursor/rules/global-security.mdc", scope: "global", enabled: true)
        ]

        autoApproveRules = [
            AutoApproveRule(id: "aa-1", name: "Read-Only Searches & File Reads", toolPattern: "Read|Grep|Glob", commandPattern: nil, riskLevels: [.readOnly], enabled: true),
            AutoApproveRule(id: "aa-2", name: "Safe Unit Tests", toolPattern: "Shell", commandPattern: "npm test|vitest|pytest", riskLevels: [.fileEdit], enabled: false),
            AutoApproveRule(id: "aa-3", name: "Destructive Shell (Never Auto)", toolPattern: "Shell", commandPattern: "rm -rf|git push --force", riskLevels: [.destructiveShell], enabled: false)
        ]

        liveSnapshots = SharedStateBridge.sampleSnapshots()
        SharedStateBridge.saveSnapshots(liveSnapshots, hostName: activeHost.hostName, isOnline: true)
    }

    private func wireConnectionCallbacks() {
        connection.onPairAccepted = { [weak self] host, _ in
            guard let self else { return }
            self.isDemoMode = false
            self.activeHost = host
            if !self.hosts.contains(where: { $0.hostId == host.hostId }) {
                self.hosts.insert(host, at: 0)
            }
            self.showPairingSheet = false
            self.showToast("Paired with \(host.hostName) · E2EE Verified")
            self.hapticNotification(.success)
            self.syncAllFromHost()
        }

        connection.onPairRejected = { [weak self] reason in
            self?.showToast("Pairing rejected: \(reason)")
            self?.hapticNotification(.error)
        }

        connection.onHostPayload = { [weak self] data in
            self?.handleHostMessage(data)
        }
    }

    func syncAllFromHost() {
        guard !isDemoMode else { return }
        connection.sendEncryptedRpc(["type": "models.list"])
        connection.sendEncryptedRpc(["type": "workspaces.list"])
        connection.sendEncryptedRpc(["type": "sessions.list"])
        if let wsId = activeWorkspace?.id {
            connection.sendEncryptedRpc(["type": "files.tree", "workspaceId": wsId])
            connection.sendEncryptedRpc(["type": "git.diff", "workspaceId": wsId])
            connection.sendEncryptedRpc(["type": "terminal.list", "workspaceId": wsId])
            connection.sendEncryptedRpc(["type": "diagnostics.list", "workspaceId": wsId])
        }
    }

    private func handleHostMessage(_ data: Data) {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = raw["type"] as? String else { return }
        let decoder = JSONDecoder()

        switch type {
        case "host.pong":
            struct PongMsg: Decodable { let telemetry: HostTelemetry }
            if let pong = try? decoder.decode(PongMsg.self, from: data) {
                activeHost.telemetry = pong.telemetry
            }
        case "models.snapshot":
            struct ModelsMsg: Decodable { let models: [ModelDescriptor] }
            if let msg = try? decoder.decode(ModelsMsg.self, from: data), !msg.models.isEmpty {
                models = msg.models
                if !models.contains(where: { $0.id == selectedModelId }) {
                    selectedModelId = models[0].id
                }
            }
        case "workspaces.snapshot":
            struct WsMsg: Decodable { let workspaces: [WorkspaceInfo] }
            if let msg = try? decoder.decode(WsMsg.self, from: data), !msg.workspaces.isEmpty {
                workspaces = msg.workspaces
                if !workspaces.contains(where: { $0.id == activeWorkspaceId }) {
                    activeWorkspaceId = workspaces[0].id
                }
            }
        case "sessions.snapshot":
            struct SessMsg: Decodable { let sessions: [ChatSession] }
            if let msg = try? decoder.decode(SessMsg.self, from: data), !msg.sessions.isEmpty {
                sessions = msg.sessions
                if !sessions.contains(where: { $0.id == activeSessionId }), let first = sessions.first {
                    activeSessionId = first.id
                    selectedModelId = first.modelId
                    selectedMode = first.mode
                    selectedEffort = first.reasoningEffort
                }
                saveLocalSessions()
            }
        case "chat.delta":
            struct DeltaMsg: Decodable {
                let sessionId: String
                let messageId: String
                let contentDelta: String?
                let thinkingDelta: String?
                let status: AgentTaskStatus
            }
            if let msg = try? decoder.decode(DeltaMsg.self, from: data),
               let sIdx = sessions.firstIndex(where: { $0.id == msg.sessionId }) {
                sessions[sIdx].status = msg.status
                if let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == msg.messageId }) {
                    if let c = msg.contentDelta { sessions[sIdx].messages[mIdx].content += c }
                    if let t = msg.thinkingDelta { sessions[sIdx].messages[mIdx].thinkingSummary = (sessions[sIdx].messages[mIdx].thinkingSummary ?? "") + t }
                } else {
                    let streamed = ChatMessage(id: msg.messageId, sessionId: msg.sessionId, role: "assistant", content: msg.contentDelta ?? "", thinkingSummary: msg.thinkingDelta, modelId: selectedModelId, mode: selectedMode, attachments: nil, toolCalls: nil, diffStats: nil, createdAt: ISO8601DateFormatter().string(from: Date()), isStreaming: true)
                    sessions[sIdx].messages.append(streamed)
                }
            }
        case "chat.completed":
            struct DoneMsg: Decodable { let sessionId: String; let message: ChatMessage }
            if let msg = try? decoder.decode(DoneMsg.self, from: data),
               let sIdx = sessions.firstIndex(where: { $0.id == msg.sessionId }) {
                sessions[sIdx].status = .completed
                sessions[sIdx].updatedAt = msg.message.createdAt
                if let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == msg.message.id }) {
                    sessions[sIdx].messages[mIdx] = msg.message
                } else {
                    sessions[sIdx].messages.append(msg.message)
                }
                tasksCompletedCount += 1
                saveLocalSessions()
                hapticNotification(.success)
                voice.speakSummary(msg.message.content)
            }
        case "chat.error":
            let err = (raw["error"] as? String) ?? "Agent error"
            showToast(err)
            hapticNotification(.error)
        case "permission.requested":
            struct PermMsg: Decodable { let request: PermissionRequest }
            if let msg = try? decoder.decode(PermMsg.self, from: data) {
                pendingPermissions.insert(msg.request, at: 0)
                activePermissionSheet = msg.request
                hapticNotification(.warning)
            }
        case "permission.resolved":
            if let reqId = raw["requestId"] as? String {
                pendingPermissions.removeAll { $0.id == reqId }
                if activePermissionSheet?.id == reqId { activePermissionSheet = nil }
            }
        case "liveActivity.update":
            struct LiveMsg: Decodable { let snapshot: LiveActivitySnapshot }
            if let msg = try? decoder.decode(LiveMsg.self, from: data) {
                upsertLiveSnapshot(msg.snapshot)
            }
        case "files.tree.result":
            struct FilesMsg: Decodable { let nodes: [FileNode] }
            if let msg = try? decoder.decode(FilesMsg.self, from: data) { fileTree = msg.nodes }
        case "files.read.result":
            struct ReadMsg: Decodable { let relativePath: String; let content: String; let language: String }
            if let msg = try? decoder.decode(ReadMsg.self, from: data) {
                openFilePath = msg.relativePath
                openFileContent = msg.content
                openFileLanguage = msg.language
            }
        case "git.diff.result":
            struct DiffMsg: Decodable { let branch: String; let files: [GitDiffFile] }
            if let msg = try? decoder.decode(DiffMsg.self, from: data) {
                diffBranch = msg.branch
                diffFiles = msg.files
            }
        case "terminal.list.result":
            struct TermMsg: Decodable { let terminals: [TerminalSessionInfo] }
            if let msg = try? decoder.decode(TermMsg.self, from: data) { terminals = msg.terminals }
        case "terminal.output":
            if let tid = raw["terminalId"] as? String, let chunk = raw["chunk"] as? String,
               let idx = terminals.firstIndex(where: { $0.id == tid }) {
                terminals[idx].recentOutput += chunk
            }
        case "diagnostics.result":
            struct DiagMsg: Decodable { let items: [DiagnosticItem] }
            if let msg = try? decoder.decode(DiagMsg.self, from: data) { diagnostics = msg.items }
        default:
            break
        }
    }

    // MARK: - Chat & Session Management

    func selectSession(_ session: ChatSession, closeSidebar: Bool = true) {
        cancelEditingMessage()
        activeSessionId = session.id
        selectedModelId = session.modelId
        selectedMode = session.mode
        selectedEffort = session.reasoningEffort
        maxMode = session.maxMode
        if workspaces.contains(where: { $0.id == session.workspaceId }) {
            activeWorkspaceId = session.workspaceId
        }
        if closeSidebar {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                isSidebarOpen = false
            }
        }
        haptic(.light)
    }

    func updateActiveSessionModel(_ modelId: String) {
        selectedModelId = modelId
        if let idx = activeSessionBinding {
            sessions[idx].modelId = modelId
            if let m = models.first(where: { $0.id == modelId }) {
                sessions[idx].contextTokensLimit = m.contextWindow
            }
            saveLocalSessions()
        }
    }

    func updateActiveSessionMode(_ mode: CursorMode) {
        selectedMode = mode
        if let idx = activeSessionBinding {
            sessions[idx].mode = mode
            saveLocalSessions()
        }
    }

    func updateActiveSessionEffort(_ effort: ReasoningEffort) {
        selectedEffort = effort
        if let idx = activeSessionBinding {
            sessions[idx].reasoningEffort = effort
            saveLocalSessions()
        }
    }

    func createNewSession(closeSidebar: Bool = true) {
        cancelEditingMessage()
        let now = ISO8601DateFormatter().string(from: Date())
        let created = ChatSession(
            id: UUID().uuidString,
            workspaceId: activeWorkspaceId,
            title: "New Chat",
            modelId: selectedModelId,
            mode: selectedMode,
            reasoningEffort: selectedEffort,
            maxMode: maxMode,
            status: .idle,
            contextTokensUsed: 0,
            contextTokensLimit: selectedModel?.contextWindow ?? 200_000,
            updatedAt: now,
            unreadCount: 0,
            isPinned: false,
            messages: []
        )
        sessions.insert(created, at: 0)
        activeSessionId = created.id
        saveLocalSessions()
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc([
                "type": "sessions.create",
                "sessionId": created.id,
                "workspaceId": created.workspaceId,
                "title": created.title,
                "modelId": created.modelId,
                "mode": created.mode.rawValue,
                "reasoningEffort": created.reasoningEffort.rawValue,
                "maxMode": created.maxMode
            ])
        }
        if closeSidebar {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                isSidebarOpen = false
            }
        }
        haptic(.light)
    }

    func renameSession(_ sessionId: String, to newTitle: String) {
        let cleaned = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let idx = sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        sessions[idx].title = String(cleaned.prefix(80))
        saveLocalSessions()
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "sessions.rename", "sessionId": sessionId, "title": sessions[idx].title])
        }
        haptic(.light)
    }

    func togglePinSession(_ sessionId: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionId }) else { return }
        let next = !(sessions[idx].isPinned ?? false)
        sessions[idx].isPinned = next
        saveLocalSessions()
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "sessions.pin", "sessionId": sessionId, "pinned": next])
        }
        haptic(.light)
    }

    func duplicateSession(_ sessionId: String) {
        guard let original = sessions.first(where: { $0.id == sessionId }) else { return }
        let now = ISO8601DateFormatter().string(from: Date())
        let newId = UUID().uuidString
        let clonedMessages = original.messages.map { msg in
            ChatMessage(id: UUID().uuidString, sessionId: newId, role: msg.role, content: msg.content, thinkingSummary: msg.thinkingSummary, modelId: msg.modelId, mode: msg.mode, attachments: msg.attachments, toolCalls: msg.toolCalls, diffStats: msg.diffStats, createdAt: msg.createdAt, isStreaming: false)
        }
        let copy = ChatSession(
            id: newId,
            workspaceId: original.workspaceId,
            title: "\(original.title) (Branch)",
            modelId: original.modelId,
            mode: original.mode,
            reasoningEffort: original.reasoningEffort,
            maxMode: original.maxMode,
            status: .idle,
            contextTokensUsed: original.contextTokensUsed,
            contextTokensLimit: original.contextTokensLimit,
            updatedAt: now,
            unreadCount: 0,
            isPinned: false,
            messages: clonedMessages
        )
        sessions.insert(copy, at: 0)
        selectSession(copy)
        saveLocalSessions()
        showToast("Branched chat into new thread")
    }

    func deleteSession(_ sessionId: String) {
        sessions.removeAll { $0.id == sessionId }
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "sessions.delete", "sessionId": sessionId])
        }
        if activeSessionId == sessionId {
            if let next = sessions.first {
                selectSession(next, closeSidebar: false)
            } else {
                createNewSession(closeSidebar: false)
            }
        }
        saveLocalSessions()
        hapticNotification(.warning)
    }

    func beginEditingMessage(_ message: ChatMessage) {
        editingMessageId = message.id
        editingMessageDraft = message.content
        haptic(.light)
    }

    func cancelEditingMessage() {
        editingMessageId = nil
        editingMessageDraft = ""
    }

    func commitEditedMessage() {
        guard let msgId = editingMessageId,
              let sIdx = activeSessionBinding,
              let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == msgId }) else {
            cancelEditingMessage()
            return
        }
        let cleaned = editingMessageDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        let existingAttachments = sessions[sIdx].messages[mIdx].attachments ?? []
        let sessionId = sessions[sIdx].id
        sessions[sIdx].messages = Array(sessions[sIdx].messages.prefix(mIdx))
        let now = ISO8601DateFormatter().string(from: Date())
        let updatedUserMsg = ChatMessage(
            id: msgId,
            sessionId: sessionId,
            role: "user",
            content: cleaned,
            thinkingSummary: nil,
            modelId: selectedModelId,
            mode: selectedMode,
            attachments: existingAttachments.isEmpty ? nil : existingAttachments,
            toolCalls: nil,
            diffStats: nil,
            createdAt: now,
            isStreaming: false
        )
        sessions[sIdx].messages.append(updatedUserMsg)
        sessions[sIdx].status = .thinking
        sessions[sIdx].updatedAt = now
        cancelEditingMessage()
        saveLocalSessions()
        haptic(.medium)

        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc([
                "type": "chat.editMessage",
                "sessionId": sessionId,
                "workspaceId": activeWorkspaceId,
                "messageId": msgId,
                "newContent": cleaned,
                "modelId": selectedModelId,
                "mode": selectedMode.rawValue,
                "reasoningEffort": selectedEffort.rawValue,
                "maxMode": maxMode
            ])
            return
        }
        runDemoAgentTurn(sessionIndex: sIdx, prompt: cleaned, attachments: existingAttachments)
    }

    func regenerateAssistantMessage(_ message: ChatMessage, withModelId: String? = nil) {
        guard let sIdx = activeSessionBinding,
              let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == message.id }) else { return }
        if let overrideModel = withModelId {
            updateActiveSessionModel(overrideModel)
        }
        let precedingUser = sessions[sIdx].messages.prefix(mIdx).last(where: { $0.role == "user" })
        let prompt = precedingUser?.content ?? "Regenerate previous response with more detail."
        let attachments = precedingUser?.attachments ?? []
        sessions[sIdx].messages = Array(sessions[sIdx].messages.prefix(mIdx))
        sessions[sIdx].status = .thinking
        sessions[sIdx].updatedAt = ISO8601DateFormatter().string(from: Date())
        saveLocalSessions()
        haptic(.medium)

        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc([
                "type": "chat.send",
                "sessionId": sessions[sIdx].id,
                "workspaceId": activeWorkspaceId,
                "prompt": prompt,
                "modelId": selectedModelId,
                "mode": selectedMode.rawValue,
                "reasoningEffort": selectedEffort.rawValue,
                "maxMode": maxMode
            ])
            return
        }
        runDemoAgentTurn(sessionIndex: sIdx, prompt: prompt, attachments: attachments)
    }

    func sendPrompt() {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !pendingAttachments.isEmpty else { return }

        haptic(.medium)
        let attachmentsToSend = pendingAttachments
        let mentionsToSend = mentionedPaths
        composerText = ""
        pendingAttachments = []
        mentionedPaths = []

        let now = ISO8601DateFormatter().string(from: Date())
        let promptText = trimmed.isEmpty ? "Analyze attached media and documents." : trimmed

        if activeSessionBinding == nil {
            let newSess = ChatSession(id: UUID().uuidString, workspaceId: activeWorkspaceId, title: String(promptText.prefix(44)), modelId: selectedModelId, mode: selectedMode, reasoningEffort: selectedEffort, maxMode: maxMode, status: .thinking, contextTokensUsed: 2048, contextTokensLimit: selectedModel?.contextWindow ?? 200_000, updatedAt: now, unreadCount: 0, isPinned: false, messages: [])
            sessions.insert(newSess, at: 0)
            activeSessionId = newSess.id
        }

        guard let sIdx = activeSessionBinding else { return }
        if sessions[sIdx].messages.isEmpty && (sessions[sIdx].title == "New Chat" || sessions[sIdx].title == "New Session") {
            sessions[sIdx].title = String(promptText.prefix(46))
        }
        let userMessage = ChatMessage(id: UUID().uuidString, sessionId: sessions[sIdx].id, role: "user", content: promptText, thinkingSummary: nil, modelId: selectedModelId, mode: selectedMode, attachments: attachmentsToSend.isEmpty ? nil : attachmentsToSend, toolCalls: nil, diffStats: nil, createdAt: now, isStreaming: false)
        sessions[sIdx].messages.append(userMessage)
        sessions[sIdx].modelId = selectedModelId
        sessions[sIdx].mode = selectedMode
        sessions[sIdx].reasoningEffort = selectedEffort
        sessions[sIdx].status = .thinking
        sessions[sIdx].updatedAt = now
        saveLocalSessions()

        if !isDemoMode && connection.isConnected {
            let encodedAttachments: [[String: Any]] = attachmentsToSend.compactMap { att in
                guard let data = try? JSONEncoder().encode(att),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
                return obj
            }
            connection.sendEncryptedRpc([
                "type": "chat.send",
                "sessionId": sessions[sIdx].id,
                "workspaceId": activeWorkspaceId,
                "prompt": promptText,
                "modelId": selectedModelId,
                "mode": selectedMode.rawValue,
                "reasoningEffort": selectedEffort.rawValue,
                "maxMode": maxMode,
                "attachments": encodedAttachments,
                "mentionedPaths": mentionsToSend
            ])
            return
        }

        runDemoAgentTurn(sessionIndex: sIdx, prompt: promptText, attachments: attachmentsToSend)
    }

    private func runDemoAgentTurn(sessionIndex sIdx: Int, prompt: String, attachments: [MessageAttachment]) {
        demoStreamTask?.cancel()
        let sessionId = sessions[sIdx].id
        let wsName = activeWorkspace?.name ?? "Cursor Remote App"
        let modelName = selectedModel?.displayName ?? selectedModelId
        let assistantId = UUID().uuidString
        let startedAt = ISO8601DateFormatter().string(from: Date())

        let initialSnap = LiveActivitySnapshot(
            taskId: assistantId,
            sessionId: sessionId,
            workspaceName: wsName,
            modelName: modelName,
            status: .thinking,
            currentStep: "Analyzing workspace context",
            progress: 0.22,
            activeTasksCount: 1,
            pendingApprovalsCount: pendingPermissions.count,
            pendingApproval: nil,
            startedAt: startedAt,
            updatedAt: startedAt
        )
        upsertLiveSnapshot(initialSnap)

        demoStreamTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }

            let lower = prompt.lowercased()
            let wantsPermission = lower.hasPrefix("/run") || lower.contains("deploy") || lower.contains("delete") || lower.contains("run test") || lower.contains("npm test")
            if wantsPermission {
                let isDestructive = lower.contains("delete") || lower.contains("force") || lower.contains("deploy")
                let req = PermissionRequest(
                    id: UUID().uuidString,
                    sessionId: sessionId,
                    workspaceId: self.activeWorkspaceId,
                    workspaceName: wsName,
                    toolName: "Shell",
                    title: isDestructive ? "Destructive Shell Command" : "Run Workspace Command",
                    summary: "Cursor agent wants to execute a command in \(wsName)",
                    commandOrDiff: prompt.hasPrefix("/run ") ? String(prompt.dropFirst(5)) : "npm run build && npm test",
                    filePaths: nil,
                    riskLevel: isDestructive ? .destructiveShell : .fileEdit,
                    requiresBiometric: isDestructive,
                    createdAt: ISO8601DateFormatter().string(from: Date())
                )
                self.pendingPermissions.insert(req, at: 0)
                self.activePermissionSheet = req
                if let idx = self.sessions.firstIndex(where: { $0.id == sessionId }) {
                    self.sessions[idx].status = .awaitingApproval
                }
                self.hapticNotification(.warning)

                var waitingSnap = initialSnap
                waitingSnap.status = .awaitingApproval
                waitingSnap.currentStep = "Permission needed: \(req.title)"
                waitingSnap.progress = 0.45
                waitingSnap.pendingApprovalsCount = self.pendingPermissions.count
                waitingSnap.pendingApproval = PendingApprovalSummary(requestId: req.id, title: req.title, toolName: req.toolName, riskLevel: req.riskLevel)
                self.upsertLiveSnapshot(waitingSnap)
                return
            }

            let attachNote = attachments.isEmpty ? "" : "\n\nAnalyzed **\(attachments.count) attachment(s)**: " + attachments.map { "`\($0.fileName)`" }.joined(separator: ", ")
            let responseText: String
            if lower.contains("bug") || lower.contains("fix") || lower.contains("error") {
                responseText = "I traced the issue in **\(wsName)** using **\(modelName)** (`\(self.selectedMode.label)` · `\(self.selectedEffort.label)`).\(attachNote)\n\n### Root Cause & Patch\nThe async handler was dropping state updates during reconnects. Guarding the session token and re-syncing snapshots fixes it cleanly:\n\n```swift\nguard let token = sessionToken else { return }\ntry await syncSnapshots(for: token)\n```\n\nYou can inspect the full diff in **Sidebar → Workspace Explorer → Diffs**, or edit your prompt above to adjust the approach."
            } else if lower.contains("plan") || self.selectedMode == .plan {
                responseText = "Here is the implementation plan from **\(modelName)** for **\(wsName)**:\(attachNote)\n\n1. **Audit current entry points** and isolate shared state mutations.\n2. **Apply atomic patch** with zero breaking protocol changes.\n3. **Verify end-to-end** via unit tests and live iPhone preview.\n\nReply with `/run npm test` to execute the test suite with interactive Dynamic Island approval."
            } else {
                responseText = "Handled in **\(self.selectedMode.label) Mode** with **\(modelName)** (`\(self.selectedEffort.label)` reasoning).\(attachNote)\n\nI scanned **\(wsName)** and prepared an updated implementation:\n\n```swift\n// Synced via Cursor Remote · \(modelName)\nfunc executeRemoteTask(prompt: String) async throws -> ResultSummary {\n    try await bridge.dispatch(prompt, effort: .\(self.selectedEffort.rawValue))\n}\n```\n\nTap **Regenerate** below to try a different model, or open the left sidebar to switch chats, pair your PC, or inspect live diffs."
            }

            guard let currentIdx = self.sessions.firstIndex(where: { $0.id == sessionId }) else { return }
            let streamMsg = ChatMessage(
                id: assistantId,
                sessionId: sessionId,
                role: "assistant",
                content: "",
                thinkingSummary: "Inspected \(wsName) context, verified \(modelName) capabilities, and drafted structured output.",
                modelId: self.selectedModelId,
                mode: self.selectedMode,
                attachments: nil,
                toolCalls: [ToolCallRecord(id: UUID().uuidString, name: "WorkspaceSearch", summary: "Scanned \(wsName)", status: "completed", startedAt: startedAt, finishedAt: ISO8601DateFormatter().string(from: Date()), outputPreview: "3 files matched")],
                diffStats: self.selectedMode == .agent ? DiffStats(filesChanged: 2, additions: 34, deletions: 6) : nil,
                createdAt: startedAt,
                isStreaming: true
            )
            self.sessions[currentIdx].messages.append(streamMsg)
            self.sessions[currentIdx].status = .streaming

            var streamingSnap = initialSnap
            streamingSnap.status = .streaming
            streamingSnap.currentStep = "Streaming from \(modelName)"
            streamingSnap.progress = 0.68
            self.upsertLiveSnapshot(streamingSnap)

            let words = responseText.split(separator: " ", omittingEmptySubsequences: false)
            for (index, word) in words.enumerated() {
                guard !Task.isCancelled else { return }
                if let liveSIdx = self.sessions.firstIndex(where: { $0.id == sessionId }),
                   let mIdx = self.sessions[liveSIdx].messages.firstIndex(where: { $0.id == assistantId }) {
                    self.sessions[liveSIdx].messages[mIdx].content += (index == 0 ? "" : " ") + word
                }
                if index % 7 == 0 { self.haptic(.light) }
                try? await Task.sleep(nanoseconds: 24_000_000)
            }

            if let liveSIdx = self.sessions.firstIndex(where: { $0.id == sessionId }) {
                if let mIdx = self.sessions[liveSIdx].messages.firstIndex(where: { $0.id == assistantId }) {
                    self.sessions[liveSIdx].messages[mIdx].isStreaming = false
                }
                self.sessions[liveSIdx].status = .completed
                self.sessions[liveSIdx].contextTokensUsed += 480
                self.sessions[liveSIdx].updatedAt = ISO8601DateFormatter().string(from: Date())
            }
            self.tasksCompletedCount += 1
            self.saveLocalSessions()
            self.hapticNotification(.success)
            self.voice.speakSummary(responseText)

            var doneSnap = initialSnap
            doneSnap.status = .completed
            doneSnap.currentStep = "Completed · +34 / -6"
            doneSnap.progress = 1.0
            doneSnap.updatedAt = ISO8601DateFormatter().string(from: Date())
            self.upsertLiveSnapshot(doneSnap)
        }
    }

    func respondToPermission(_ request: PermissionRequest, decision: PermissionDecision, reason: String? = nil) {
        Task { [weak self] in
            guard let self else { return }
            if request.requiresBiometric && decision != .deny {
                let verified = await self.authenticateBiometric(reason: "Approve high-risk action: \(request.title)")
                guard verified else {
                    self.showToast("Face ID verification cancelled.")
                    self.hapticNotification(.error)
                    return
                }
            }

            self.pendingPermissions.removeAll { $0.id == request.id }
            if self.activePermissionSheet?.id == request.id {
                self.activePermissionSheet = self.pendingPermissions.first
            }
            self.hapticNotification(decision == .deny ? .warning : .success)

            if !self.isDemoMode && self.connection.isConnected {
                self.connection.sendEncryptedRpc([
                    "type": "permission.respond",
                    "requestId": request.id,
                    "decision": decision.rawValue,
                    "reason": reason ?? "",
                    "biometricVerified": true
                ])
            } else if let sIdx = self.sessions.firstIndex(where: { $0.id == request.sessionId }) {
                let outcomeText = decision == .deny
                    ? "Permission **denied** for `\(request.commandOrDiff ?? request.toolName)`\(reason?.isEmpty == false ? " (Reason: \(reason!))" : "")."
                    : "Permission **approved** (`\(decision.rawValue)`). Executed `\(request.commandOrDiff ?? request.toolName)` cleanly with exit code `0`."
                let reply = ChatMessage(id: UUID().uuidString, sessionId: request.sessionId, role: "assistant", content: outcomeText, thinkingSummary: "Permission gate resolved via iPhone.", modelId: self.selectedModelId, mode: self.selectedMode, attachments: nil, toolCalls: [ToolCallRecord(id: UUID().uuidString, name: request.toolName, summary: request.commandOrDiff ?? request.title, status: decision == .deny ? "denied" : "completed", startedAt: request.createdAt, finishedAt: ISO8601DateFormatter().string(from: Date()), outputPreview: decision == .deny ? "Denied" : "Exit 0")], diffStats: nil, createdAt: ISO8601DateFormatter().string(from: Date()), isStreaming: false)
                self.sessions[sIdx].messages.append(reply)
                self.sessions[sIdx].status = decision == .deny ? .cancelled : .completed
                self.saveLocalSessions()
            }

            if var snap = self.liveSnapshots.first(where: { $0.sessionId == request.sessionId }) {
                snap.pendingApproval = nil
                snap.pendingApprovalsCount = self.pendingPermissions.count
                snap.status = decision == .deny ? .cancelled : .completed
                snap.currentStep = decision == .deny ? "Denied from iPhone" : "Approved · Completed"
                snap.progress = 1.0
                snap.updatedAt = ISO8601DateFormatter().string(from: Date())
                self.upsertLiveSnapshot(snap)
            }
        }
    }

    func abortActiveRun() {
        demoStreamTask?.cancel()
        guard let sIdx = activeSessionBinding else { return }
        let sessionId = sessions[sIdx].id
        sessions[sIdx].status = .cancelled
        if let lastIdx = sessions[sIdx].messages.indices.last, sessions[sIdx].messages[lastIdx].isStreaming == true {
            sessions[sIdx].messages[lastIdx].isStreaming = false
        }
        saveLocalSessions()
        hapticNotification(.warning)
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "chat.abort", "sessionId": sessionId])
        }
        if var snap = liveSnapshots.first(where: { $0.sessionId == sessionId }) {
            snap.status = .cancelled
            snap.currentStep = "Stopped remotely"
            snap.progress = 1.0
            upsertLiveSnapshot(snap)
        }
        showToast("Generation stopped")
    }

    func compactActiveContext() {
        guard let sIdx = activeSessionBinding else { return }
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "chat.compact", "sessionId": sessions[sIdx].id])
        }
        sessions[sIdx].contextTokensUsed = max(1400, Int(Double(sessions[sIdx].contextTokensUsed) * 0.28))
        saveLocalSessions()
        showToast("Context compacted to \(sessions[sIdx].contextTokensUsed) tokens")
        haptic(.light)
    }

    func togglePinModel(_ modelId: String) {
        guard let idx = models.firstIndex(where: { $0.id == modelId }) else { return }
        let newPinned = !(models[idx].isPinned ?? false)
        models[idx].isPinned = newPinned
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "models.pin", "modelId": modelId, "pinned": newPinned])
        }
        haptic(.light)
    }

    func addCustomModel(id: String, name: String, providerLabel: String, endpoint: String) {
        let cleanedId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedId.isEmpty else { return }
        let custom = ModelDescriptor(id: cleanedId, displayName: name.isEmpty ? cleanedId : name, provider: "openai-compatible", providerLabel: providerLabel.isEmpty ? "Custom Endpoint" : providerLabel, endpoint: endpoint.isEmpty ? nil : endpoint, contextWindow: 200_000, supportsReasoningEffort: true, supportedEfforts: [.low, .medium, .high], supportsVision: true, isCustom: true, isEnabled: true, isPinned: true, source: "cursor-settings")
        models.insert(custom, at: 0)
        updateActiveSessionModel(custom.id)
        showToast("Added custom model \(custom.displayName)")
        hapticNotification(.success)
    }

    func triggerDemoApproval() {
        let now = ISO8601DateFormatter().string(from: Date())
        let req = PermissionRequest(id: UUID().uuidString, sessionId: activeSessionId, workspaceId: activeWorkspaceId, workspaceName: activeWorkspace?.name ?? "Cursor Remote App", toolName: "Shell", title: "Run Production Migration", summary: "Requires Face ID + explicit confirmation before modifying database schema.", commandOrDiff: "npx prisma migrate deploy && npm run verify", filePaths: [".env.production"], riskLevel: .destructiveShell, requiresBiometric: true, createdAt: now)
        pendingPermissions.insert(req, at: 0)
        activePermissionSheet = req
        let snap = LiveActivitySnapshot(taskId: "live-approval-\(req.id.prefix(6))", sessionId: activeSessionId, workspaceName: req.workspaceName, modelName: selectedModel?.displayName ?? "Gemini 4 Neon", status: .awaitingApproval, currentStep: "Approval needed: \(req.title)", progress: 0.58, activeTasksCount: max(1, liveSnapshots.count), pendingApprovalsCount: pendingPermissions.count, pendingApproval: PendingApprovalSummary(requestId: req.id, title: req.title, toolName: req.toolName, riskLevel: req.riskLevel), startedAt: now, updatedAt: now)
        upsertLiveSnapshot(snap)
        hapticNotification(.warning)
    }

    func upsertLiveSnapshot(_ snapshot: LiveActivitySnapshot) {
        if let idx = liveSnapshots.firstIndex(where: { $0.taskId == snapshot.taskId }) {
            liveSnapshots[idx] = snapshot
        } else {
            liveSnapshots.insert(snapshot, at: 0)
        }
        liveActivity.sync(snapshot: snapshot, allSnapshots: liveSnapshots, hostName: activeHost.hostName, isOnline: isDemoMode || connection.isConnected)
    }

    func pairFromQrString(_ raw: String) {
        guard let data = raw.data(using: .utf8),
              let payload = try? JSONDecoder().decode(PairingQrPayload.self, from: data) else {
            showToast("Invalid Cursor Remote QR code.")
            hapticNotification(.error)
            return
        }
        connection.connectAndPair(payload: payload)
    }

    func pairManually(lanUrl: String, pairingCode: String, hostPublicKey: String) {
        let normalizedUrl = lanUrl.hasPrefix("ws") ? lanUrl : "ws://\(lanUrl):48721/ws"
        let payload = PairingQrPayload(v: 1, hostId: "manual-host", hostName: "Desktop Workstation", lanUrl: normalizedUrl, relayUrl: nil, hostPublicKey: hostPublicKey, pairingCode: pairingCode, fingerprint: "MANUAL", expiresAt: "")
        connection.connectAndPair(payload: payload)
    }

    func runTerminalCommand(_ command: String) {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "terminal.run", "workspaceId": activeWorkspaceId, "command": trimmed])
            return
        }
        let newTerm = TerminalSessionInfo(id: UUID().uuidString.prefix(8).lowercased(), name: String(trimmed.prefix(24)), cwd: activeWorkspace?.name ?? "workspace", isRunning: false, lastExitCode: 0, recentOutput: "$ \(trimmed)\nExecuted cleanly on host workstation (exit 0).")
        terminals.insert(newTerm, at: 0)
        haptic(.light)
    }

    func runGitAction(_ action: String, message: String? = nil) {
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "git.action", "workspaceId": activeWorkspaceId, "action": action, "message": message ?? ""])
        }
        showToast("Git \(action) dispatched")
        hapticNotification(.success)
    }

    func runIdeCommand(_ command: String) {
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "ide.command", "workspaceId": activeWorkspaceId, "command": command])
        }
        showToast("IDE command '\(command)' sent")
        haptic(.light)
    }

    func openFile(_ node: FileNode) {
        guard !node.isDirectory else { return }
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "files.read", "workspaceId": activeWorkspaceId, "relativePath": node.path])
            return
        }
        openFilePath = node.path
        openFileLanguage = node.path.hasSuffix(".swift") ? "swift" : "typescript"
        openFileContent = "// \(node.path)\n// Live preview from \(activeHost.hostName)\n\nexport async function remoteControlEntry() {\n  return { status: 'connected', encryption: 'X25519 + AES-256-GCM' };\n}\n"
    }

    func authenticateBiometric(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return true
        }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }

    func unlockAppWithBiometrics() {
        Task { [weak self] in
            guard let self else { return }
            let ok = await self.authenticateBiometric(reason: "Unlock Cursor Remote")
            if ok { self.isAppLocked = false }
        }
    }

    func handleDeepLink(_ url: URL) {
        guard url.scheme == "cursorremote" else { return }
        let host = url.host ?? ""
        switch host {
        case "voice":
            showVoiceOverlay = true
            Task { await voice.startRecording() }
        case "approvals":
            if let first = pendingPermissions.first {
                activePermissionSheet = first
            } else {
                showLiveControlSheet = true
            }
        case "workspace":
            showWorkspaceSheet = true
        default:
            break
        }
    }

    func syncExtensionsOnForeground() {
        let actions = SharedStateBridge.consumeQueuedActions()
        for action in actions {
            if action.action == "approve" || action.action == "deny" {
                if let req = pendingPermissions.first(where: { $0.id == action.targetId }) {
                    respondToPermission(req, decision: action.action == "approve" ? .approve : .deny)
                }
            } else if action.action == "abort" {
                abortActiveRun()
            } else if action.action == "openVoice" {
                showVoiceOverlay = true
                Task { await voice.startRecording() }
            }
        }
        if let sharedText = SharedStateBridge.consumeSharedInboxText(), !sharedText.isEmpty {
            composerText = composerText.isEmpty ? sharedText : composerText + "\n\n" + sharedText
            showToast("Imported shared item into composer")
        }
    }

    private func startWidgetActionPolling() {
        widgetPollTimer?.invalidate()
        widgetPollTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncExtensionsOnForeground()
            }
        }
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if self?.toastMessage == message {
                self?.toastMessage = nil
            }
        }
    }

    func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    func hapticNotification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }
}
