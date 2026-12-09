import AppIntents
import Foundation

@available(iOS 17.0, *)
public struct AskPocketIDEIntent: AppIntent {
    public static var title: LocalizedStringResource = "Send Prompt to PocketIDE"
    public static var description = IntentDescription("Queues a prompt to your active Cursor session via PocketIDE.")
    public static var openAppWhenRun: Bool = true

    @Parameter(title: "Prompt")
    public var prompt: String

    public init() {
        self.prompt = ""
    }

    public init(prompt: String) {
        self.prompt = prompt
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            PocketSharedStore.savePendingSharePrompt(trimmed)
        }
        return .result(dialog: "Sending prompt to PocketIDE.")
    }
}

@available(iOS 17.0, *)
public struct OpenApprovalsIntent: AppIntent {
    public static var title: LocalizedStringResource = "Open Pending Approvals"
    public static var description = IntentDescription("Opens PocketIDE directly to pending tool approvals.")
    public static var openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        PocketSharedStore.savePendingIntentAction("open_approvals")
        return .result(dialog: "Opening PocketIDE approvals.")
    }
}

@available(iOS 17.0, *)
public struct StopActiveSessionIntent: AppIntent {
    public static var title: LocalizedStringResource = "Stop Active Agent"
    public static var description = IntentDescription("Interrupts the currently running agent turn.")
    public static var openAppWhenRun: Bool = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        PocketSharedStore.savePendingIntentAction("stop_active_session")
        return .result(dialog: "Interrupting active session in PocketIDE.")
    }
}

@available(iOS 17.0, *)
public struct PocketIDEShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskPocketIDEIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Send coding prompt to \(.applicationName)"
            ],
            shortTitle: "Ask PocketIDE",
            systemImageName: "terminal"
        )
        AppShortcut(
            intent: OpenApprovalsIntent(),
            phrases: [
                "Show approvals in \(.applicationName)",
                "Check \(.applicationName) approvals"
            ],
            shortTitle: "Pending Approvals",
            systemImageName: "checkmark.shield"
        )
        AppShortcut(
            intent: StopActiveSessionIntent(),
            phrases: [
                "Stop agent in \(.applicationName)"
            ],
            shortTitle: "Stop Agent",
            systemImageName: "stop.circle"
        )
    }
}
