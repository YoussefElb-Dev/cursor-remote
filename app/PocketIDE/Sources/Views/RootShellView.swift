import SwiftUI

struct RootShellView: View {
    @EnvironmentObject var store: PocketIDEStore
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDrawerOpen: Bool = false
    @State private var drawerDragOffset: CGFloat = 0
    @Namespace private var navNamespace
    @Namespace private var workspaceNamespace

    private let navItems: [(tab: AppTab, title: String, icon: String)] = [
        (.chat, "Chat", "bubble.left.and.text.bubble.right"),
        (.sessions, "Sessions", "square.stack"),
        (.approvals, "Approvals", "checkmark.shield"),
        (.workspace, "Workspace", "chevron.left.forwardslash.chevron.right")
    ]

    var body: some View {
        GeometryReader { geo in
            let drawerWidth = min(312, geo.size.width * 0.82)

            ZStack(alignment: .leading) {
                // Primary app canvas
                ZStack {
                    PocketTheme.canvas.ignoresSafeArea()

                    activeContentView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 6) {
                        floatingTopBar

                        if store.showDebugHUD {
                            debugHUDStrip
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        if let banner = store.lastBannerMessage {
                            bannerToast(banner)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if !store.isComposerFocused {
                        floatingLiquidGlassNavBar
                            .padding(.horizontal, 20)
                            .padding(.bottom, 6)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.30, dampingFraction: 0.86), value: store.isComposerFocused)
                .animation(.easeInOut(duration: 0.2), value: store.showDebugHUD)
                .animation(.easeInOut(duration: 0.2), value: store.lastBannerMessage)

                // Dimmed scrim when Claude slide-over sidebar is open
                if isDrawerOpen {
                    Color.black.opacity(colorScheme == .dark ? 0.55 : 0.24)
                        .ignoresSafeArea()
                        .onTapGesture {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                                isDrawerOpen = false
                            }
                        }
                        .transition(.opacity)
                }

                // Claude-style slide-over drawer
                SidebarDrawerView(isPresented: $isDrawerOpen)
                    .frame(width: drawerWidth)
                    .offset(x: isDrawerOpen ? min(0, drawerDragOffset) : -drawerWidth - 16)
                    .shadow(color: Color.black.opacity(isDrawerOpen ? 0.16 : 0), radius: 24, x: 6, y: 0)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                if value.translation.width < 0 {
                                    drawerDragOffset = value.translation.width
                                }
                            }
                            .onEnded { value in
                                if value.translation.width < -70 {
                                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                                        isDrawerOpen = false
                                    }
                                }
                                drawerDragOffset = 0
                            }
                    )
            }
        }
        .sheet(isPresented: $store.showPairingSheet) {
            PairingFlowView()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showModelPicker) {
            ModelCatalogSheet()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showNewSessionSheet) {
            NewSessionSheet()
                .environmentObject(store)
        }
    }

    // MARK: - Active Screen Switcher

    @ViewBuilder
    private var activeContentView: some View {
        switch store.selectedTab {
        case .chat:
            SessionStreamView()
        case .sessions:
            SessionsHomeView()
        case .approvals:
            ApprovalQueueView()
        case .workspace:
            WorkspaceToolsView()
        case .settings:
            SettingsAndSecurityView()
        }
    }

    // MARK: - Top Floating Apple Liquid Glass Header

    private var floatingTopBar: some View {
        HStack(spacing: 12) {
            // Floating Apple Liquid Glass circular burger button
            LiquidGlassIconButton(
                systemName: "line.3.horizontal",
                iconSize: 15,
                size: 40,
                badgeCount: store.selectedTab == .approvals ? 0 : store.pendingApprovals.count
            ) {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    isDrawerOpen.toggle()
                }
            }

            Spacer(minLength: 4)

            // Context-aware minimalist center header
            centerHeaderControl

            Spacer(minLength: 4)

            // Matching Liquid Glass contextual right button
            rightHeaderButton
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var centerHeaderControl: some View {
        switch store.selectedTab {
        case .chat:
            Button {
                PocketHaptics.light()
                store.showModelPicker = true
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6.5, height: 6.5)
                    Text(store.activeModel?.displayName ?? store.selectedModelId)
                        .font(PocketTheme.serif(15.5, weight: .medium))
                        .foregroundStyle(PocketTheme.textPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(PocketTheme.textTertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .liquidGlass(Capsule(), shadowRadius: 10)
            }
            .buttonStyle(LiquidGlassButtonStyle())

        case .workspace:
            workspaceGlassSwitcher

        case .sessions:
            headerTitleWithLatency("Sessions")

        case .approvals:
            headerTitleWithLatency("Approvals")

        case .settings:
            Text("Settings")
                .font(PocketTheme.serif(18, weight: .medium))
                .foregroundStyle(PocketTheme.textPrimary)
        }
    }

    private func headerTitleWithLatency(_ title: String) -> some View {
        Button {
            PocketHaptics.light()
            withAnimation(.easeInOut(duration: 0.2)) {
                store.showDebugHUD.toggle()
            }
        } label: {
            HStack(spacing: 7) {
                Text(title)
                    .font(PocketTheme.serif(17, weight: .medium))
                    .foregroundStyle(PocketTheme.textPrimary)
                HStack(spacing: 4) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 5.5, height: 5.5)
                    Text("\(store.telemetry.rttMs)ms")
                        .font(PocketTheme.mono(10.5, weight: .medium))
                        .foregroundStyle(PocketTheme.textSecondary)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(PocketTheme.surfaceElevated.opacity(0.8))
                .clipShape(Capsule())
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .liquidGlass(Capsule(), shadowRadius: 8)
        }
        .buttonStyle(LiquidGlassButtonStyle())
    }

    private var workspaceGlassSwitcher: some View {
        let titles = ["Diffs", "Terminal", "Files"]
        return HStack(spacing: 2) {
            ForEach(0..<titles.count, id: \.self) { idx in
                let isSelected = store.workspaceSection == idx
                Button {
                    PocketHaptics.light()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        store.workspaceSection = idx
                    }
                } label: {
                    Text(titles[idx])
                        .font(PocketTheme.sans(13, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? PocketTheme.textPrimary : PocketTheme.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(PocketTheme.surface)
                                    .shadow(color: Color.black.opacity(0.06), radius: 4, y: 1)
                                    .matchedGeometryEffect(id: "wsSegment", in: workspaceNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .liquidGlass(Capsule(), shadowRadius: 10)
    }

    @ViewBuilder
    private var rightHeaderButton: some View {
        switch store.selectedTab {
        case .chat:
            if store.activeSession?.summary.state?.isActive == true {
                LiquidGlassIconButton(systemName: "stop.fill", iconSize: 13, tint: PocketTheme.crimson) {
                    store.interruptActiveSession()
                }
            } else if store.activeSession != nil {
                LiquidGlassIconButton(systemName: "square.and.pencil", iconSize: 15) {
                    store.openFreshDraftChat()
                }
            } else {
                LiquidGlassIconButton(systemName: "qrcode.viewfinder", iconSize: 15) {
                    store.showPairingSheet = true
                }
            }

        case .sessions:
            LiquidGlassIconButton(systemName: "plus", iconSize: 16) {
                store.showNewSessionSheet = true
            }

        case .approvals:
            LiquidGlassIconButton(systemName: "qrcode.viewfinder", iconSize: 15) {
                store.showPairingSheet = true
            }

        case .workspace:
            LiquidGlassIconButton(systemName: "arrow.clockwise", iconSize: 14) {
                store.refreshGitStatus()
                store.requestSessionList()
            }

        case .settings:
            LiquidGlassIconButton(systemName: "qrcode.viewfinder", iconSize: 15) {
                store.showPairingSheet = true
            }
        }
    }

    // MARK: - Floating Apple Liquid Glass Bottom Navigator Bar

    private var floatingLiquidGlassNavBar: some View {
        HStack(spacing: 4) {
            ForEach(navItems, id: \.tab) { item in
                let isSelected = store.selectedTab == item.tab
                Button {
                    PocketHaptics.light()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.80)) {
                        store.selectedTab = item.tab
                    }
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: item.icon)
                                .font(.system(size: 16, weight: isSelected ? .semibold : .regular))
                                .symbolVariant(isSelected ? .fill : .none)
                            if item.tab == .approvals && store.pendingApprovals.count > 0 {
                                Text("\(store.pendingApprovals.count)")
                                    .font(PocketTheme.mono(9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(PocketTheme.accent)
                                    .clipShape(Capsule())
                                    .offset(x: 11, y: -5)
                            }
                        }
                        Text(item.title)
                            .font(PocketTheme.sans(10.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isSelected ? PocketTheme.textPrimary : PocketTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(colorScheme == .dark ? Color.white.opacity(0.13) : Color.white.opacity(0.86))
                                .overlay(
                                    Capsule()
                                        .stroke(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.95), lineWidth: 0.75)
                                )
                                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 6, y: 2)
                                .matchedGeometryEffect(id: "activeNavPill", in: navNamespace)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .liquidGlass(Capsule(), shadowRadius: 18)
    }

    // MARK: - Subtle Telemetry HUD & Toast

    private var debugHUDStrip: some View {
        HStack(spacing: 14) {
            hudMetric("PATH", store.telemetry.path.rawValue)
            hudMetric("RTT", "\(store.telemetry.rttMs)ms")
            hudMetric("OFFSET", "\(store.telemetry.clockOffsetMs)ms")
            hudMetric("RX/TX", "\(store.telemetry.framesReceived)/\(store.telemetry.framesSent)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .liquidGlass(Capsule(), shadowRadius: 8)
        .padding(.horizontal, 16)
    }

    private func hudMetric(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(PocketTheme.mono(9.5, weight: .medium))
                .foregroundStyle(PocketTheme.textTertiary)
            Text(value)
                .font(PocketTheme.mono(10.5, weight: .semibold))
                .foregroundStyle(PocketTheme.textPrimary)
        }
    }

    private func bannerToast(_ message: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(PocketTheme.accent)
                .frame(width: 6, height: 6)
            Text(message)
                .font(PocketTheme.sans(12.5))
                .foregroundStyle(PocketTheme.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                store.lastBannerMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(PocketTheme.textTertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .liquidGlass(RoundedRectangle(cornerRadius: 14, style: .continuous), shadowRadius: 8)
        .padding(.horizontal, 18)
    }

    private var statusColor: Color {
        if store.isDemoMode { return PocketTheme.emerald }
        if store.telemetry.isConnected {
            return store.telemetry.path == .directLAN ? PocketTheme.emerald : PocketTheme.accent
        }
        return PocketTheme.crimson
    }
}
