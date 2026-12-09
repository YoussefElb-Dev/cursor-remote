import SwiftUI

/// Claude iOS-inspired slide-over sidebar opened from the Apple Liquid Glass burger button.
struct SidebarDrawerView: View {
    @EnvironmentObject var store: PocketIDEStore
    @Binding var isPresented: Bool
    @State private var searchText: String = ""

    private var filteredSessions: [SessionSummary] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.sortedSessions }
        return store.sortedSessions.filter {
            ($0.title ?? "").lowercased().contains(q)
                || ($0.workspaceName ?? "").lowercased().contains(q)
                || ($0.model ?? "").lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand header
            HStack(spacing: 10) {
                EditorialStarburst(size: 20, color: PocketTheme.accent)
                Text("PocketIDE")
                    .font(PocketTheme.serif(20, weight: .medium))
                    .foregroundStyle(PocketTheme.textPrimary)
                Spacer()
                Button {
                    PocketHaptics.light()
                    store.openFreshDraftChat()
                    closeDrawer()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(PocketTheme.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(PocketTheme.surfaceElevated)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(PocketTheme.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            // Minimal search field
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PocketTheme.textTertiary)
                TextField("Search sessions", text: $searchText)
                    .font(PocketTheme.sans(14))
                    .foregroundStyle(PocketTheme.textPrimary)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(PocketTheme.textTertiary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(PocketTheme.surface)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(PocketTheme.border, lineWidth: 0.75))
            .padding(.horizontal, 18)
            .padding(.bottom, 14)

            // Active desktop bridge row
            Button {
                PocketHaptics.light()
                closeDrawer()
                store.showPairingSheet = true
            } label: {
                HStack(spacing: 10) {
                    Circle()
                        .fill(connectionDotColor)
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.activeMachine?.machineName ?? (store.isDemoMode ? "Demo MacBook Pro" : "Pair a Desktop"))
                            .font(PocketTheme.sans(13.5, weight: .medium))
                            .foregroundStyle(PocketTheme.textPrimary)
                            .lineLimit(1)
                        Text(bridgeSubtitle)
                            .font(PocketTheme.mono(11))
                            .foregroundStyle(PocketTheme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(PocketTheme.textSecondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(PocketTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(PocketTheme.border, lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18)
            .padding(.bottom, 16)

            // Sessions list
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Recent sessions")
                            .font(PocketTheme.sans(12, weight: .medium))
                            .foregroundStyle(PocketTheme.textTertiary)
                        Spacer()
                        Button("New") {
                            closeDrawer()
                            store.showNewSessionSheet = true
                        }
                        .font(PocketTheme.sans(12, weight: .medium))
                        .foregroundStyle(PocketTheme.accent)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)

                    if filteredSessions.isEmpty {
                        Text("No matching sessions")
                            .font(PocketTheme.sans(13.5))
                            .foregroundStyle(PocketTheme.textTertiary)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(filteredSessions) { summary in
                            let isActive = store.activeSessionId == summary.sid && store.selectedTab == .chat
                            Button {
                                PocketHaptics.light()
                                store.activeSessionId = summary.sid
                                store.selectedTab = .chat
                                closeDrawer()
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(statusDot(summary.state ?? .idle))
                                        .frame(width: 6.5, height: 6.5)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(summary.title ?? "Untitled session")
                                            .font(PocketTheme.sans(14, weight: isActive ? .semibold : .regular))
                                            .foregroundStyle(PocketTheme.textPrimary)
                                            .lineLimit(1)
                                        HStack(spacing: 5) {
                                            Text(summary.workspaceName ?? "Workspace")
                                            Text("·")
                                            Text(summary.model ?? "composer-2.5")
                                                .font(PocketTheme.mono(10.5))
                                        }
                                        .font(PocketTheme.sans(11.5))
                                        .foregroundStyle(PocketTheme.textTertiary)
                                        .lineLimit(1)
                                    }
                                    Spacer(minLength: 6)
                                    if (summary.pendingApprovals ?? 0) > 0 {
                                        Text("\(summary.pendingApprovals ?? 0)")
                                            .font(PocketTheme.mono(10.5, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6.5)
                                            .padding(.vertical, 2)
                                            .background(PocketTheme.accent)
                                            .clipShape(Capsule())
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(isActive ? PocketTheme.surfaceElevated : .clear)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 10)
                        }
                    }
                }
                .padding(.bottom, 16)
            }

            Divider()
                .overlay(PocketTheme.border)

            // Clean Claude-style footer links
            VStack(spacing: 2) {
                drawerFooterRow(
                    title: "Approvals",
                    icon: "checkmark.shield",
                    badge: store.pendingApprovals.count,
                    isSelected: store.selectedTab == .approvals
                ) {
                    store.selectedTab = .approvals
                    closeDrawer()
                }

                drawerFooterRow(
                    title: "Settings & Security",
                    icon: "slider.horizontal.3",
                    badge: 0,
                    isSelected: store.selectedTab == .settings
                ) {
                    store.selectedTab = .settings
                    closeDrawer()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .frame(maxHeight: .infinity)
        .background(PocketTheme.canvas.ignoresSafeArea())
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(PocketTheme.border)
                .frame(width: 0.8)
                .ignoresSafeArea()
        }
    }

    private func drawerFooterRow(
        title: String,
        icon: String,
        badge: Int,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PocketHaptics.light()
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(isSelected ? PocketTheme.accent : PocketTheme.textSecondary)
                    .frame(width: 22)
                Text(title)
                    .font(PocketTheme.sans(14.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(PocketTheme.textPrimary)
                Spacer()
                if badge > 0 {
                    Text("\(badge)")
                        .font(PocketTheme.mono(11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(PocketTheme.accent)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(isSelected ? PocketTheme.surfaceElevated : .clear)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func closeDrawer() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            isPresented = false
        }
    }

    private var connectionDotColor: Color {
        if store.isDemoMode { return PocketTheme.emerald }
        if store.telemetry.isConnected { return PocketTheme.emerald }
        return PocketTheme.crimson
    }

    private var bridgeSubtitle: String {
        if store.isDemoMode { return "Interactive Demo · 9 ms" }
        if store.telemetry.isConnected {
            return "\(store.telemetry.path.rawValue) · \(store.telemetry.rttMs) ms"
        }
        return "Tap to pair desktop bridge"
    }

    private func statusDot(_ state: SessionState) -> Color {
        switch state {
        case .thinking, .runningTool: return PocketTheme.accent
        case .waitingApproval: return PocketTheme.amber
        case .done, .idle: return PocketTheme.emerald
        case .error: return PocketTheme.crimson
        case .stopped, .waitingInput: return PocketTheme.textTertiary
        }
    }
}
