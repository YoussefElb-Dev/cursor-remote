import AppIntents

struct CursorRemoteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: QuickVoicePromptIntent(),
            phrases: [
                "Dictate to \(.applicationName)",
                "Ask \(.applicationName) to code",
                "Start voice prompt in \(.applicationName)"
            ],
            shortTitle: "Dictate to Cursor",
            systemImageName: "waveform"
        )
    }
}
