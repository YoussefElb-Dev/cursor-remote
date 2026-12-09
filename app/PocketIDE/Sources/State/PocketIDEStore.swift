import Combine
import CryptoKit
import Foundation
import SwiftUI

// MARK: - Rich UI Timeline Models

public struct ChatTurnItem: Identifiable, Equatable {
    public enum Kind: Equatable {
        case userPrompt(String, attachmentsCount: Int)
        case assistantMessage(text: String, thinking: String, model: String, isStreaming: Bool, durationMs: UInt64?)
        case toolCall(callId: String, toolName: String, title: String, summary: String, output: String, success: Bool?, durationMs: UInt64?)
        case diffCard(DiffProposedPayload)
        case testCard(TestResultPayload)
        case screenshotCard(ScreenshotPayload)
        case statusNotice(String, isError: Bool)
    }

    public let id: String
    public let timestamp: Date
    public var kind: Kind
}

public struct SessionDetailState: Equatable {
    public var summary: SessionSummary
    public var subscriptionLevel: SubscriptionLevel = .live
    public var items: [ChatTurnItem] = []
    public var diffs: [DiffProposedPayload] = []
    public var changedFiles: [FileChangedPayload] = []
    public var terminalOutput: String = ""
    public var terminalId: String = "term_main"
    public var usage: UsageUpdatedPayload?
}

public enum AppTab: Int, Hashable {
    case sessions = 0
    case chat = 1
    case approvals = 2
    case workspace = 3
    case settings = 4
}

// MARK: - Root Store

@MainActor
public final class PocketIDEStore: ObservableObject {
    // Navigation & Modals
    @Published public var selectedTab: AppTab = .chat
    @Published public var workspaceSection: Int = 0
    @Published public var showPairingSheet: Bool = false
    @Published public var showModelPicker: Bool = false
    @Published public var showNewSessionSheet: Bool = false
    @Published public var showDebugHUD: Bool = false
    @Published public var isComposerFocused: Bool = false
    @Published public var isDemoMode: Bool = false

    public func openFreshDraftChat() {
        activeSessionId = nil
        selectedTab = .chat
    }

    // Paired Machines & Connection
    @Published public var machines: [PairingMachine] = []
    @Published public var activeMachineId: String?
    @Published public var telemetry = TransportTelemetry()
    @Published public var transportPreference: TransportPreference = .autoDirectFirst {
        didSet { persistSettings() }
    }
    @Published public var requireFaceIDForDestructive: Bool = true {
        didSet { persistSettings() }
    }

    // Workspace, Models, Sessions
    @Published public var workspaces: [WorkspaceInfo] = []
    @Published public var models: [ModelInfo] = PocketIDEStore.defaultBuiltinModels
    @Published public var selectedModelId: String = "composer-2.5"
    @Published public var selectedReasoningEffort: String = "medium"
    @Published public var selectedMode: AgentMode = .manualApprove
    @Published public var sessions: [String: SessionDetailState] = [:]
    @Published public var activeSessionId: String?

    // Approvals & Workspace Tools
    @Published public var pendingApprovals: [PermissionRequestedPayload] = []
    @Published public var fileViewerPath: String = ""
    @Published public var fileViewerContent: String = ""
    @Published public var gitStatusJSON: String = ""
    @Published public var doctorReportJSON: String = ""
    @Published public var lastBannerMessage: String?
    @Published public var draftPromptText: String = ""

    public let deviceId: String
    public let identityKey: Curve25519.KeyAgreement.PrivateKey
    public let eventStore = LocalEventStore()
    public let transport = PocketIDETransportClient()
    public let liveActivities = LiveActivityCoordinator()

    private let machinesKey = "pocketide.pairedMachines.v1"
    private let deviceIdKey = "pocketide.deviceId.v1"
    private let prefKey = "pocketide.transportPref.v1"
    private let faceIDKey = "pocketide.faceIDDestructive.v1"
    private var pendingAckHandlers: [String: (CommandAckPayload) -> Void] = [:]

    public init() {
        if let existing = UserDefaults.standard.string(forKey: deviceIdKey) {
            self.deviceId = existing
        } else {
            let created = "ios-" + UUID().uuidString.prefix(12).lowercased()
            UserDefaults.standard.set(created, forKey: deviceIdKey)
            self.deviceId = created
        }
        self.identityKey = PocketIDECrypto.loadOrCreateIdentityKey()
        loadPersistedState()
        wireTransportCallbacks()
        consumeSharedHandoffs()

        if let first = machines.first {
            activeMachineId = first.machineId
            connect(to: first)
        } else {
            enableDemoMode()
        }
    }

    public var activeMachine: PairingMachine? {
        machines.first(where: { $0.machineId == activeMachineId }) ?? machines.first
    }

    public var activeSession: SessionDetailState? {
        guard let sid = activeSessionId else { return nil }
        return sessions[sid]
    }

    public var sortedSessions: [SessionSummary] {
        sessions.values
            .map(\.summary)
            .sorted { ($0.updatedAtMs ?? 0) > ($1.updatedAtMs ?? 0) }
    }

    public var activeModel: ModelInfo? {
        models.first(where: { $0.id == selectedModelId }) ?? models.first
    }

    public var publicKeyBase64: String {
        identityKey.publicKey.rawRepresentation.base64EncodedString()
    }

    // MARK: - Transport Wiring

    private func wireTransportCallbacks() {
        transport.onTelemetry = { [weak self] snap in
            Task { @MainActor in
                self?.telemetry = snap
            }
        }
        transport.onConnected = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isDemoMode = false
                self.requestSessionList()
                self.resumeAllKnownSessions()
            }
        }
        transport.onEnvelope = { [weak self] env in
            Task { @MainActor in
                self?.handleIncomingEnvelope(env)
            }
        }
    }

    public func connect(to machine: PairingMachine) {
        activeMachineId = machine.machineId
        isDemoMode = false
        transport.connect(
            machine: machine,
            deviceId: deviceId,
            deviceName: "iPhone",
            preference: transportPreference
        )
    }

    public func reconnectActive() {
        guard let machine = activeMachine else { return }
        connect(to: machine)
    }

    // MARK: - Pairing & Deep Links

    public func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "pocketide" else { return }
        if url.host == "pair", let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).compactMap { q in
                q.value.map { (q.name, $0) }
            })
            let lan = items["lan"] ?? ""
            let host = lan.split(separator: ":").first.map(String.init) ?? lan
            let code = items["code"] ?? ""
            let relay = items["relay"] ?? ""
            if !host.isEmpty && !code.isEmpty {
                Task {
                    _ = try? await pairWithBridge(host: host, httpPort: 8765, tcpPort: 8766, relayURL: relay, shortCode: code)
                }
            }
        } else if url.host == "approvals" {
            selectedTab = .approvals
        }
    }

    public func consumeSharedHandoffs() {
        if let sharedPrompt = PocketSharedStore.consumePendingSharePrompt(), !sharedPrompt.isEmpty {
            draftPromptText = sharedPrompt
            selectedTab = .chat
        }
        if let action = PocketSharedStore.consumePendingIntentAction() {
            switch action {
            case "open_approvals":
                selectedTab = .approvals
            case "stop_active_session":
                interruptActiveSession()
            default:
                break
            }
        }
    }

    public func pairWithBridge(
        host: String,
        httpPort: Int,
        tcpPort: Int,
        relayURL: String,
        shortCode: String
    ) async throws -> PairingMachine {
        let resp = try await PocketIDETransportClient.completePairing(
            host: host,
            httpPort: httpPort,
            deviceId: deviceId,
            deviceName: "iPhone",
            publicKeyB64: publicKeyBase64,
            code: shortCode
        )
        // Verify SAS locally against bridge public key + short code transcript.
        var verifiedSAS = resp.sasCode
        if let bridgePub = Data(base64Encoded: resp.bridgePubB64) {
            let localSAS = PocketIDECrypto.verificationCode(
                bridgePub: bridgePub,
                phonePub: identityKey.publicKey.rawRepresentation,
                transcript: Data(shortCode.utf8)
            )
            verifiedSAS = localSAS
        }
        let machine = PairingMachine(
            machineId: resp.machineId,
            machineName: resp.machineName,
            lanHost: host,
            tcpPort: tcpPort,
            httpPort: httpPort,
            relayURL: relayURL,
            bridgePubKeyB64: resp.bridgePubB64,
            sasCode: verifiedSAS,
            pairedAt: Date()
        )
        machines.removeAll { $0.machineId == machine.machineId }
        machines.insert(machine, at: 0)
        persistMachines()
        connect(to: machine)
        PocketHaptics.success()
        return machine
    }

    public func removeMachine(_ machine: PairingMachine) {
        machines.removeAll { $0.machineId == machine.machineId }
        persistMachines()
        if activeMachineId == machine.machineId {
            transport.disconnect()
            activeMachineId = machines.first?.machineId
        }
    }

    public func triggerEmergencyKillSwitch() async {
        guard let machine = activeMachine else { return }
        try? await PocketIDETransportClient.triggerKillSwitch(host: machine.lanHost, httpPort: machine.httpPort)
        transport.disconnect()
        lastBannerMessage = "Kill switch activated — all paired devices revoked on \(machine.machineName)."
        PocketHaptics.warning()
    }

    public func runBridgeDoctor() async {
        if isDemoMode {
            doctorReportJSON = "{\"status\":\"healthy\",\"bridge_version\":\"1.0.0\",\"adapters\":[\"cursor-cli\",\"cursor-acp\",\"cursor-cloud\",\"claude-code\"],\"e2ee\":\"x25519+chacha20poly1305\"}"
            return
        }
        guard let machine = activeMachine else { return }
        if let json = try? await PocketIDETransportClient.fetchDoctorJSON(host: machine.lanHost, httpPort: machine.httpPort) {
            doctorReportJSON = json
        }
    }

    // MARK: - Outbound Commands

    public func requestSessionList() {
        guard !isDemoMode else { return }
        let env = WireEnvelope(type: "session.list.request", payload: .object([:]))
        transport.send(env)
    }

    public func resumeAllKnownSessions() {
        guard !isDemoMode else { return }
        for (sid, detail) in sessions {
            let lastSeq = eventStore.lastSeq(for: sid)
            let payload = ResumeCommandPayload(sid: sid, lastSeq: lastSeq, level: detail.subscriptionLevel)
            if let env = try? WireEnvelope.make(type: "resume", sid: sid, payload: payload) {
                transport.send(env)
            }
        }
    }

    public func setSubscriptionLevel(sid: String, level: SubscriptionLevel) {
        sessions[sid]?.subscriptionLevel = level
        guard !isDemoMode else { return }
        let payload = SubscriptionSetPayload(sid: sid, level: level)
        if let env = try? WireEnvelope.make(type: "subscription.set", sid: sid, payload: payload) {
            transport.send(env)
        }
    }

    public func startSession(
        workspaceId: String,
        prompt: String,
        model: String,
        mode: AgentMode,
        reasoningEffort: String,
        createWorktree: Bool,
        branch: String,
        customInstructions: String
    ) {
        if isDemoMode {
            let sid = "s_demo_\(Int.random(in: 100...999))"
            let ws = workspaces.first(where: { $0.id == workspaceId }) ?? workspaces.first
            let sum = SessionSummary(
                sid: sid,
                machineId: "demo-macbook",
                workspaceId: ws?.id ?? "ws_1",
                workspaceName: ws?.name ?? "pocketide-api",
                title: String(prompt.prefix(48)),
                model: model,
                mode: mode,
                state: .thinking,
                lastLine: "Starting turn…",
                lastSeq: 1,
                updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                pendingApprovals: 0,
                adapter: "cursor-cli"
            )
            sessions[sid] = SessionDetailState(
                summary: sum,
                items: [ChatTurnItem(id: UUID().uuidString, timestamp: Date(), kind: .userPrompt(prompt, attachmentsCount: 0))]
            )
            activeSessionId = sid
            selectedTab = .chat
            simulateDemoReply(sid: sid, prompt: prompt, model: model)
            return
        }

        let key = UUID().uuidString
        let cmd = SessionStartCommandPayload(
            workspaceId: workspaceId,
            prompt: prompt,
            model: model,
            mode: mode,
            reasoningEffort: reasoningEffort,
            createWorktree: createWorktree,
            branch: branch.isEmpty ? nil : branch,
            attachments: nil,
            customInstructions: customInstructions.isEmpty ? nil : customInstructions
        )
        pendingAckHandlers[key] = { [weak self] ack in
            guard let self, ack.accepted, let sid = ack.resultingSid, !sid.isEmpty else { return }
            self.activeSessionId = sid
            self.selectedTab = .chat
        }
        if let env = try? WireEnvelope.make(type: "session.start", idempotencyKey: key, payload: cmd) {
            transport.send(env)
        }
    }

    public func sendPrompt(text: String, attachments: [WireAttachment] = [], queueIfRunning: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let sid = activeSessionId else {
            let wsId = workspaces.first?.id ?? "ws_1"
            startSession(
                workspaceId: wsId,
                prompt: trimmed,
                model: selectedModelId,
                mode: selectedMode,
                reasoningEffort: selectedReasoningEffort,
                createWorktree: false,
                branch: "",
                customInstructions: ""
            )
            return
        }

        sessions[sid]?.items.append(
            ChatTurnItem(id: UUID().uuidString, timestamp: Date(), kind: .userPrompt(trimmed, attachmentsCount: attachments.count))
        )
        PocketHaptics.light()

        if isDemoMode {
            simulateDemoReply(sid: sid, prompt: trimmed, model: selectedModelId)
            return
        }

        let cmd = PromptSendCommandPayload(
            text: trimmed,
            model: selectedModelId,
            mode: selectedMode,
            attachments: attachments.isEmpty ? nil : attachments,
            mentionedPaths: extractMentionedPaths(from: trimmed),
            queueIfRunning: queueIfRunning
        )
        if let env = try? WireEnvelope.make(type: "prompt.send", sid: sid, payload: cmd) {
            transport.send(env)
        }
    }

    public func interruptActiveSession() {
        guard let sid = activeSessionId else { return }
        PocketHaptics.medium()
        if isDemoMode {
            sessions[sid]?.summary.state = .stopped
            sessions[sid]?.items.append(ChatTurnItem(id: UUID().uuidString, timestamp: Date(), kind: .statusNotice("Turn interrupted by user.", isError: false)))
            return
        }
        let env = WireEnvelope(sid: sid, type: "prompt.interrupt", idempotencyKey: UUID().uuidString, payload: .object(["reason": .string("user_interrupt")]))
        transport.send(env)
    }

    public func setMode(_ mode: AgentMode) {
        selectedMode = mode
        guard let sid = activeSessionId else { return }
        sessions[sid]?.summary.mode = mode
        guard !isDemoMode else { return }
        let env = WireEnvelope(sid: sid, type: "mode.set", idempotencyKey: UUID().uuidString, payload: .object(["mode": .string(mode.rawValue)]))
        transport.send(env)
    }

    public func setModel(_ modelId: String, reasoningEffort: String? = nil) {
        selectedModelId = modelId
        if let eff = reasoningEffort { selectedReasoningEffort = eff }
        guard let sid = activeSessionId else { return }
        sessions[sid]?.summary.model = modelId
        guard !isDemoMode else { return }
        let env = WireEnvelope(
            sid: sid,
            type: "model.set",
            idempotencyKey: UUID().uuidString,
            payload: .object(["model": .string(modelId), "reasoning_effort": .string(selectedReasoningEffort)])
        )
        transport.send(env)
    }

    // MARK: - Permission Approvals (with Hard Destructive + Face ID Guard)

    public func respondToPermission(
        _ request: PermissionRequestedPayload,
        decision: PermissionDecision,
        scope: ApprovalScope,
        reason: String = ""
    ) async {
        // Hard client-side guard matching D011: destructive commands can NEVER use `.always`.
        let safeScope: ApprovalScope = (request.riskLevel == .destructive && scope == .always) ? .once : scope
        var biometricOK = false
        if decision == .approve && (request.requiresBiometric == true || (requireFaceIDForDestructive && request.riskLevel == .destructive)) {
            biometricOK = await BiometricGuard.authenticate(reason: "Approve \(request.riskLevel.displayName) action: \(request.title)")
            guard biometricOK else {
                PocketHaptics.error()
                lastBannerMessage = "Face ID verification cancelled — approval not sent."
                return
            }
        }

        pendingApprovals.removeAll { $0.requestId == request.requestId }
        if let sid = request.sid ?? activeSessionId {
            let count = pendingApprovals.filter { ($0.sid ?? sid) == sid }.count
            sessions[sid]?.summary.pendingApprovals = UInt32(count)
            if count == 0 && sessions[sid]?.summary.state == .waitingApproval {
                sessions[sid]?.summary.state = .runningTool
            }
            sessions[sid]?.items.append(
                ChatTurnItem(
                    id: UUID().uuidString,
                    timestamp: Date(),
                    kind: .statusNotice(
                        decision == .approve
                            ? "Approved ‘\(request.title)’ (\(safeScope.displayName))"
                            : "Denied ‘\(request.title)’\(reason.isEmpty ? "" : ": \(reason)")",
                        isError: decision == .deny
                    )
                )
            )
        }
        decision == .approve ? PocketHaptics.success() : PocketHaptics.warning()
        syncLiveActivity()

        guard !isDemoMode else { return }
        let payload = PermissionRespondCommandPayload(
            requestId: request.requestId,
            decision: decision,
            scope: safeScope,
            reason: reason.isEmpty ? nil : reason,
            biometricVerified: biometricOK
        )
        if let env = try? WireEnvelope.make(type: "permission.respond", sid: request.sid ?? activeSessionId ?? "", payload: payload) {
            transport.send(env)
        }
    }

    // MARK: - Custom Model Management (Synced with Bridge)

    public func upsertCustomModel(_ model: ModelInfo, apiKeyEnv: String) {
        var copy = model
        copy.isCustom = true
        copy.isEnabled = true
        copy.source = "user-added"
        models.removeAll { $0.id == copy.id }
        models.insert(copy, at: 0)
        selectedModelId = copy.id
        PocketHaptics.success()

        guard !isDemoMode else { return }
        let payload = CustomModelUpsertPayload(model: copy, apiKeyEnv: apiKeyEnv.isEmpty ? nil : apiKeyEnv)
        if let env = try? WireEnvelope.make(type: "custom_model.upsert", payload: payload) {
            transport.send(env)
        }
    }

    public func deleteCustomModel(modelId: String) {
        models.removeAll { $0.id == modelId }
        if selectedModelId == modelId {
            selectedModelId = models.first?.id ?? "composer-2.5"
        }
        guard !isDemoMode else { return }
        let payload = CustomModelDeletePayload(modelId: modelId)
        if let env = try? WireEnvelope.make(type: "custom_model.delete", payload: payload) {
            transport.send(env)
        }
    }

    public func refreshModelsFromBridge() {
        guard !isDemoMode else {
            lastBannerMessage = "Models refreshed (Demo catalog)."
            return
        }
        let payload = ModelsRefreshPayload(probeLocalEndpoints: true)
        if let env = try? WireEnvelope.make(type: "models.refresh", payload: payload) {
            transport.send(env)
        }
    }

    // MARK: - Workspace Tools (Terminal, File Read, Git)

    public func sendTerminalInput(_ input: String) {
        guard let sid = activeSessionId else { return }
        sessions[sid]?.terminalOutput.append(input)
        if isDemoMode {
            sessions[sid]?.terminalOutput.append("\n[demo] executed: \(input.trimmingCharacters(in: .whitespacesAndNewlines))\n$ ")
            return
        }
        let termId = sessions[sid]?.terminalId ?? "term_main"
        let payload = TerminalInputCommandPayload(terminalId: termId, data: Data(input.utf8), cols: 90, rows: 30)
        if let env = try? WireEnvelope.make(type: "terminal.input", sid: sid, payload: payload) {
            transport.send(env)
        }
    }

    public func readWorkspaceFile(path: String) {
        let wsId = activeSession?.summary.workspaceId ?? workspaces.first?.id ?? "ws_1"
        fileViewerPath = path
        if isDemoMode {
            fileViewerContent = "// Demo preview of \(path)\npackage parser\n\nfunc Recover(tok Token) error {\n    return nil\n}\n"
            return
        }
        let key = UUID().uuidString
        pendingAckHandlers[key] = { [weak self] ack in
            guard let self else { return }
            if ack.accepted, let json = ack.responseJson {
                self.fileViewerContent = json
            } else {
                self.fileViewerContent = "Error: \(ack.errorMessage ?? ack.errorCode ?? "Failed to read file")"
            }
        }
        let payload = FileReadCommandPayload(workspaceId: wsId, path: path, startLine: 1, endLine: 400)
        if let env = try? WireEnvelope.make(type: "file.read", sid: activeSessionId ?? "", idempotencyKey: key, payload: payload) {
            transport.send(env)
        }
    }

    public func refreshGitStatus() {
        let wsId = activeSession?.summary.workspaceId ?? workspaces.first?.id ?? "ws_1"
        if isDemoMode {
            gitStatusJSON = "Branch: feat/parser-recovery\nM internal/parser/lexer.go (+14 / -4)\nM internal/parser/lexer_test.go (+28 / -0)"
            return
        }
        let key = UUID().uuidString
        pendingAckHandlers[key] = { [weak self] ack in
            self?.gitStatusJSON = ack.responseJson ?? (ack.errorMessage ?? "No status")
        }
        let payload = GitStatusCommandPayload(workspaceId: wsId)
        if let env = try? WireEnvelope.make(type: "git.status", sid: activeSessionId ?? "", idempotencyKey: key, payload: payload) {
            transport.send(env)
        }
    }

    public func commitGitChanges(message: String, stageAll: Bool) {
        let wsId = activeSession?.summary.workspaceId ?? workspaces.first?.id ?? "ws_1"
        if isDemoMode {
            lastBannerMessage = "Committed changes in demo workspace: \(message)"
            PocketHaptics.success()
            return
        }
        let key = UUID().uuidString
        pendingAckHandlers[key] = { [weak self] ack in
            self?.lastBannerMessage = ack.accepted ? "Git commit succeeded." : "Git commit failed: \(ack.errorMessage ?? "")"
            self?.refreshGitStatus()
        }
        let payload = GitCommitCommandPayload(workspaceId: wsId, message: message, paths: nil, stageAll: stageAll)
        if let env = try? WireEnvelope.make(type: "git.commit", sid: activeSessionId ?? "", idempotencyKey: key, payload: payload) {
            transport.send(env)
        }
    }

    // MARK: - Inbound Event Reducer (Seq Deduplication + Forward Compatibility)

    public func handleIncomingEnvelope(_ env: WireEnvelope) {
        if !eventStore.acceptIfNew(env) {
            return
        }

        switch env.type {
        case "handshake.response":
            if let hs = try? env.decodePayload(HandshakeResponsePayload.self) {
                if let ws = hs.workspaces, !ws.isEmpty { workspaces = ws }
                if let m = hs.models, !m.isEmpty { models = m }
            }

        case "models.sync":
            if let sync = try? env.decodePayload(ModelsSyncPayload.self), !sync.models.isEmpty {
                models = sync.models
            }

        case "session.list.response":
            if let resp = try? env.decodePayload(SessionListResponsePayload.self) {
                for sum in resp.sessions {
                    if sessions[sum.sid] == nil {
                        sessions[sum.sid] = SessionDetailState(summary: sum)
                    } else {
                        sessions[sum.sid]?.summary = sum
                    }
                }
                if activeSessionId == nil {
                    activeSessionId = sortedSessions.first?.sid
                }
            }

        case "command.ack":
            if let ack = try? env.decodePayload(CommandAckPayload.self) {
                if let handler = pendingAckHandlers.removeValue(forKey: ack.idempotencyKey) {
                    handler(ack)
                }
                if !ack.accepted {
                    lastBannerMessage = "\(ack.commandType): \(ack.errorMessage ?? ack.errorCode ?? "Rejected")"
                }
            }

        case "session.started":
            if let p = try? env.decodePayload(SessionStartedPayload.self) {
                let sum = SessionSummary(
                    sid: env.sid,
                    machineId: activeMachine?.machineId,
                    workspaceId: p.workspaceId,
                    workspaceName: p.workspaceName,
                    title: p.title,
                    model: p.model,
                    mode: p.mode,
                    state: .thinking,
                    lastLine: "Session started",
                    lastSeq: env.seq,
                    updatedAtMs: env.tsOrigin,
                    pendingApprovals: 0,
                    adapter: p.adapter
                )
                if sessions[env.sid] == nil {
                    sessions[env.sid] = SessionDetailState(summary: sum)
                } else {
                    sessions[env.sid]?.summary = sum
                }
                if activeSessionId == nil { activeSessionId = env.sid }
            }

        case "session.status":
            if let p = try? env.decodePayload(SessionStatusPayload.self) {
                ensureSession(env.sid)
                sessions[env.sid]?.summary.state = p.state
                if let detail = p.detail, !detail.isEmpty {
                    sessions[env.sid]?.summary.lastLine = detail
                }
                if let pa = p.pendingApprovals {
                    sessions[env.sid]?.summary.pendingApprovals = pa
                }
                sessions[env.sid]?.summary.updatedAtMs = env.tsOrigin
            }

        case "message.delta":
            if let p = try? env.decodePayload(MessageDeltaPayload.self) {
                ensureSession(env.sid)
                let msgId = p.messageId ?? "stream_\(env.sid)"
                let isThinking = (p.role ?? "assistant") == "thinking"
                if let idx = sessions[env.sid]?.items.lastIndex(where: { $0.id == msgId }) {
                    if case .assistantMessage(let text, let thinking, let model, _, let dur) = sessions[env.sid]?.items[idx].kind {
                        sessions[env.sid]?.items[idx].kind = .assistantMessage(
                            text: isThinking ? text : text + p.text,
                            thinking: isThinking ? thinking + p.text : thinking,
                            model: model,
                            isStreaming: true,
                            durationMs: dur
                        )
                    }
                } else {
                    sessions[env.sid]?.items.append(
                        ChatTurnItem(
                            id: msgId,
                            timestamp: Date(),
                            kind: .assistantMessage(
                                text: isThinking ? "" : p.text,
                                thinking: isThinking ? p.text : "",
                                model: sessions[env.sid]?.summary.model ?? selectedModelId,
                                isStreaming: true,
                                durationMs: nil
                            )
                        )
                    )
                }
                sessions[env.sid]?.summary.lastLine = String(p.text.prefix(120))
                sessions[env.sid]?.summary.updatedAtMs = env.tsOrigin
            }

        case "message.done":
            if let p = try? env.decodePayload(MessageDonePayload.self) {
                ensureSession(env.sid)
                let msgId = p.messageId.isEmpty ? "stream_\(env.sid)" : p.messageId
                if let idx = sessions[env.sid]?.items.lastIndex(where: { $0.id == msgId }) {
                    if case .assistantMessage(_, let thinking, _, _, _) = sessions[env.sid]?.items[idx].kind {
                        sessions[env.sid]?.items[idx].kind = .assistantMessage(
                            text: p.fullText,
                            thinking: p.thinkingSummary ?? thinking,
                            model: p.model ?? selectedModelId,
                            isStreaming: false,
                            durationMs: p.durationMs
                        )
                    }
                } else {
                    sessions[env.sid]?.items.append(
                        ChatTurnItem(
                            id: msgId,
                            timestamp: Date(),
                            kind: .assistantMessage(
                                text: p.fullText,
                                thinking: p.thinkingSummary ?? "",
                                model: p.model ?? selectedModelId,
                                isStreaming: false,
                                durationMs: p.durationMs
                            )
                        )
                    )
                }
                sessions[env.sid]?.summary.state = .idle
                sessions[env.sid]?.summary.lastLine = String(p.fullText.prefix(120))
                sessions[env.sid]?.summary.updatedAtMs = env.tsOrigin
            }

        case "tool.call.started":
            if let p = try? env.decodePayload(ToolCallStartedPayload.self) {
                ensureSession(env.sid)
                sessions[env.sid]?.summary.state = .runningTool
                sessions[env.sid]?.items.append(
                    ChatTurnItem(
                        id: "tool_\(p.callId)",
                        timestamp: Date(),
                        kind: .toolCall(callId: p.callId, toolName: p.toolName, title: p.title, summary: p.summary ?? "", output: "", success: nil, durationMs: nil)
                    )
                )
            }

        case "tool.call.output":
            if let p = try? env.decodePayload(ToolCallOutputPayload.self) {
                ensureSession(env.sid)
                let itemId = "tool_\(p.callId)"
                if let idx = sessions[env.sid]?.items.lastIndex(where: { $0.id == itemId }),
                   case .toolCall(let cid, let name, let title, let sum, let out, let ok, let dur) = sessions[env.sid]?.items[idx].kind {
                    sessions[env.sid]?.items[idx].kind = .toolCall(callId: cid, toolName: name, title: title, summary: sum, output: out + p.chunk, success: ok, durationMs: dur)
                }
            }

        case "tool.call.done":
            if let p = try? env.decodePayload(ToolCallDonePayload.self) {
                ensureSession(env.sid)
                let itemId = "tool_\(p.callId)"
                if let idx = sessions[env.sid]?.items.lastIndex(where: { $0.id == itemId }),
                   case .toolCall(let cid, let name, let title, let sum, let out, _, _) = sessions[env.sid]?.items[idx].kind {
                    let finalOut = out.isEmpty ? (p.outputPreview ?? p.errorMessage ?? "") : out
                    sessions[env.sid]?.items[idx].kind = .toolCall(callId: cid, toolName: name, title: title, summary: sum, output: finalOut, success: p.success, durationMs: p.durationMs)
                }
            }

        case "permission.requested":
            if var p = try? env.decodePayload(PermissionRequestedPayload.self) {
                p.sid = env.sid
                ensureSession(env.sid)
                if !pendingApprovals.contains(where: { $0.requestId == p.requestId }) {
                    pendingApprovals.insert(p, at: 0)
                }
                sessions[env.sid]?.summary.state = .waitingApproval
                sessions[env.sid]?.summary.pendingApprovals = UInt32(pendingApprovals.filter { $0.sid == env.sid }.count)
                PocketHaptics.warning()
            }

        case "permission.resolved":
            if let p = try? env.decodePayload(PermissionResolvedPayload.self) {
                pendingApprovals.removeAll { $0.requestId == p.requestId }
                ensureSession(env.sid)
                sessions[env.sid]?.summary.pendingApprovals = UInt32(pendingApprovals.filter { $0.sid == env.sid }.count)
            }

        case "diff.proposed":
            if let p = try? env.decodePayload(DiffProposedPayload.self) {
                ensureSession(env.sid)
                sessions[env.sid]?.diffs.removeAll { $0.diffId == p.diffId }
                sessions[env.sid]?.diffs.append(p)
                sessions[env.sid]?.items.append(ChatTurnItem(id: "diff_\(p.diffId)", timestamp: Date(), kind: .diffCard(p)))
            }

        case "file.changed":
            if let p = try? env.decodePayload(FileChangedPayload.self) {
                ensureSession(env.sid)
                sessions[env.sid]?.changedFiles.append(p)
            }

        case "terminal.data":
            if let p = try? env.decodePayload(TerminalDataPayload.self) {
                ensureSession(env.sid)
                sessions[env.sid]?.terminalId = p.terminalId
                let chunk = String(decoding: p.data, as: UTF8.self)
                sessions[env.sid]?.terminalOutput.append(chunk)
                if (sessions[env.sid]?.terminalOutput.count ?? 0) > 64_000 {
                    sessions[env.sid]?.terminalOutput = String(sessions[env.sid]!.terminalOutput.suffix(48_000))
                }
            }

        case "test.result":
            if let p = try? env.decodePayload(TestResultPayload.self) {
                ensureSession(env.sid)
                sessions[env.sid]?.items.append(ChatTurnItem(id: "test_\(p.runId)", timestamp: Date(), kind: .testCard(p)))
            }

        case "screenshot":
            if let p = try? env.decodePayload(ScreenshotPayload.self) {
                ensureSession(env.sid)
                sessions[env.sid]?.items.append(ChatTurnItem(id: "shot_\(p.screenshotId)", timestamp: Date(), kind: .screenshotCard(p)))
            }

        case "usage.updated":
            if let p = try? env.decodePayload(UsageUpdatedPayload.self) {
                ensureSession(env.sid)
                sessions[env.sid]?.usage = p
            }

        case "error":
            if let p = try? env.decodePayload(ErrorEventPayload.self) {
                ensureSession(env.sid)
                sessions[env.sid]?.summary.state = .error
                sessions[env.sid]?.items.append(ChatTurnItem(id: UUID().uuidString, timestamp: Date(), kind: .statusNotice("\(p.code): \(p.message)", isError: true)))
                lastBannerMessage = p.message
            }

        default:
            // D012: Ignore unknown future event types gracefully while keeping seq updated.
            break
        }

        syncLiveActivity()
    }

    private func ensureSession(_ sid: String) {
        guard !sid.isEmpty, sessions[sid] == nil else { return }
        let sum = SessionSummary(
            sid: sid,
            machineId: activeMachine?.machineId,
            workspaceId: workspaces.first?.id,
            workspaceName: workspaces.first?.name ?? "Workspace",
            title: "Cursor Session",
            model: selectedModelId,
            mode: selectedMode,
            state: .idle,
            lastLine: "",
            lastSeq: 0,
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            pendingApprovals: 0,
            adapter: "cursor-cli"
        )
        sessions[sid] = SessionDetailState(summary: sum)
    }

    private func syncLiveActivity() {
        let active = activeSession
        let state = active?.summary.state?.rawValue ?? "idle"
        liveActivities.sync(
            machineName: activeMachine?.machineName ?? (isDemoMode ? "Demo MacBook Pro" : "PocketIDE Bridge"),
            connected: telemetry.isConnected || isDemoMode,
            transportPath: isDemoMode ? "Demo Mode" : telemetry.path.rawValue,
            rttMs: isDemoMode ? 9 : telemetry.rttMs,
            activeSessionsCount: sessions.count,
            pendingApprovalsCount: pendingApprovals.count,
            sessionId: active?.summary.sid ?? "none",
            sessionTitle: active?.summary.title ?? "Ready",
            workspaceName: active?.summary.workspaceName ?? "Workspace",
            sessionState: state,
            statusDetail: active?.summary.lastLine ?? "Connected",
            activeTool: "",
            modelName: activeModel?.displayName ?? selectedModelId
        )
    }

    // MARK: - Interactive Demo Mode

    public func enableDemoMode() {
        isDemoMode = true
        telemetry = TransportTelemetry(
            path: .demo,
            isConnected: true,
            rttMs: 9,
            clockOffsetMs: 1,
            framesReceived: 42,
            framesSent: 11,
            coalescedChunks: 18,
            replayedEvents: 0
        )
        workspaces = [
            WorkspaceInfo(id: "ws_api", name: "pocketide-core", path: "~/Code/pocketide-core", gitBranch: "feat/parser-recovery", isDirty: true),
            WorkspaceInfo(id: "ws_web", name: "web-dashboard", path: "~/Code/web-dashboard", gitBranch: "main", isDirty: false),
        ]

        let diff = DiffProposedPayload(
            diffId: "diff_demo_1",
            filePath: "internal/parser/lexer.go",
            language: "go",
            changeKind: "modified",
            additions: 6,
            deletions: 2,
            unifiedDiff: "@@ -40,5 +40,9 @@ func (l *Lexer) Next() (Token, error) {\n-    if l.ch == 0 {\n-        panic(\"unexpected EOF\")\n+    if l.ch == 0 {\n+        return Token{Kind: EOF}, nil\n+    }\n+    if !isValidRune(l.ch) {\n+        return Token{}, fmt.Errorf(\"invalid token at line %d\", l.line)\n     }\n }",
            hunks: nil,
            turnId: "turn_1"
        )
        let testResult = TestResultPayload(
            runId: "run_1",
            command: "go test ./internal/parser/... -v",
            passed: 18,
            failed: 0,
            skipped: 1,
            durationMs: 312,
            cases: [
                TestCaseResultItem(name: "TestLexerEOFRecovery", suite: "parser", status: "passed", durationMs: 4),
                TestCaseResultItem(name: "TestLexerInvalidUTF8", suite: "parser", status: "passed", durationMs: 6),
            ]
        )

        let sid = "s_demo_1"
        let summary = SessionSummary(
            sid: sid,
            machineId: "demo-macbook",
            workspaceId: "ws_api",
            workspaceName: "pocketide-core",
            title: "Refactor parser error recovery",
            model: "composer-2.5",
            mode: .manualApprove,
            state: .waitingApproval,
            lastLine: "Waiting for approval: go test ./... -v",
            lastSeq: 12,
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            pendingApprovals: 2,
            adapter: "cursor-cli"
        )
        let sid2 = "s_demo_2"
        let summary2 = SessionSummary(
            sid: sid2,
            machineId: "demo-macbook",
            workspaceId: "ws_web",
            workspaceName: "web-dashboard",
            title: "Audit OAuth token refresh middleware",
            model: "sonnet-4",
            mode: .plan,
            state: .done,
            lastLine: "All 12 token rotation unit tests passed without regressions.",
            lastSeq: 8,
            updatedAtMs: Int64(Date().addingTimeInterval(-3600).timeIntervalSince1970 * 1000),
            pendingApprovals: 0,
            adapter: "claude-code"
        )
        sessions = [
            sid: SessionDetailState(
                summary: summary,
                subscriptionLevel: .live,
                items: [
                    ChatTurnItem(id: "u1", timestamp: Date().addingTimeInterval(-120), kind: .userPrompt("Replace the panic in internal/parser/lexer.go with structured error recovery and run the Go test suite.", attachmentsCount: 0)),
                    ChatTurnItem(id: "t0", timestamp: Date().addingTimeInterval(-105), kind: .toolCall(callId: "tc_0", toolName: "Read", title: "internal/parser/lexer.go", summary: "lines 35–68", output: "func (l *Lexer) Next() (Token, error) {\n    if l.ch == 0 {\n        panic(\"unexpected EOF\")\n    }\n}", success: true, durationMs: 38)),
                    ChatTurnItem(
                        id: "a1",
                        timestamp: Date().addingTimeInterval(-95),
                        kind: .assistantMessage(
                            text: "I inspected `internal/parser/lexer.go` and replaced the `panic(\"unexpected EOF\")` branch with a clean `EOF` token and formatted error on invalid runes.\n\n```go\nif l.ch == 0 {\n    return Token{Kind: EOF}, nil\n}\n```\n\nReady to run the full workspace test suite once you approve.",
                            thinking: "Checked callers of Lexer.Next() in parser.go; all callers already propagate error tuples. Returning Token{Kind: EOF}, nil avoids crash on truncated input.",
                            model: "composer-2.5",
                            isStreaming: false,
                            durationMs: 1840
                        )
                    ),
                    ChatTurnItem(id: "t1", timestamp: Date().addingTimeInterval(-90), kind: .toolCall(callId: "tc_1", toolName: "Edit", title: "internal/parser/lexer.go", summary: "+6 -2", output: "Updated internal/parser/lexer.go successfully", success: true, durationMs: 84)),
                    ChatTurnItem(id: "d1", timestamp: Date().addingTimeInterval(-88), kind: .diffCard(diff)),
                    ChatTurnItem(id: "tr1", timestamp: Date().addingTimeInterval(-70), kind: .testCard(testResult)),
                ],
                diffs: [diff],
                changedFiles: [FileChangedPayload(filePath: "internal/parser/lexer.go", changeKind: "modified", additions: 6, deletions: 2, turnId: "turn_1", sha256: nil)],
                terminalOutput: "$ go test ./internal/parser/...\nok  github.com/pocketide/core/internal/parser 0.312s\n$ ",
                usage: UsageUpdatedPayload(model: "composer-2.5", inputTokens: 14200, outputTokens: 1890, cacheReadTokens: 9400, contextTokensUsed: 16090, contextTokensLimit: 200000, estimatedCostUsd: 0.042, remainingBudgetUsd: 19.958)
            ),
            sid2: SessionDetailState(
                summary: summary2,
                subscriptionLevel: .summary,
                items: [
                    ChatTurnItem(id: "u2", timestamp: Date().addingTimeInterval(-3700), kind: .userPrompt("Audit our OAuth refresh middleware for concurrent 401 stampedes.", attachmentsCount: 0)),
                    ChatTurnItem(id: "a2", timestamp: Date().addingTimeInterval(-3620), kind: .assistantMessage(text: "Added single-flight promise coalescing to `refreshAccessToken()` so parallel 401 responses share one refresh call instead of revoking active tokens.", thinking: "Verified mutex locking order across interceptors.", model: "sonnet-4", isStreaming: false, durationMs: 2140)),
                ]
            )
        ]
        activeSessionId = sid
        pendingApprovals = [
            PermissionRequestedPayload(
                requestId: "perm_demo_1",
                callId: "tc_2",
                toolName: "shell",
                title: "Run full workspace Go tests",
                summary: "Runs `go test ./... -v` inside ~/Code/pocketide-core",
                riskLevel: .write,
                riskReason: "Executes workspace test binaries",
                command: "go test ./... -v",
                filePath: "internal/parser/lexer.go",
                diffPreview: diff.unifiedDiff,
                allowedScopes: [.once, .session, .folder, .always],
                expiresAtMs: nil,
                requiresBiometric: false,
                sid: sid
            ),
            PermissionRequestedPayload(
                requestId: "perm_demo_2",
                callId: "tc_3",
                toolName: "shell",
                title: "Clean stale build artifacts",
                summary: "Destructive recursive delete inside ./dist — requires Face ID and cannot be set to Always.",
                riskLevel: .destructive,
                riskReason: "Matches destructive command policy (rm -rf)",
                command: "rm -rf ./dist/old-cache",
                filePath: nil,
                diffPreview: nil,
                allowedScopes: [.once, .session],
                expiresAtMs: nil,
                requiresBiometric: true,
                sid: sid
            ),
        ]
        gitStatusJSON = "Branch: feat/parser-recovery\nM internal/parser/lexer.go (+6 / -2)"
        syncLiveActivity()
    }

    private func simulateDemoReply(sid: String, prompt: String, model: String) {
        sessions[sid]?.summary.state = .thinking
        let msgId = UUID().uuidString
        sessions[sid]?.items.append(
            ChatTurnItem(id: msgId, timestamp: Date(), kind: .assistantMessage(text: "", thinking: "Analyzing prompt in Demo Mode…", model: model, isStreaming: true, durationMs: nil))
        )
        let response = "Got it! Running with **\(model)** in **\(selectedMode.displayName)** mode for: _\(prompt)_\n\nPair your desktop running `pocketide-bridge` (Settings → Pair Computer) to execute this directly against your live Cursor CLI or custom model endpoints."
        Task {
            for word in response.split(separator: " ") {
                try? await Task.sleep(nanoseconds: 28_000_000)
                if let idx = sessions[sid]?.items.lastIndex(where: { $0.id == msgId }),
                   case .assistantMessage(let t, let th, let m, _, _) = sessions[sid]?.items[idx].kind {
                    sessions[sid]?.items[idx].kind = .assistantMessage(text: t + (t.isEmpty ? "" : " ") + word, thinking: th, model: m, isStreaming: true, durationMs: nil)
                }
            }
            if let idx = sessions[sid]?.items.lastIndex(where: { $0.id == msgId }),
               case .assistantMessage(let t, let th, let m, _, _) = sessions[sid]?.items[idx].kind {
                sessions[sid]?.items[idx].kind = .assistantMessage(text: t, thinking: th, model: m, isStreaming: false, durationMs: 640)
            }
            sessions[sid]?.summary.state = .idle
            sessions[sid]?.summary.lastLine = String(response.prefix(90))
            syncLiveActivity()
        }
    }

    // MARK: - Persistence & Helpers

    private func extractMentionedPaths(from text: String) -> [String]? {
        let parts = text.split(separator: " ").filter { $0.hasPrefix("@") && $0.count > 1 }.map { String($0.dropFirst()) }
        return parts.isEmpty ? nil : parts
    }

    private func loadPersistedState() {
        if let data = UserDefaults.standard.data(forKey: machinesKey),
           let decoded = try? JSONDecoder().decode([PairingMachine].self, from: data) {
            machines = decoded
        }
        if let rawPref = UserDefaults.standard.string(forKey: prefKey),
           let pref = TransportPreference(rawValue: rawPref) {
            transportPreference = pref
        }
        if UserDefaults.standard.object(forKey: faceIDKey) != nil {
            requireFaceIDForDestructive = UserDefaults.standard.bool(forKey: faceIDKey)
        }
    }

    private func persistMachines() {
        if let data = try? JSONEncoder().encode(machines) {
            UserDefaults.standard.set(data, forKey: machinesKey)
        }
    }

    private func persistSettings() {
        UserDefaults.standard.set(transportPreference.rawValue, forKey: prefKey)
        UserDefaults.standard.set(requireFaceIDForDestructive, forKey: faceIDKey)
    }

    public static let defaultBuiltinModels: [ModelInfo] = [
        ModelInfo(id: "auto", displayName: "Auto (Cursor Smart Router)", speedLabel: "Adaptive", contextWindow: 200_000, costLabel: "$", supportsReasoningEffort: false, provider: "cursor-builtin", providerLabel: "Cursor", endpoint: nil, isCustom: false, isPinned: true, isEnabled: true, supportedEfforts: nil, supportsVision: true, source: "builtin"),
        ModelInfo(id: "composer-2.5", displayName: "Composer 2.5", speedLabel: "Fast", contextWindow: 200_000, costLabel: "$$", supportsReasoningEffort: true, provider: "cursor-builtin", providerLabel: "Cursor", endpoint: nil, isCustom: false, isPinned: true, isEnabled: true, supportedEfforts: ["low", "medium", "high"], supportsVision: true, source: "builtin"),
        ModelInfo(id: "sonnet-4", displayName: "Claude Sonnet 4", speedLabel: "Balanced", contextWindow: 200_000, costLabel: "$$", supportsReasoningEffort: true, provider: "anthropic", providerLabel: "Anthropic", endpoint: nil, isCustom: false, isPinned: false, isEnabled: true, supportedEfforts: ["low", "medium", "high"], supportsVision: true, source: "builtin"),
        ModelInfo(id: "gpt-5-codex", displayName: "GPT-5 Codex", speedLabel: "Deep", contextWindow: 256_000, costLabel: "$$$", supportsReasoningEffort: true, provider: "openai", providerLabel: "OpenAI", endpoint: nil, isCustom: false, isPinned: false, isEnabled: true, supportedEfforts: ["minimal", "low", "medium", "high", "max"], supportsVision: true, source: "builtin"),
        ModelInfo(id: "gemini-2.5-pro", displayName: "Gemini 2.5 Pro", speedLabel: "1M Context", contextWindow: 1_000_000, costLabel: "$$", supportsReasoningEffort: true, provider: "gemini", providerLabel: "Google", endpoint: nil, isCustom: false, isPinned: false, isEnabled: true, supportedEfforts: ["low", "medium", "high"], supportsVision: true, source: "builtin"),
    ]
}
