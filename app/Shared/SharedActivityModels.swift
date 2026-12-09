import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

#if canImport(ActivityKit)
@available(iOS 16.1, *)
public struct PocketIDEActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var sessionState: String
        public var statusDetail: String
        public var activeTool: String
        public var pendingApprovals: Int
        public var modelName: String
        public var transportPath: String
        public var rttMs: Int
        public var updatedAt: Date

        public init(
            sessionState: String,
            statusDetail: String,
            activeTool: String = "",
            pendingApprovals: Int = 0,
            modelName: String = "Composer 2.5",
            transportPath: String = "LAN Direct",
            rttMs: Int = 12,
            updatedAt: Date = Date()
        ) {
            self.sessionState = sessionState
            self.statusDetail = statusDetail
            self.activeTool = activeTool
            self.pendingApprovals = pendingApprovals
            self.modelName = modelName
            self.transportPath = transportPath
            self.rttMs = rttMs
            self.updatedAt = updatedAt
        }
    }

    public var sessionId: String
    public var sessionTitle: String
    public var workspaceName: String
    public var machineName: String

    public init(sessionId: String, sessionTitle: String, workspaceName: String, machineName: String) {
        self.sessionId = sessionId
        self.sessionTitle = sessionTitle
        self.workspaceName = workspaceName
        self.machineName = machineName
    }
}
#endif

public struct PocketWidgetSnapshot: Codable, Equatable {
    public var machineName: String
    public var connected: Bool
    public var transportPath: String
    public var activeSessionsCount: Int
    public var pendingApprovalsCount: Int
    public var activeSessionTitle: String
    public var activeSessionState: String
    public var activeModel: String
    public var lastLine: String
    public var updatedAt: Date

    public static let placeholder = PocketWidgetSnapshot(
        machineName: "MacBook Pro",
        connected: true,
        transportPath: "LAN Direct",
        activeSessionsCount: 2,
        pendingApprovalsCount: 1,
        activeSessionTitle: "Refactor parser recovery",
        activeSessionState: "waiting_approval",
        activeModel: "Composer 2.5",
        lastLine: "Approve: go test ./... -v",
        updatedAt: Date()
    )
}

public enum PocketSharedStore {
    public static let appGroupID = "group.com.pocketide.shared"
    private static let snapshotKey = "pocketide.widget.snapshot.v1"
    private static let pendingShareKey = "pocketide.share.pendingPrompt.v1"
    private static let pendingIntentActionKey = "pocketide.intent.pendingAction.v1"

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    public static func saveSnapshot(_ snapshot: PocketWidgetSnapshot) {
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: snapshotKey)
        }
    }

    public static func loadSnapshot() -> PocketWidgetSnapshot {
        guard let data = defaults.data(forKey: snapshotKey),
              let snap = try? JSONDecoder().decode(PocketWidgetSnapshot.self, from: data) else {
            return .placeholder
        }
        return snap
    }

    public static func savePendingSharePrompt(_ text: String) {
        defaults.set(text, forKey: pendingShareKey)
    }

    public static func consumePendingSharePrompt() -> String? {
        let value = defaults.string(forKey: pendingShareKey)
        if value != nil {
            defaults.removeObject(forKey: pendingShareKey)
        }
        return value
    }

    public static func savePendingIntentAction(_ action: String) {
        defaults.set(action, forKey: pendingIntentActionKey)
    }

    public static func consumePendingIntentAction() -> String? {
        let value = defaults.string(forKey: pendingIntentActionKey)
        if value != nil {
            defaults.removeObject(forKey: pendingIntentActionKey)
        }
        return value
    }
}
