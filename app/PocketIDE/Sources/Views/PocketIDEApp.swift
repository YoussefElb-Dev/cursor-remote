import SwiftUI

@main
struct PocketIDEApp: App {
    @StateObject private var store = PocketIDEStore()
    @AppStorage("pocketide.appearance") private var appearanceRaw: String = AppAppearanceMode.light.rawValue
    @Environment(\.scenePhase) private var scenePhase

    private var resolvedScheme: ColorScheme? {
        (AppAppearanceMode(rawValue: appearanceRaw) ?? .light).colorScheme
    }

    var body: some Scene {
        WindowGroup {
            RootShellView()
                .environmentObject(store)
                .preferredColorScheme(resolvedScheme)
                .tint(PocketTheme.accent)
                .onOpenURL { url in
                    store.handleIncomingURL(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        store.consumeSharedHandoffs()
                    }
                }
        }
    }
}
