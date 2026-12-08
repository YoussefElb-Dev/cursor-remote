import Foundation
import AppIntents
import ActivityKit
import WidgetKit

public struct ApprovePermissionIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Approve Cursor Permission"
    public static var description = IntentDescription("Approves a pending Cursor IDE tool or shell request from the Dynamic Island or Home Screen Widget.")

    @Parameter(title: "Request ID")
    public var requestId: String

    public init() {
        self.requestId = ""
    }

    public init(requestId: String) {
        self.requestId = requestId
    }

    public func perform() async throws -> some IntentResult {
        SharedStateBridge.enqueueAction(QueuedWidgetAction(action: "approve", targetId: requestId))
        await updateLiveActivities(requestId: requestId, approved: true)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }

    private func updateLiveActivities(requestId: String, approved: Bool) async {
        for activity in Activity<CursorRemoteActivityAttributes>.activities {
            var state = activity.content.state
            if state.pendingRequestId == requestId || requestId.isEmpty {
                state.pendingRequestId = nil
                state.pendingTitle = nil
                state.pendingToolName = nil
                state.pendingApprovalsCount = max(0, state.pendingApprovalsCount - 1)
                state.status = approved ? .runningTool : .cancelled
                state.currentStep = approved ? "Approved — continuing run" : "Denied from Live Activity"
                state.progress = approved ? 0.78 : 1.0
                state.updatedAt = Date()
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        }
    }
}

public struct DenyPermissionIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Deny Cursor Permission"
    public static var description = IntentDescription("Denies a pending Cursor IDE permission request immediately.")

    @Parameter(title: "Request ID")
    public var requestId: String

    public init() {
        self.requestId = ""
    }

    public init(requestId: String) {
        self.requestId = requestId
    }

    public func perform() async throws -> some IntentResult {
        SharedStateBridge.enqueueAction(QueuedWidgetAction(action: "deny", targetId: requestId))
        for activity in Activity<CursorRemoteActivityAttributes>.activities {
            var state = activity.content.state
            if state.pendingRequestId == requestId || requestId.isEmpty {
                state.pendingRequestId = nil
                state.pendingTitle = nil
                state.pendingToolName = nil
                state.pendingApprovalsCount = max(0, state.pendingApprovalsCount - 1)
                state.status = .cancelled
                state.currentStep = "Permission denied"
                state.progress = 1.0
                state.updatedAt = Date()
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

public struct AbortAgentIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Stop Cursor Agent"
    public static var description = IntentDescription("Stops an active Cursor agent run immediately.")

    @Parameter(title: "Session ID")
    public var sessionId: String

    public init() {
        self.sessionId = ""
    }

    public init(sessionId: String) {
        self.sessionId = sessionId
    }

    public func perform() async throws -> some IntentResult {
        SharedStateBridge.enqueueAction(QueuedWidgetAction(action: "abort", targetId: sessionId))
        for activity in Activity<CursorRemoteActivityAttributes>.activities {
            if activity.attributes.sessionId == sessionId || sessionId.isEmpty {
                var state = activity.content.state
                state.status = .cancelled
                state.currentStep = "Stopped remotely"
                state.progress = 1.0
                state.updatedAt = Date()
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

public struct QuickVoicePromptIntent: AppIntent {
    public static var title: LocalizedStringResource = "Dictate to Cursor"
    public static var description = IntentDescription("Opens Cursor Remote directly into hands-free voice dictation.")
    public static var openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult {
        SharedStateBridge.enqueueAction(QueuedWidgetAction(action: "openVoice", targetId: "composer"))
        return .result()
    }
}

// AppShortcutsProvider is registered exclusively in the main CursorRemote app target.
