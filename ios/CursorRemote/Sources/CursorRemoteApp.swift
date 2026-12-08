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
                    }
                }
        }
    }
}

struct RootShellView: View {
    @EnvironmentObject var store: CursorRemoteStore
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let drawerWidth = min(318, geo.size.width * 0.84)
            let openProgress: CGFloat = {
                if store.isSidebarOpen {
                    return max(0, min(1, 1 + dragOffset / drawerWidth))
                } else {
                    return max(0, min(1, dragOffset / drawerWidth))
                }
            }()

            ZStack(alignment: .leading) {
                ChatView()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .offset(x: openProgress * (drawerWidth * 0.24))
                    .disabled(store.isSidebarOpen)

                if openProgress > 0.005 {
                    Color.black
                        .opacity(0.62 * openProgress)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                store.isSidebarOpen = false
                            }
                        }
                }

                SidebarDrawerView()
                    .frame(width: drawerWidth)
                    .offset(x: -drawerWidth + (openProgress * drawerWidth))
                    .shadow(color: Color.black.opacity(0.55 * openProgress), radius: 24, x: 8, y: 0)

                if let toast = store.toastMessage {
                    VStack {
                        HStack(spacing: 8) {
                            Circle()
                                .fill(store.accentColor)
                                .frame(width: 7, height: 7)
                            Text(toast)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(OLEDTheme.textPrimary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .oledGlass(cornerRadius: 22, strokeColor: store.accentColor.opacity(0.35))
                        .padding(.top, 58)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(50)
                }

                if store.isAppLocked {
                    BiometricLockOverlay()
                        .zIndex(100)
                }
            }
            .background(OLEDTheme.pitchBlack.ignoresSafeArea())
            .simultaneousGesture(
                DragGesture(minimumDistance: 16, coordinateSpace: .local)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) * 1.15 else { return }
                        if !store.isSidebarOpen {
                            if value.startLocation.x < 44 && value.translation.width > 0 {
                                dragOffset = min(drawerWidth, value.translation.width)
                            }
                        } else if value.translation.width < 0 {
                            dragOffset = max(-drawerWidth, value.translation.width)
                        }
                    }
                    .onEnded { value in
                        let threshold = drawerWidth * 0.28
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                            if !store.isSidebarOpen {
                                if dragOffset > threshold || value.predictedEndTranslation.width > drawerWidth * 0.55 {
                                    store.isSidebarOpen = true
                                    store.haptic(.light)
                                }
                            } else {
                                if -dragOffset > threshold || -value.predictedEndTranslation.width > drawerWidth * 0.55 {
                                    store.isSidebarOpen = false
                                }
                            }
                            dragOffset = 0
                        }
                    }
            )
        }
        .animation(.easeInOut(duration: 0.2), value: store.toastMessage)
        .sheet(isPresented: $store.showModelPicker) {
            ModelPickerSheet()
                .environmentObject(store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(OLEDTheme.surface)
        }
        .sheet(item: $store.activePermissionSheet) { req in
            PermissionSheetView(request: req)
                .environmentObject(store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(OLEDTheme.pitchBlack)
        }
        .sheet(isPresented: $store.showWorkspaceSheet) {
            WorkspaceView()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showLiveControlSheet) {
            ActivityDashboardView()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showSettingsSheet) {
            SettingsView()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showPairingSheet) {
            PairingSheetView()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showCommandPalette) {
            CommandPaletteSheet()
                .environmentObject(store)
                .presentationDetents([.medium, .large])
                .presentationBackground(OLEDTheme.pitchBlack)
        }
        .sheet(isPresented: $store.showMcpSheet) {
            McpAndRulesSheet()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showPaywall) {
            PaywallSheetView()
                .environmentObject(store)
        }
    }
}

struct BiometricLockOverlay: View {
    @EnvironmentObject var store: CursorRemoteStore

    var body: some View {
        ZStack {
            OLEDTheme.pitchBlack.ignoresSafeArea()
            VStack(spacing: 22) {
                Image("BrandMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                Text("Cursor Remote Locked")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(OLEDTheme.textPrimary)
                Text("Authenticate with Face ID or passcode to resume remote IDE control.")
                    .font(.system(size: 14))
                    .foregroundStyle(OLEDTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                Button {
                    store.unlockAppWithBiometrics()
                } label: {
                    Label("Unlock with Face ID", systemImage: "faceid")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(OLEDTheme.pitchBlack)
                        .padding(.horizontal, 26)
                        .padding(.vertical, 14)
                        .background(store.accentColor)
                        .clipShape(Capsule())
                }
            }
        }
    }
}
