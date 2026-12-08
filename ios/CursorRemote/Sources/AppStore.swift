import Foundation
import SwiftUI
import LocalAuthentication
import UIKit

enum MainTab: String, CaseIterable, Identifiable {
    case chat, workspace, activity, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chat: return "Chat"
        case .workspace: return "Workspace"
        case .activity: return "Live"
        case .settings: return "System"
        }
    }
    var icon: String {
        switch self {
        case .chat: return "bubble.left.and.sparkles"
        case .workspace: return "folder.badge.gearshape"
        case .activity: return "waveform.path.ecg"
        case .settings: return "slider.horizontal.3"
        }
    }
}

@MainActor
final class CursorRemoteStore: ObservableObject {
    @Published var selectedTab: MainTab = .chat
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
    @Published var autoApproveRules: [AutoApproveRule] = []

    @Published var fileTree: [FileNode] = []
    @Published var openFilePath: String?
    @Published var openFileContent: String = ""
    @Published var openFileLanguage: String = "swift"
    @Published var diffBranch: String = "main"
    @Published var diffFiles: [GitDiffFile] = []
    @Published var terminals: [TerminalSessionInfo] = []
    @Published var diagnostics: [DiagnosticItem] = []
    @Published var mcpServers: [McpServerStatus] = []
    @Published var cursorRules: [CursorRuleInfo] = []
    @Published var liveSnapshots: [LiveActivitySnapshot] = []

    @Published var composerText: String = ""
    @Published var pendingAttachments: [MessageAttachment] = []
    @Published var mentionedPaths: [String] = []
    @Published var toastMessage: String?

    @Published var showModelPicker: Bool = false
    @Published var showPairingSheet: Bool = false
    @Published var showCommandPalette: Bool = false
    @Published var showPaywall: Bool = false
    @Published var showMcpAndRulesSheet: Bool = false
    @Published var showVoiceOverlay: Bool = false

    @Published var tasksCompletedCount: Int = 42
    @Published var avgApprovalSeconds: Double = 3.4

    let connection = RemoteConnectionClient()
    let liveActivity = LiveActivityManager()
    let voice = VoiceTranscriber()
    let storeKit = StoreManager()

    private var demoStreamTask: Task<Void, Never>?
    private var widgetPollTimer: Timer?

    var accentColor: Color { accentPreset.color }

    var activeWorkspace: WorkspaceInfo? {
        workspaces.first { $0.id == activeWorkspaceId } ?? workspaces.first
    }

    var activeSession: ChatSession? {
        sessions.first { $0.id == activeSessionId } ?? sessions.first
    }

    var selectedModel: ModelDescriptor? {
        models.first { $0.id == selectedModelId } ?? models.first
    }

    var activeSessionBinding: Int? {
        sessions.firstIndex { $0.id == activeSessionId }
    }

    var isStreamingActive: Bool {
        guard let status = activeSession?.status else { return false }
        return status == .thinking || status == .streaming || status == .runningTool || status == .awaitingApproval
    }

    init() {
        let demoHost = HostInfo(
            hostId: "demo-host-01",
            hostName: "Youssef-Workstation",
            platform: "win32",
            osVersion: "Windows 11 Pro",
            daemonVersion: "1.0.0",
            lanAddresses: ["192.168.1.42"],
            lanPort: 48721,
            relayUrl: "wss://relay.cursorremote.app",
            publicKeyBase64: "DEMO_KEY",
            fingerprint: "A9F4-02C8-E71B-4D30",
            telemetry: HostTelemetry()
        )
        self.activeHost = demoHost
        self.hosts = [demoHost]

        if let savedAccent = UserDefaults.standard.string(forKey: "cursor_remote_accent"),
           let preset = AccentPreset(rawValue: savedAccent) {
            self.accentPreset = preset
        }
        let bioEnabled = UserDefaults.standard.bool(forKey: "cursor_remote_bio_lock")
        self.biometricLockEnabled = bioEnabled
        self.isAppLocked = bioEnabled

        seedDemoWorkspace()
        wireConnectionCallbacks()
        connection.startBonjourDiscovery()
        startWidgetActionPolling()
    }

    private func seedDemoWorkspace() {
        let now = ISO8601DateFormatter().string(from: Date())
        models = [
            ModelDescriptor(id: "Gemini2API/gemini-4-neon", displayName: "Gemini 4 Neon (Custom Proxy)", provider: "local-proxy", providerLabel: "Local OpenCodex Proxy", endpoint: "http://127.0.0.1:10100/v1", contextWindow: 1_000_000, supportsReasoningEffort: true, supportedEfforts: [.minimal, .low, .medium, .high], supportsVision: true, supportsAudio: true, isCustom: true, isEnabled: true, isPinned: true, source: "local-proxy"),
            ModelDescriptor(id: "FogLare/gpt-6-luna", displayName: "GPT-6 Luna (Custom)", provider: "openai-compatible", providerLabel: "Cursor Custom", endpoint: "http://127.0.0.1:10100/v1", contextWindow: 256_000, supportsReasoningEffort: true, supportedEfforts: [.low, .medium, .high, .max], supportsVision: true, isCustom: true, isEnabled: true, isPinned: true, source: "cursor-settings"),
            ModelDescriptor(id: "ollama/qwen3-coder:32b", displayName: "Qwen 3 Coder 32B (Ollama)", provider: "ollama", providerLabel: "Ollama Local", endpoint: "http://127.0.0.1:11434/v1", contextWindow: 128_000, supportsReasoningEffort: true, supportedEfforts: [.low, .medium, .high], supportsVision: false, isCustom: true, isEnabled: true, isPinned: false, source: "ollama"),
            ModelDescriptor(id: "claude-4-sonnet", displayName: "Claude 4 Sonnet", provider: "anthropic", providerLabel: "Anthropic", contextWindow: 200_000, supportsReasoningEffort: true, supportedEfforts: [.low, .medium, .high], supportsVision: true, isCustom: false, isEnabled: true, isPinned: true, source: "builtin"),
            ModelDescriptor(id: "cursor-auto", displayName: "Auto (Cursor Smart Router)", provider: "cursor-builtin", providerLabel: "Cursor", contextWindow: 200_000, supportsReasoningEffort: false, supportedEfforts: nil, supportsVision: true, isCustom: false, isEnabled: true, isPinned: false, source: "builtin")
        ]

        workspaces = [
            WorkspaceInfo(id: "ws-demo-1", name: "Cursor Remote App", path: "C:/Users/youss/OneDrive/Documents/Cursor Remote App", gitBranch: "main", gitDirtyCount: 3, isActive: true, openTabs: ["desktop-daemon/src/server.ts", "ios/CursorRemote/Sources/ChatView.swift"], runningTerminals: 2, activeTasksCount: 1),
            WorkspaceInfo(id: "ws-demo-2", name: "payments-edge-api", path: "C:/Users/youss/Projects/payments-edge-api", gitBranch: "feat/stripe-v4", gitDirtyCount: 1, isActive: false, openTabs: ["src/webhooks.ts"], runningTerminals: 1, activeTasksCount: 0)
        ]
        activeWorkspaceId = workspaces[0].id

        let welcomeAssistant = ChatMessage(
            id: "msg-welcome",
            sessionId: "sess-demo-1",
            role: "assistant",
            content: "Connected in **Sandbox Demo Mode** so you can test every feature immediately—including custom model switching, voice dictation, image/document uploads, permission approvals, and **Dynamic Island Live Activities**.\n\n```swift\n// End-to-End Encrypted Companion Bridge\nlet sessionKey = try crypto.deriveSessionKey(remotePublicKeyBase64: host.publicKeyBase64)\n```\n\nPair your computer anytime from the **System** tab via QR code or 6-digit pairing code.",
            thinkingSummary: "Verified E2EE Curve25519 identity and synced 5 host models (3 custom proxies + 2 built-ins).",
            modelId: "Gemini2API/gemini-4-neon",
            mode: .agent,
            attachments: nil,
            toolCalls: [
                ToolCallRecord(id: "tc-1", name: "ModelDiscovery", summary: "Synced 3 custom models from host Cursor settings & local proxy", status: "completed", startedAt: now, finishedAt: now, outputPreview: "Gemini 4 Neon, GPT-6 Luna, Qwen 3 Coder")
            ],
            diffStats: DiffStats(filesChanged: 4, additions: 142, deletions: 18),
            createdAt: now,
            isStreaming: false
        )

        sessions = [
            ChatSession(
                id: "sess-demo-1",
                workspaceId: "ws-demo-1",
                title: "Cursor Remote Mission Control",
                modelId: selectedModelId,
                mode: .agent,
                reasoningEffort: .high,
                maxMode: false,
                status: .idle,
                contextTokensUsed: 18_420,
                contextTokensLimit: 1_000_000,
                updatedAt: now,
                unreadCount: 0,
                messages: [welcomeAssistant]
            )
        ]
        activeSessionId = "sess-demo-1"

        autoApproveRules = [
            AutoApproveRule(id: "r-1", name: "Read-only file inspection", toolPattern: "^(Read|Glob|Grep)$", commandPattern: nil, riskLevels: [.readOnly], enabled: true),
            AutoApproveRule(id: "r-2", name: "Safe test runners", toolPattern: "Shell", commandPattern: "^(npm test|pytest|swift test)", riskLevels: [.readOnly], enabled: false)
        ]

        fileTree = [
            FileNode(name: "desktop-daemon", path: "desktop-daemon", isDirectory: true, sizeBytes: nil, gitStatus: "modified", children: [
                FileNode(name: "server.ts", path: "desktop-daemon/src/server.ts", isDirectory: false, sizeBytes: 12480, gitStatus: "modified", children: nil),
                FileNode(name: "modelDiscovery.ts", path: "desktop-daemon/src/modelDiscovery.ts", isDirectory: false, sizeBytes: 6120, gitStatus: "added", children: nil),
                FileNode(name: "permissionManager.ts", path: "desktop-daemon/src/permissionManager.ts", isDirectory: false, sizeBytes: 4210, gitStatus: nil, children: nil)
            ]),
            FileNode(name: "ios", path: "ios", isDirectory: true, sizeBytes: nil, gitStatus: "added", children: [
                FileNode(name: "project.yml", path: "ios/project.yml", isDirectory: false, sizeBytes: 1890, gitStatus: "added", children: nil),
                FileNode(name: "ChatView.swift", path: "ios/CursorRemote/Sources/ChatView.swift", isDirectory: false, sizeBytes: 14920, gitStatus: "added", children: nil)
            ]),
            FileNode(name: "relay-server", path: "relay-server", isDirectory: true, sizeBytes: nil, gitStatus: nil, children: [
                FileNode(name: "server.ts", path: "relay-server/src/server.ts", isDirectory: false, sizeBytes: 5110, gitStatus: nil, children: nil)
            ])
        ]

        diffFiles = [
            GitDiffFile(path: "desktop-daemon/src/modelDiscovery.ts", status: "modified", additions: 28, deletions: 4, hunks: [
                GitDiffHunk(id: "h1", header: "@@ -84,6 +84,12 @@ export async function discoverAllHostModels", oldStart: 84, newStart: 84, lines: [
                    GitDiffLine(type: "context", content: "  const uniqueTargets = Array.from(new Map(probeTargets.map((t) => [t.baseUrl, t])).values());", oldLine: 84, newLine: 84),
                    GitDiffLine(type: "delete", content: "  return getBuiltinModels();", oldLine: 85, newLine: nil),
                    GitDiffLine(type: "add", content: "  const probedResults = await Promise.all([...uniqueTargets.map(probeOpenAICompatibleEndpoint), probeOllama()]);", oldLine: nil, newLine: 85),
                    GitDiffLine(type: "add", content: "  return deduplicateModels([customModels, ...probedResults, getBuiltinModels()]);", oldLine: nil, newLine: 86)
                ])
            ])
        ]

        terminals = [
            TerminalSessionInfo(id: "term-1", name: "daemon:dev", cwd: "Cursor Remote App", isRunning: true, lastExitCode: nil, recentOutput: "$ npm run dev:daemon\nCursor Remote Companion listening on ws://192.168.1.42:48721/ws\nDiscovered 5 model(s) on host.\nE2EE handshake ready (X25519 + AES-256-GCM)."),
            TerminalSessionInfo(id: "term-2", name: "npm test", cwd: "Cursor Remote App", isRunning: false, lastExitCode: 0, recentOutput: "$ npm test\n✔ X25519 + HKDF-SHA256 + AES-256-GCM roundtrip\n✔ PermissionManager enforces biometric verification\n✔ ZeroKnowledgeRelay forwards opaque encrypted frames\nℹ pass 7 / fail 0")
        ]

        diagnostics = [
            DiagnosticItem(id: "d-1", filePath: "desktop-daemon/src/server.ts", line: 214, column: 9, severity: "warning", source: "eslint", message: "Prefer explicit timeout on relay reconnect loop.")
        ]

        mcpServers = [
            McpServerStatus(id: "vercel", name: "Vercel Platform MCP", status: "connected", tools: [
                McpToolEntry(name: "list_deployments", enabled: true),
                McpToolEntry(name: "get_runtime_logs", enabled: true),
                McpToolEntry(name: "create_deployment", enabled: false)
            ]),
            McpServerStatus(id: "cursor-browser", name: "Cursor IDE Browser", status: "connected", tools: [
                McpToolEntry(name: "browser_navigate", enabled: true),
                McpToolEntry(name: "browser_take_screenshot", enabled: true)
            ])
        ]

        cursorRules = [
            CursorRuleInfo(id: "rule-1", name: "aistudio2api-iron-law.mdc", path: ".cursor/rules/aistudio2api-iron-law.mdc", scope: "global", enabled: true),
            CursorRuleInfo(id: "rule-2", name: "AGENTS.md", path: "AGENTS.md", scope: "workspace", enabled: true)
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
            self.showToast("Paired with \(host.hostName) (E2EE Verified)")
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
                if let mIdx = sessions[sIdx].messages.firstIndex(where: { $0.id == msg.message.id }) {
                    sessions[sIdx].messages[mIdx] = msg.message
                } else {
                    sessions[sIdx].messages.append(msg.message)
                }
                tasksCompletedCount += 1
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
            let newSess = ChatSession(id: UUID().uuidString, workspaceId: activeWorkspaceId, title: String(promptText.prefix(42)), modelId: selectedModelId, mode: selectedMode, reasoningEffort: selectedEffort, maxMode: maxMode, status: .thinking, contextTokensUsed: 2048, contextTokensLimit: selectedModel?.contextWindow ?? 200_000, updatedAt: now, unreadCount: 0, messages: [])
            sessions.insert(newSess, at: 0)
            activeSessionId = newSess.id
        }

        guard let sIdx = activeSessionBinding else { return }
        let userMessage = ChatMessage(id: UUID().uuidString, sessionId: sessions[sIdx].id, role: "user", content: promptText, thinkingSummary: nil, modelId: selectedModelId, mode: selectedMode, attachments: attachmentsToSend.isEmpty ? nil : attachmentsToSend, toolCalls: nil, diffStats: nil, createdAt: now, isStreaming: false)
        sessions[sIdx].messages.append(userMessage)
        sessions[sIdx].modelId = selectedModelId
        sessions[sIdx].mode = selectedMode
        sessions[sIdx].reasoningEffort = selectedEffort
        sessions[sIdx].status = .thinking
        sessions[sIdx].updatedAt = now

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
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard !Task.isCancelled else { return }

            let wantsPermission = prompt.lowercased().contains("run") || prompt.lowercased().contains("deploy") || prompt.lowercased().contains("delete") || prompt.lowercased().contains("test") || prompt.hasPrefix("/run")
            if wantsPermission {
                let isDestructive = prompt.lowercased().contains("delete") || prompt.lowercased().contains("force")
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
                self.sessions[sIdx].status = .awaitingApproval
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

            let attachNote = attachments.isEmpty ? "" : "\n\nProcessed **\(attachments.count) attachment(s)**: " + attachments.map { "`\($0.fileName)`" }.joined(separator: ", ")
            let responseText = "Executed in **\(self.selectedMode.label) Mode** via **\(modelName)** (`\(self.selectedEffort.label)` reasoning).\(attachNote)\n\nI inspected `\(wsName)` and prepared the clean diff:\n\n```swift\n// Live update synced to Dynamic Island & Host IDE\nfunc applyRemotePatch() async throws {\n    try await bridge.commitVerifiedChanges(biometric: true)\n}\n```\n\nTip: Type `/run npm test` or tap **Simulate Permission** in the Live tab to preview interactive Dynamic Island **Approve / Deny** controls."

            let streamMsg = ChatMessage(id: assistantId, sessionId: sessionId, role: "assistant", content: "", thinkingSummary: "Inspected workspace files, checked custom model capabilities, and prepared structured response.", modelId: self.selectedModelId, mode: self.selectedMode, attachments: nil, toolCalls: [ToolCallRecord(id: UUID().uuidString, name: "WorkspaceSearch", summary: "Scanned \(wsName) symbols", status: "completed", startedAt: startedAt, finishedAt: ISO8601DateFormatter().string(from: Date()), outputPreview: "3 matching files")], diffStats: DiffStats(filesChanged: 2, additions: 34, deletions: 6), createdAt: startedAt, isStreaming: true)
            self.sessions[sIdx].messages.append(streamMsg)
            self.sessions[sIdx].status = .streaming

            var streamingSnap = initialSnap
            streamingSnap.status = .streaming
            streamingSnap.currentStep = "Streaming from \(modelName)"
            streamingSnap.progress = 0.68
            self.upsertLiveSnapshot(streamingSnap)

            let words = responseText.split(separator: " ", omittingEmptySubsequences: false)
            for (index, word) in words.enumerated() {
                guard !Task.isCancelled else { return }
                if let mIdx = self.sessions[sIdx].messages.firstIndex(where: { $0.id == assistantId }) {
                    self.sessions[sIdx].messages[mIdx].content += (index == 0 ? "" : " ") + word
                }
                if index % 6 == 0 { self.haptic(.light) }
                try? await Task.sleep(nanoseconds: 28_000_000)
            }

            if let mIdx = self.sessions[sIdx].messages.firstIndex(where: { $0.id == assistantId }) {
                self.sessions[sIdx].messages[mIdx].isStreaming = false
            }
            self.sessions[sIdx].status = .completed
            self.sessions[sIdx].contextTokensUsed += 480
            self.tasksCompletedCount += 1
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
        showToast("Agent stopped.")
    }

    func compactActiveContext() {
        guard let sIdx = activeSessionBinding else { return }
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "chat.compact", "sessionId": sessions[sIdx].id])
        }
        sessions[sIdx].contextTokensUsed = max(1400, Int(Double(sessions[sIdx].contextTokensUsed) * 0.28))
        showToast("Context compacted to \(sessions[sIdx].contextTokensUsed) tokens.")
        haptic(.light)
    }

    func createNewSession() {
        let now = ISO8601DateFormatter().string(from: Date())
        let created = ChatSession(id: UUID().uuidString, workspaceId: activeWorkspaceId, title: "New Session", modelId: selectedModelId, mode: selectedMode, reasoningEffort: selectedEffort, maxMode: maxMode, status: .idle, contextTokensUsed: 0, contextTokensLimit: selectedModel?.contextWindow ?? 200_000, updatedAt: now, unreadCount: 0, messages: [])
        sessions.insert(created, at: 0)
        activeSessionId = created.id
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
        selectedModelId = custom.id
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
        showToast("Git \(action) dispatched.")
        hapticNotification(.success)
    }

    func runIdeCommand(_ command: String) {
        if !isDemoMode && connection.isConnected {
            connection.sendEncryptedRpc(["type": "ide.command", "workspaceId": activeWorkspaceId, "command": command])
        }
        showToast("IDE command '\(command)' sent.")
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
            selectedTab = .chat
            showVoiceOverlay = true
            Task { await voice.startRecording() }
        case "approvals":
            selectedTab = .activity
            activePermissionSheet = pendingPermissions.first
        case "workspace":
            selectedTab = .workspace
        default:
            selectedTab = .chat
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
                selectedTab = .chat
                showVoiceOverlay = true
                Task { await voice.startRecording() }
            }
        }
        if let sharedText = SharedStateBridge.consumeSharedInboxText(), !sharedText.isEmpty {
            selectedTab = .chat
            composerText = composerText.isEmpty ? sharedText : composerText + "\n\n" + sharedText
            showToast("Imported shared item into composer.")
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
            try? await Task.sleep(nanoseconds: 2_800_000_000)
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
