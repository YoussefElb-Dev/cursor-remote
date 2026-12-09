import AVFoundation
import Foundation
import LocalAuthentication
import Speech
import WidgetKit
#if canImport(ActivityKit)
import ActivityKit
#endif

// MARK: - Face ID / Touch ID Biometric Guard

public enum BiometricGuard {
    public static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
            ? .deviceOwnerAuthenticationWithBiometrics
            : .deviceOwnerAuthentication
        guard context.canEvaluatePolicy(policy, error: &error) else {
            return true
        }
        do {
            return try await context.evaluatePolicy(policy, localizedReason: reason)
        } catch {
            return false
        }
    }
}

// MARK: - On-Device Voice Prompt Dictation

@MainActor
public final class VoicePromptRecorder: ObservableObject {
    @Published public private(set) var isRecording = false
    @Published public private(set) var transcript = ""
    @Published public private(set) var errorMessage: String?

    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    public init() {}

    public func toggle() {
        if isRecording {
            stop()
        } else {
            start()
        }
    }

    public func start() {
        errorMessage = nil
        transcript = ""
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else {
                    self.errorMessage = "Speech recognition permission required."
                    return
                }
                self.beginAudioCapture()
            }
        }
    }

    private func beginAudioCapture() {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            errorMessage = "Speech recognizer unavailable."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            self.request = req

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                req.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
            isRecording = true

            task = recognizer.recognitionTask(with: req) { [weak self] result, err in
                Task { @MainActor in
                    if let result {
                        self?.transcript = result.bestTranscription.formattedString
                    }
                    if err != nil || result?.isFinal == true {
                        self?.stop()
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            stop()
        }
    }

    public func stop() {
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        isRecording = false
    }
}

// MARK: - Live Activities & Widget Snapshot Coordinator

@MainActor
public final class LiveActivityCoordinator {
    #if canImport(ActivityKit)
    private var activeActivity: Activity<PocketIDEActivityAttributes>?
    #endif

    public init() {}

    public func sync(
        machineName: String,
        connected: Bool,
        transportPath: String,
        rttMs: Int,
        activeSessionsCount: Int,
        pendingApprovalsCount: Int,
        sessionId: String,
        sessionTitle: String,
        workspaceName: String,
        sessionState: String,
        statusDetail: String,
        activeTool: String,
        modelName: String
    ) {
        let snapshot = PocketWidgetSnapshot(
            machineName: machineName,
            connected: connected,
            transportPath: transportPath,
            activeSessionsCount: activeSessionsCount,
            pendingApprovalsCount: pendingApprovalsCount,
            activeSessionTitle: sessionTitle,
            activeSessionState: sessionState,
            activeModel: modelName,
            lastLine: statusDetail,
            updatedAt: Date()
        )
        PocketSharedStore.saveSnapshot(snapshot)
        WidgetCenter.shared.reloadAllTimelines()

        #if canImport(ActivityKit)
        if #available(iOS 16.2, *) {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let state = PocketIDEActivityAttributes.ContentState(
                sessionState: sessionState,
                statusDetail: statusDetail,
                activeTool: activeTool,
                pendingApprovals: pendingApprovalsCount,
                modelName: modelName,
                transportPath: transportPath,
                rttMs: rttMs,
                updatedAt: Date()
            )
            let isLive = sessionState == "thinking" || sessionState == "running_tool" || sessionState == "waiting_approval"
            if isLive {
                if let activity = activeActivity {
                    Task {
                        await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(300)))
                    }
                } else {
                    let attrs = PocketIDEActivityAttributes(
                        sessionId: sessionId,
                        sessionTitle: sessionTitle,
                        workspaceName: workspaceName,
                        machineName: machineName
                    )
                    activeActivity = try? Activity.request(
                        attributes: attrs,
                        content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(300)),
                        pushType: nil
                    )
                }
            } else if let activity = activeActivity {
                Task {
                    await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(.now + 15))
                }
                activeActivity = nil
            }
        }
        #endif
    }
}
