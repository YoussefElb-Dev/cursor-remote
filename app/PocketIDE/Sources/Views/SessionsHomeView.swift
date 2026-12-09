import SwiftUI

struct SessionsHomeView: View {
    @EnvironmentObject var store: PocketIDEStore
    @State private var selectedFilter: SessionFilter = .all

    private enum SessionFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case needsInput = "Needs input"
        case active = "Active"
        var id: String { rawValue }
    }

    private var filteredSessions: [SessionSummary] {
        switch selectedFilter {
        case .all:
            return store.sortedSessions
        case .needsInput:
            return store.sortedSessions.filter { ($0.pendingApprovals ?? 0) > 0 || $0.state == .waitingApproval || $0.state == .waitingInput }
        case .active:
            return store.sortedSessions.filter { $0.state?.isActive == true }
        }
    }

    private func count(for filter: SessionFilter) -> Int {
        switch filter {
        case .all: return store.sortedSessions.count
        case .needsInput: return store.sortedSessions.filter { ($0.pendingApprovals ?? 0) > 0 || $0.state == .waitingApproval || $0.state == .waitingInput }.count
        case .active: return store.sortedSessions.filter { $0.state?.isActive == true }.count
        }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                filterPillsRow

                if !store.workspaces.isEmpty {
                    workspacesStrip
                }

                sessionsSection
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 104)
        }
        .background(PocketTheme.canvas)
    }

    // MARK: - Cowork-Style Compact Filter Pills

    private var filterPillsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SessionFilter.allCases) { filter in
                    let isSelected = selectedFilter == filter
                    let itemCount = count(for: filter)
                    Button {
                        PocketHaptics.light()
                        withAnimation(.easeInOut(duration: 0.18)) {
                            selectedFilter = filter
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(filter.rawValue)
                                .font(PocketTheme.sans(13, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? PocketTheme.textPrimary : PocketTheme.textSecondary)
                            Text("\(itemCount)")
                                .font(PocketTheme.mono(11, weight: .medium))
                                .foregroundStyle(isSelected ? PocketTheme.textSecondary : PocketTheme.textTertiary)
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(isSelected ? PocketTheme.surface : PocketTheme.surfaceElevated.opacity(0.65))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(isSelected ? PocketTheme.borderStrong : PocketTheme.border, lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Minimal Workspace Chips

    private var workspacesStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Workspaces")
                    .font(PocketTheme.sans(12.5, weight: .medium))
                    .foregroundStyle(PocketTheme.textTertiary)
                Spacer()
                Button("Refresh") {
                    PocketHaptics.light()
                    store.requestSessionList()
                }
                .font(PocketTheme.sans(12.5, weight: .medium))
                .foregroundStyle(PocketTheme.textSecondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(store.workspaces) { ws in
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(PocketTheme.textSecondary)
                            Text(ws.name)
                                .font(PocketTheme.sans(13, weight: .medium))
                                .foregroundStyle(PocketTheme.textPrimary)
                            if let branch = ws.gitBranch, !branch.isEmpty {
                                Text(branch)
                                    .font(PocketTheme.mono(11))
                                    .foregroundStyle(PocketTheme.textTertiary)
                            }
                            if ws.isDirty == true {
                                Circle()
                                    .fill(PocketTheme.amber)
                                    .frame(width: 5.5, height: 5.5)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(PocketTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(PocketTheme.border, lineWidth: 0.75)
                        )
                    }
                }
            }
        }
    }

    // MARK: - Clean Editorial Session Cards

    private var sessionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Today")
                .font(PocketTheme.sans(12.5, weight: .medium))
                .foregroundStyle(PocketTheme.textTertiary)

            if filteredSessions.isEmpty {
                VStack(spacing: 14) {
                    EditorialStarburst(size: 28, color: PocketTheme.accent)
                    Text("No sessions here yet")
                        .font(PocketTheme.serif(20, weight: .regular))
                        .foregroundStyle(PocketTheme.textPrimary)
                    Text("Start a coding session against your paired desktop workspace.")
                        .font(PocketTheme.sans(13.5))
                        .foregroundStyle(PocketTheme.textSecondary)
                        .multilineTextAlignment(.center)
                    Button {
                        store.showNewSessionSheet = true
                    } label: {
                        Text("New session")
                            .font(PocketTheme.sans(14, weight: .semibold))
                            .foregroundStyle(PocketTheme.inkButtonFg)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(PocketTheme.inkButtonBg)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
                .padding(28)
                .frame(maxWidth: .infinity)
                .paperCard(cornerRadius: 20)
            } else {
                ForEach(filteredSessions) { summary in
                    sessionCard(summary)
                }
            }
        }
    }

    private func sessionCard(_ summary: SessionSummary) -> some View {
        let isSelected = store.activeSessionId == summary.sid
        let subLevel = store.sessions[summary.sid]?.subscriptionLevel ?? .live
        let pendingCount = summary.pendingApprovals ?? 0
        let state = summary.state ?? .idle

        return VStack(alignment: .leading, spacing: 12) {
            Button {
                store.activeSessionId = summary.sid
                store.selectedTab = .chat
                PocketHaptics.light()
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    // Cowork-style compact soft-tinted status icon
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(colorForState(state).opacity(0.12))
                            .frame(width: 34, height: 34)
                        Image(systemName: iconForState(state))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(colorForState(state))
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(summary.title ?? "Cursor Session")
                                .font(PocketTheme.sans(15, weight: .medium))
                                .foregroundStyle(PocketTheme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(state.displayName)
                                .font(PocketTheme.sans(11.5))
                                .foregroundStyle(colorForState(state))
                        }

                        if let last = summary.lastLine, !last.isEmpty {
                            Text(last)
                                .font(PocketTheme.sans(13))
                                .foregroundStyle(PocketTheme.textSecondary)
                                .lineLimit(2)
                                .lineSpacing(2)
                        }

                        HStack(spacing: 6) {
                            Text(summary.workspaceName ?? "Workspace")
                            Text("·")
                            Text(summary.model ?? "composer-2.5")
                                .font(PocketTheme.mono(11))
                            if let adapter = summary.adapter, !adapter.isEmpty {
                                Text("·")
                                Text(adapter)
                                    .font(PocketTheme.mono(10.5))
                            }
                        }
                        .font(PocketTheme.sans(11.5))
                        .foregroundStyle(PocketTheme.textTertiary)
                        .padding(.top, 2)
                    }
                }
            }
            .buttonStyle(.plain)

            if pendingCount > 0 {
                Button {
                    PocketHaptics.light()
                    store.activeSessionId = summary.sid
                    store.selectedTab = .approvals
                } label: {
                    Text("Review \(pendingCount) approval\(pendingCount == 1 ? "" : "s")")
                        .font(PocketTheme.sans(13.5, weight: .medium))
                        .foregroundStyle(PocketTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(PocketTheme.canvas)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(PocketTheme.borderStrong, lineWidth: 0.8))
                }
                .buttonStyle(.plain)
            }

            // Subtle stream cadence toggle
            HStack(spacing: 6) {
                Text("Stream")
                    .font(PocketTheme.sans(11.5))
                    .foregroundStyle(PocketTheme.textTertiary)
                Spacer()
                ForEach(SubscriptionLevel.allCases, id: \.self) { level in
                    Button {
                        PocketHaptics.light()
                        store.setSubscriptionLevel(sid: summary.sid, level: level)
                    } label: {
                        Text(level.displayName)
                            .font(PocketTheme.sans(11.5, weight: subLevel == level ? .semibold : .regular))
                            .foregroundStyle(subLevel == level ? PocketTheme.textPrimary : PocketTheme.textTertiary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(subLevel == level ? PocketTheme.surfaceElevated : .clear)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .paperCard(cornerRadius: 20)
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(isSelected ? PocketTheme.accent.opacity(0.45) : .clear, lineWidth: 1.2)
        )
    }

    private func iconForState(_ state: SessionState) -> String {
        switch state {
        case .thinking, .runningTool: return "sparkles"
        case .waitingApproval: return "hand.raised"
        case .done, .idle: return "checkmark"
        case .error: return "exclamationmark.triangle"
        case .stopped, .waitingInput: return "pause"
        }
    }

    private func colorForState(_ state: SessionState) -> Color {
        switch state {
        case .thinking, .runningTool: return PocketTheme.accent
        case .waitingApproval: return PocketTheme.amber
        case .done, .idle: return PocketTheme.emerald
        case .error: return PocketTheme.crimson
        case .stopped, .waitingInput: return PocketTheme.textSecondary
        }
    }
}

// MARK: - Editorial New Session Sheet

struct NewSessionSheet: View {
    @EnvironmentObject var store: PocketIDEStore
    @Environment(\.dismiss) private var dismiss

    @State private var workspaceId: String = ""
    @State private var prompt: String = ""
    @State private var mode: AgentMode = .manualApprove
    @State private var createWorktree: Bool = false
    @State private var branch: String = ""
    @State private var customInstructions: String = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Workspace & Worktree Card
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Workspace")
                            .font(PocketTheme.sans(12, weight: .medium))
                            .foregroundStyle(PocketTheme.textTertiary)

                        Picker("Repository", selection: $workspaceId) {
                            ForEach(store.workspaces) { ws in
                                Text(ws.name).tag(ws.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(PocketTheme.textPrimary)

                        Divider().overlay(PocketTheme.border)

                        Toggle("Isolate in Git worktree", isOn: $createWorktree)
                            .font(PocketTheme.sans(14.5))
                            .tint(PocketTheme.accent)

                        if createWorktree {
                            TextField("Branch name (e.g. feat/mobile-fix)", text: $branch)
                                .font(PocketTheme.mono(13))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(12)
                                .background(PocketTheme.surfaceElevated)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                    .padding(16)
                    .paperCard(cornerRadius: 20)

                    // Agent & Model Card
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Model & mode")
                            .font(PocketTheme.sans(12, weight: .medium))
                            .foregroundStyle(PocketTheme.textTertiary)

                        Button {
                            store.showModelPicker = true
                        } label: {
                            HStack {
                                Text("Model")
                                    .font(PocketTheme.sans(14.5))
                                    .foregroundStyle(PocketTheme.textPrimary)
                                Spacer()
                                Text(store.activeModel?.displayName ?? store.selectedModelId)
                                    .font(PocketTheme.sans(14, weight: .medium))
                                    .foregroundStyle(PocketTheme.accent)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(PocketTheme.textTertiary)
                            }
                        }
                        .buttonStyle(.plain)

                        Divider().overlay(PocketTheme.border)

                        Picker("Execution Mode", selection: $mode) {
                            ForEach(AgentMode.allCases) { m in
                                Text(m.displayName).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(16)
                    .paperCard(cornerRadius: 20)

                    // Initial Prompt Card
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Initial prompt")
                            .font(PocketTheme.sans(12, weight: .medium))
                            .foregroundStyle(PocketTheme.textTertiary)

                        TextEditor(text: $prompt)
                            .font(PocketTheme.sans(15))
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 110)
                            .padding(10)
                            .background(PocketTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                        TextField("Optional instructions", text: $customInstructions)
                            .font(PocketTheme.sans(14))
                            .padding(12)
                            .background(PocketTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .padding(16)
                    .paperCard(cornerRadius: 20)
                }
                .padding(20)
            }
            .background(PocketTheme.canvas)
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(PocketTheme.textSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Launch") {
                        let ws = workspaceId.isEmpty ? (store.workspaces.first?.id ?? "ws_1") : workspaceId
                        store.startSession(
                            workspaceId: ws,
                            prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                            model: store.selectedModelId,
                            mode: mode,
                            reasoningEffort: store.selectedReasoningEffort,
                            createWorktree: createWorktree,
                            branch: branch,
                            customInstructions: customInstructions
                        )
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(PocketTheme.accent)
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                workspaceId = store.workspaces.first?.id ?? "ws_1"
                mode = store.selectedMode
            }
        }
    }
}
