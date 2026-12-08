import Foundation
import ActivityKit
import WidgetKit

@MainActor
final class LiveActivityManager: ObservableObject {
    @Published var isLiveActivityRunning = false
    @Published var lastPushTokenHex: String?
    private var currentActivity: Activity<CursorRemoteActivityAttributes>?

    func sync(snapshot: LiveActivitySnapshot, allSnapshots: [LiveActivitySnapshot], hostName: String, isOnline: Bool) {
        SharedStateBridge.saveSnapshots(allSnapshots, hostName: hostName, isOnline: isOnline)
        WidgetCenter.shared.reloadAllTimelines()

        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let state = CursorRemoteActivityAttributes.ContentState(
            modelName: snapshot.modelName,
            status: snapshot.status,
            currentStep: snapshot.currentStep,
            progress: snapshot.progress,
            activeTasksCount: snapshot.activeTasksCount,
            pendingApprovalsCount: snapshot.pendingApprovalsCount,
            pendingRequestId: snapshot.pendingApproval?.requestId,
            pendingTitle: snapshot.pendingApproval?.title,
            pendingToolName: snapshot.pendingApproval?.toolName,
            pendingRiskLevel: snapshot.pendingApproval?.riskLevel,
            startedAt: ISO8601DateFormatter().date(from: snapshot.startedAt) ?? Date(),
            updatedAt: Date()
        )

        if let existing = currentActivity ?? Activity<CursorRemoteActivityAttributes>.activities.first {
            currentActivity = existing
            isLiveActivityRunning = true
            Task {
                await existing.update(ActivityContent(state: state, staleDate: nil))
            }
        } else {
            let attributes = CursorRemoteActivityAttributes(
                taskId: snapshot.taskId,
                sessionId: snapshot.sessionId,
                workspaceName: snapshot.workspaceName
            )
            do {
                let activity = try Activity<CursorRemoteActivityAttributes>.request(
                    attributes: attributes,
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: .token
                )
                currentActivity = activity
                isLiveActivityRunning = true
                Task {
                    for await tokenData in activity.pushTokenUpdates {
                        let hex = tokenData.map { String(format: "%02x", $0) }.joined()
                        await MainActor.run {
                            self.lastPushTokenHex = hex
                        }
                    }
                }
            } catch {
                // Retry without push token when running unsigned/sideloaded without push entitlement.
                if let fallback = try? Activity<CursorRemoteActivityAttributes>.request(
                    attributes: attributes,
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: nil
                ) {
                    currentActivity = fallback
                    isLiveActivityRunning = true
                }
            }
        }
    }

    func endAll() {
        Task {
            for activity in Activity<CursorRemoteActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            await MainActor.run {
                self.currentActivity = nil
                self.isLiveActivityRunning = false
            }
        }
    }
}
