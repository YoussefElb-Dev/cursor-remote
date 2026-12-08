import SwiftUI

@main
struct CursorRemoteApp: App {
    @StateObject private var store = CursorRemoteStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootShellView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(store.accentColor)
                .onOpenURL { url in
                    store.handleDeepLink(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        store.syncExtensionsOnForeground()
                    } else if newPhase == .background && store.biometricLockEnabled {
                        store.isAppLocked = true
                    }
                }
        }
    }
}

struct RootShellView: View {
    @EnvironmentObject var store: CursorRemoteStore

    var body: some View {
        ZStack {
            TabView(selection: $store.selectedTab) {
                ChatView()
                    .tabItem {
                        Label(MainTab.chat.title, systemImage: MainTab.chat.icon)
                    }
                    .tag(MainTab.chat)

                WorkspaceView()
                    .tabItem {
                        Label(MainTab.workspace.title, systemImage: MainTab.workspace.icon)
                    }
                    .tag(MainTab.workspace)

                ActivityDashboardView()
                    .tabItem {
                        Label(MainTab.activity.title, systemImage: MainTab.activity.icon)
                    }
                    .badge(store.pendingPermissions.count)
                    .tag(MainTab.activity)

                SettingsView()
                    .tabItem {
                        Label(MainTab.settings.title, systemImage: MainTab.settings.icon)
                    }
                    .tag(MainTab.settings)
            }
            .toolbarBackground(OLEDTheme.pitchBlack, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)

            if let toast = store.toastMessage {
                VStack {
                    Text(toast)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(OLEDTheme.pitchBlack)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(store.accentColor)
                        .clipShape(Capsule())
                        .shadow(color: .black.opacity(0.6), radius: 12, y: 4)
                        .padding(.top, 12)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(50)
            }

            if store.isAppLocked {
                biometricLockOverlay
                    .zIndex(100)
            }
        }
        .sheet(isPresented: $store.showModelPicker) {
            ModelPickerSheet()
                .environmentObject(store)
        }
        .sheet(item: $store.activePermissionSheet) { request in
            PermissionSheetView(request: request)
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showPairingSheet) {
            PairingSheetView()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showCommandPalette) {
            CommandPaletteSheet()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showMcpAndRulesSheet) {
            McpAndRulesSheet()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showPaywall) {
            PaywallSheetView()
                .environmentObject(store)
        }
    }

    private var biometricLockOverlay: some View {
        ZStack {
            OLEDTheme.pitchBlack.ignoresSafeArea()
            VStack(spacing: 18) {
                Image("BrandMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                Text("Cursor Remote Locked")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(OLEDTheme.textPrimary)
                Button {
                    store.unlockAppWithBiometrics()
                } label: {
                    Label("Unlock with Face ID", systemImage: "faceid")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(OLEDTheme.pitchBlack)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 13)
                        .background(store.accentColor)
                        .clipShape(Capsule())
                }
            }
        }
    }
}
