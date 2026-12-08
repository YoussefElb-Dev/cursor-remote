import SwiftUI

struct SidebarDrawerView: View {
    @EnvironmentObject var store: CursorRemoteStore
    @State private var renamingSession: ChatSession? = nil
    @State private var renameDraft: String = ""

    var body: some View {
        VStack(spacing: 0) {
            topSearchBar
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 10)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    quickNavSection
                    workspaceFilterStrip
                    chatHistorySections
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 20)
            }

            Divider().overlay(OLEDTheme.subtleStroke)
            bottomAccountFooter
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
        }
        .background(OLEDTheme.sidebarBg.ignoresSafeArea())
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(OLEDTheme.subtleStroke)
                .frame(width: 0.75)
                .ignoresSafeArea()
        }
        .alert("Rename Chat", isPresented: Binding(
            get: { renamingSession != nil },
            set: { if !$0 { renamingSession = nil } }
        )) {
            TextField("Chat title", text: $renameDraft)
            Button("Cancel", role: .cancel) { renamingSession = nil }
            Button("Save") {
                if let sess = renamingSession {
                    store.renameSession(sess.id, to: renameDraft)
                }
                renamingSession = nil
            }
        } message: {
            Text("Enter a new title for this conversation.")
        }
    }

    private var topSearchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(OLEDTheme.textSecondary)
                TextField("Search chats", text: $store.sidebarSearchText)
                    .font(.system(size: 15))
                    .foregroundStyle(OLEDTheme.textPrimary)
                    .autocorrectionDisabled()
                if !store.sidebarSearchText.isEmpty {
                    Button {
                        store.sidebarSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(OLEDTheme.textMuted)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(OLEDTheme.surfaceElevated)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(OLEDTheme.subtleStroke, lineWidth: 0.8))

            Button {
                store.createNewSession(closeSidebar: true)
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(OLEDTheme.textPrimary)
                    .frame(width: 38, height: 38)
                    .background(OLEDTheme.surfaceElevated)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(OLEDTheme.subtleStroke, lineWidth: 0.8))
            }
        }
    }

    private var quickNavSection: some View {
        VStack(spacing: 2) {
            sidebarActionRow(
                icon: "square.and.pencil",
                iconColor: OLEDTheme.textPrimary,
                title: "New Chat",
                badge: nil
            ) {
                store.createNewSession(closeSidebar: true)
            }

            sidebarActionRow(
                icon: "folder",
                iconColor: store.accentColor,
                title: "Workspace Explorer",
                subtitle: store.activeWorkspace?.name,
                badge: (store.activeWorkspace?.gitDirtyCount ?? 0) > 0 ? "\(store.activeWorkspace?.gitDirtyCount ?? 0)" : nil,
                badgeColor: OLEDTheme.surfaceElevated
            ) {
                closeDrawerThen { store.showWorkspaceSheet = true }
            }

            sidebarActionRow(
                icon: "waveform.path.ecg",
                iconColor: store.pendingPermissions.isEmpty ? OLEDTheme.glacialIce : OLEDTheme.signalAmber,
                title: "Live Mission Control",
                subtitle: store.pendingPermissions.isEmpty ? "Dynamic Island & Widgets" : "\(store.pendingPermissions.count) approval waiting",
                badge: store.pendingPermissions.isEmpty ? (store.activeTasksTotal > 0 ? "\(store.activeTasksTotal)" : nil) : "\(store.pendingPermissions.count)",
                badgeColor: store.pendingPermissions.isEmpty ? store.accentColor.opacity(0.2) : OLEDTheme.signalAmber
            ) {
                closeDrawerThen { store.showLiveControlSheet = true }
            }

            sidebarActionRow(
                icon: "cpu",
                iconColor: OLEDTheme.geminiSapphire,
                title: "Models & Endpoints",
                subtitle: store.selectedModel?.displayName,
                badge: "\(store.models.count)",
                badgeColor: OLEDTheme.surfaceElevated
            ) {
                closeDrawerThen { store.showModelPicker = true }
            }
        }
    }

    private var workspaceFilterStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PROJECTS")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(OLEDTheme.textMuted)
                .padding(.horizontal, 8)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    workspaceChip(title: "All", isSelected: store.sidebarWorkspaceFilterId == nil) {
                        store.sidebarWorkspaceFilterId = nil
                    }
                    ForEach(store.workspaces) { ws in
                        workspaceChip(title: ws.name, isSelected: store.sidebarWorkspaceFilterId == ws.id) {
                            store.sidebarWorkspaceFilterId = ws.id
                            store.activeWorkspaceId = ws.id
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private func workspaceChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? OLEDTheme.pitchBlack : OLEDTheme.textSecondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(isSelected ? OLEDTheme.textPrimary : OLEDTheme.surfaceElevated)
                .clipShape(Capsule())
        }
    }

    private var chatHistorySections: some View {
        let sections = store.groupedSessions(
            searchQuery: store.sidebarSearchText,
            workspaceFilterId: store.sidebarWorkspaceFilterId
        )
        return VStack(alignment: .leading, spacing: 16) {
            if sections.isEmpty {
                VStack(spacing: 8) {
                    Text("No matching chats")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(OLEDTheme.textSecondary)
                    Button("Start a new chat") {
                        store.sidebarSearchText = ""
                        store.createNewSession(closeSidebar: true)
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(store.accentColor)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(section.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(OLEDTheme.textMuted)
                            .padding(.horizontal, 10)
                            .padding(.bottom, 2)

                        ForEach(section.sessions) { session in
                            chatRow(session)
                        }
                    }
                }
            }
        }
    }

    private func chatRow(_ session: ChatSession) -> some View {
        let isSelected = session.id == store.activeSessionId
        let isRunning = session.status == .thinking || session.status == .streaming || session.status == .runningTool
        let needsApproval = session.status == .awaitingApproval

        return Button {
            store.selectSession(session, closeSidebar: true)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if session.isPinned == true {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(store.accentColor)
                        }
                        Text(session.title)
                            .font(.system(size: 14.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        Text(store.modelDisplayName(for: session.modelId))
                            .font(.system(size: 11))
                            .foregroundStyle(OLEDTheme.textMuted)
                            .lineLimit(1)
                        if !session.messages.isEmpty {
                            Text("· \(session.messages.count) msgs")
                                .font(.system(size: 11))
                                .foregroundStyle(OLEDTheme.textMuted.opacity(0.8))
                        }
                    }
                }
                Spacer(minLength: 4)

                if needsApproval {
                    Circle()
                        .fill(OLEDTheme.signalAmber)
                        .frame(width: 7, height: 7)
                } else if isRunning {
                    Circle()
                        .fill(store.accentColor)
                        .frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(isSelected ? OLEDTheme.userBubble : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                renamingSession = session
                renameDraft = session.title
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button {
                store.togglePinSession(session.id)
            } label: {
                Label(session.isPinned == true ? "Unpin" : "Pin Chat", systemImage: session.isPinned == true ? "pin.slash" : "pin")
            }
            Button {
                store.duplicateSession(session.id)
            } label: {
                Label("Branch / Duplicate", systemImage: "arrow.triangle.branch")
            }
            Divider()
            Button(role: .destructive) {
                store.deleteSession(session.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func sidebarActionRow(
        icon: String,
        iconColor: Color,
        title: String,
        subtitle: String? = nil,
        badge: String?,
        badgeColor: Color = OLEDTheme.surfaceElevated,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(OLEDTheme.textPrimary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(OLEDTheme.textMuted)
                            .lineLimit(1)
                    }
                }

                Spacer()

                if let badge {
                    Text(badge)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(badgeColor == OLEDTheme.signalAmber ? OLEDTheme.pitchBlack : OLEDTheme.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(badgeColor)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var bottomAccountFooter: some View {
        HStack(spacing: 10) {
            Button {
                closeDrawerThen { store.showSettingsSheet = true }
            } label: {
                HStack(spacing: 10) {
                    Image("BrandMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 34, height: 34)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(OLEDTheme.glassStroke, lineWidth: 0.8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.activeHost.hostName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            Circle()
                                .fill(store.isDemoMode ? OLEDTheme.signalAmber : store.accentColor)
                                .frame(width: 6, height: 6)
                            Text(store.isDemoMode ? "Sandbox Mode" : "\(store.connection.route.label) · \(store.connection.latencyMs)ms")
                                .font(.system(size: 11.5))
                                .foregroundStyle(OLEDTheme.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                closeDrawerThen { store.showPairingSheet = true }
            } label: {
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(store.accentColor)
                    .frame(width: 34, height: 34)
                    .background(OLEDTheme.surfaceElevated)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(OLEDTheme.subtleStroke, lineWidth: 0.8))
            }
        }
    }

    private func closeDrawerThen(_ action: @escaping () -> Void) {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.86)) {
            store.isSidebarOpen = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            action()
        }
    }
}
