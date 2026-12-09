import PhotosUI
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct SessionStreamView: View {
    @EnvironmentObject var store: PocketIDEStore
    @StateObject private var voiceRecorder = VoicePromptRecorder()
    @FocusState private var composerFocused: Bool
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var pendingAttachments: [WireAttachment] = []
    @State private var expandedThinkingIds: Set<String> = []
    @State private var expandedToolIds: Set<String> = []

    private var activeApprovals: [PermissionRequestedPayload] {
        guard let sid = store.activeSessionId else { return [] }
        return store.pendingApprovals.filter { $0.sid == nil || $0.sid == sid }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    if let session = store.activeSession, !session.items.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            sessionMetaHeader(session)

                            ForEach(session.items) { item in
                                turnItemView(item)
                                    .id(item.id)
                            }

                            if let firstPending = activeApprovals.first {
                                InlineApprovalCard(request: firstPending)
                                    .id("inline_approval_\(firstPending.requestId)")
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                        .padding(.bottom, 20)
                    } else {
                        emptyHeroCanvas
                            .padding(.horizontal, 24)
                            .padding(.top, 56)
                            .padding(.bottom, 24)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: store.activeSession?.items.count ?? 0) { _, _ in
                    if let lastId = store.activeSession?.items.last?.id {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(lastId, anchor: .bottom)
                        }
                    }
                }
            }

            claudeFloatingComposer
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, store.isComposerFocused ? 10 : 78)
        }
        .background(PocketTheme.canvas)
        .onChange(of: composerFocused) { _, focused in
            store.isComposerFocused = focused
        }
        .onDisappear {
            if store.isComposerFocused {
                store.isComposerFocused = false
            }
        }
        .onChange(of: voiceRecorder.transcript) { _, newValue in
            if !newValue.isEmpty {
                store.draftPromptText = newValue
            }
        }
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let att = WireAttachment(
                        id: UUID().uuidString,
                        name: "screenshot.jpg",
                        mimeType: "image/jpeg",
                        sizeBytes: UInt64(data.count),
                        data: data,
                        workspacePath: nil
                    )
                    pendingAttachments.append(att)
                }
                selectedPhotoItem = nil
            }
        }
    }

    // MARK: - Subtle Active Session Header

    private func sessionMetaHeader(_ session: SessionDetailState) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.summary.title ?? "Coding session")
                    .font(PocketTheme.sans(13.5, weight: .medium))
                    .foregroundStyle(PocketTheme.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(session.summary.workspaceName ?? "Workspace")
                    if let usage = session.usage {
                        let pct = usage.contextTokensLimit > 0 ? Int((Double(usage.contextTokensUsed) / Double(usage.contextTokensLimit)) * 100) : 0
                        Text("·")
                        Text("\(pct)% ctx")
                            .font(PocketTheme.mono(10.5))
                        Text("·")
                        Text(String(format: "$%.3f", usage.estimatedCostUsd))
                            .font(PocketTheme.mono(10.5))
                    }
                }
                .font(PocketTheme.sans(11.5))
                .foregroundStyle(PocketTheme.textTertiary)
            }
            Spacer()
            if !session.diffs.isEmpty {
                Button {
                    PocketHaptics.light()
                    store.workspaceSection = 0
                    store.selectedTab = .workspace
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 10.5))
                        Text("\(session.diffs.count) diff\(session.diffs.count == 1 ? "" : "s")")
                            .font(PocketTheme.sans(11.5, weight: .medium))
                    }
                    .foregroundStyle(PocketTheme.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(PocketTheme.surface)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(PocketTheme.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.bottom, 6)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(PocketTheme.border)
                .frame(height: 0.6)
        }
    }

    // MARK: - Editorial Empty State (Claude iOS Hero)

    private var emptyHeroCanvas: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 36)

            EditorialStarburst(size: 38, color: PocketTheme.accent)

            Text("What are we\nbuilding today?")
                .font(PocketTheme.serif(30, weight: .regular))
                .foregroundStyle(PocketTheme.textPrimary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)

            if let ws = store.workspaces.first {
                HStack(spacing: 6) {
                    Circle()
                        .fill(PocketTheme.emerald)
                        .frame(width: 6, height: 6)
                    Text(ws.name)
                        .font(PocketTheme.sans(12.5, weight: .medium))
                        .foregroundStyle(PocketTheme.textPrimary)
                    if let branch = ws.gitBranch, !branch.isEmpty {
                        Text("·")
                            .foregroundStyle(PocketTheme.textTertiary)
                        Text(branch)
                            .font(PocketTheme.mono(11.5))
                            .foregroundStyle(PocketTheme.textSecondary)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(PocketTheme.surface)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(PocketTheme.border, lineWidth: 0.75))
            }

            VStack(spacing: 8) {
                quickStarterPill("Review my latest git diff and check for edge cases")
                quickStarterPill("Run the test suite and fix any failing assertions")
                quickStarterPill("Summarize the project architecture")
            }
            .padding(.top, 8)

            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity)
    }

    private func quickStarterPill(_ prompt: String) -> some View {
        Button {
            PocketHaptics.light()
            store.sendPrompt(text: prompt)
        } label: {
            HStack(spacing: 10) {
                Text(prompt)
                    .font(PocketTheme.sans(13.5))
                    .foregroundStyle(PocketTheme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(PocketTheme.textTertiary)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)
            .background(PocketTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(PocketTheme.border, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Turn Items (Authentic Claude Code Feed)

    @ViewBuilder
    private func turnItemView(_ item: ChatTurnItem) -> some View {
        switch item.kind {
        case .userPrompt(let text, let count):
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 5) {
                    Text(text)
                        .font(PocketTheme.sans(15))
                        .foregroundStyle(PocketTheme.textPrimary)
                        .lineSpacing(3)
                    if count > 0 {
                        Label("\(count) attachment\(count == 1 ? "" : "s")", systemImage: "paperclip")
                            .font(PocketTheme.sans(11.5))
                            .foregroundStyle(PocketTheme.textSecondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(PocketTheme.surfaceSubtle)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }

        case .assistantMessage(let text, let thinking, let model, let isStreaming, let durationMs):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    EditorialStarburst(size: 13, color: PocketTheme.accent)
                    Text(model)
                        .font(PocketTheme.sans(12.5, weight: .medium))
                        .foregroundStyle(PocketTheme.textSecondary)
                    if isStreaming {
                        ProgressView()
                            .scaleEffect(0.6)
                    } else if let dur = durationMs, dur > 0 {
                        Text("\(String(format: "%.1fs", Double(dur) / 1000.0))")
                            .font(PocketTheme.mono(10.5))
                            .foregroundStyle(PocketTheme.textTertiary)
                    }
                }

                if !thinking.isEmpty {
                    let isThinkingOpen = expandedThinkingIds.contains(item.id)
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                if isThinkingOpen {
                                    expandedThinkingIds.remove(item.id)
                                } else {
                                    expandedThinkingIds.insert(item.id)
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text("Thought process")
                                    .font(PocketTheme.sans(12.5, weight: .medium))
                                Image(systemName: isThinkingOpen ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(PocketTheme.textTertiary)
                        }
                        .buttonStyle(.plain)

                        if isThinkingOpen {
                            HStack(spacing: 10) {
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(PocketTheme.borderStrong)
                                    .frame(width: 2)
                                Text(thinking)
                                    .font(PocketTheme.sans(13.5))
                                    .foregroundStyle(PocketTheme.textSecondary)
                                    .lineSpacing(3)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                if !text.isEmpty {
                    MarkdownCodeBlocksView(markdown: text)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

        case .toolCall(let callId, let toolName, let title, let summary, let output, let success, let durationMs):
            let isOpen = expandedToolIds.contains(callId)
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    PocketHaptics.light()
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if isOpen { expandedToolIds.remove(callId) } else { expandedToolIds.insert(callId) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if let ok = success {
                            Circle()
                                .fill(ok ? PocketTheme.emerald : PocketTheme.crimson)
                                .frame(width: 6.5, height: 6.5)
                        } else {
                            ProgressView()
                                .scaleEffect(0.6)
                                .frame(width: 10, height: 10)
                        }

                        HStack(spacing: 0) {
                            Text(toolName.capitalized)
                                .font(PocketTheme.mono(12, weight: .semibold))
                                .foregroundStyle(PocketTheme.textPrimary)
                            Text("(\(title))")
                                .font(PocketTheme.mono(12))
                                .foregroundStyle(PocketTheme.textSecondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        if !summary.isEmpty {
                            Text(summary)
                                .font(PocketTheme.mono(10.5))
                                .foregroundStyle(PocketTheme.textTertiary)
                                .lineLimit(1)
                        } else if let dur = durationMs {
                            Text("\(dur)ms")
                                .font(PocketTheme.mono(10.5))
                                .foregroundStyle(PocketTheme.textTertiary)
                        }

                        Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(PocketTheme.textTertiary)
                    }
                    .padding(.vertical, 3)
                }
                .buttonStyle(.plain)

                if isOpen && !output.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(output)
                            .font(PocketTheme.mono(11.5))
                            .foregroundStyle(PocketTheme.textSecondary)
                            .textSelection(.enabled)
                            .padding(12)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PocketTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(PocketTheme.border, lineWidth: 0.75)
                    )
                }
            }

        case .diffCard(let diff):
            Button {
                PocketHaptics.light()
                store.workspaceSection = 0
                store.selectedTab = .workspace
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 12.5))
                            .foregroundStyle(PocketTheme.textSecondary)
                        Text(diff.filePath)
                            .font(PocketTheme.mono(12, weight: .medium))
                            .foregroundStyle(PocketTheme.textPrimary)
                            .lineLimit(1)
                        Spacer()
                        HStack(spacing: 6) {
                            Text("+\(diff.additions)")
                                .foregroundStyle(PocketTheme.emerald)
                            Text("-\(diff.deletions)")
                                .foregroundStyle(PocketTheme.crimson)
                        }
                        .font(PocketTheme.mono(11.5, weight: .semibold))
                    }
                    DiffSnippetView(unifiedDiff: diff.unifiedDiff, maxLines: 8)
                }
                .padding(14)
                .paperCard(cornerRadius: 16)
            }
            .buttonStyle(.plain)

        case .testCard(let result):
            HStack(spacing: 10) {
                Image(systemName: result.failed == 0 ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(result.failed == 0 ? PocketTheme.emerald : PocketTheme.crimson)
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.command)
                        .font(PocketTheme.mono(12, weight: .medium))
                        .foregroundStyle(PocketTheme.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Text("\(result.passed) passed")
                            .foregroundStyle(PocketTheme.emerald)
                        if result.failed > 0 {
                            Text("\(result.failed) failed")
                                .foregroundStyle(PocketTheme.crimson)
                        }
                        Text("· \(result.durationMs)ms")
                            .foregroundStyle(PocketTheme.textTertiary)
                    }
                    .font(PocketTheme.sans(11.5, weight: .medium))
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .paperCard(cornerRadius: 14)

        case .screenshotCard(let shot):
            VStack(alignment: .leading, spacing: 8) {
                Text(shot.title ?? "Screenshot")
                    .font(PocketTheme.sans(12, weight: .medium))
                    .foregroundStyle(PocketTheme.textSecondary)
                #if canImport(UIKit)
                if let uiImage = UIImage(data: shot.imageData) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                #endif
            }
            .padding(12)
            .paperCard(cornerRadius: 16)

        case .statusNotice(let msg, let isError):
            HStack(spacing: 8) {
                Circle()
                    .fill(isError ? PocketTheme.crimson : PocketTheme.emerald)
                    .frame(width: 6, height: 6)
                Text(msg)
                    .font(PocketTheme.sans(12.5))
                    .foregroundStyle(isError ? PocketTheme.crimson : PocketTheme.textSecondary)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Claude Floating Rounded Composer Sheet

    private var claudeFloatingComposer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !pendingAttachments.isEmpty {
                HStack(spacing: 8) {
                    Label("\(pendingAttachments.count) image attached", systemImage: "photo")
                        .font(PocketTheme.sans(12, weight: .medium))
                        .foregroundStyle(PocketTheme.textPrimary)
                    Spacer()
                    Button("Clear") {
                        pendingAttachments.removeAll()
                    }
                    .font(PocketTheme.sans(12, weight: .medium))
                    .foregroundStyle(PocketTheme.accent)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(PocketTheme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            TextField("Ask PocketIDE…", text: $store.draftPromptText, axis: .vertical)
                .focused($composerFocused)
                .lineLimit(1...5)
                .font(PocketTheme.sans(15.5))
                .foregroundStyle(PocketTheme.textPrimary)
                .padding(.horizontal, 4)
                .padding(.top, 2)

            HStack(spacing: 8) {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(PocketTheme.textSecondary)
                        .frame(width: 32, height: 32)
                        .background(PocketTheme.surfaceElevated)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(PocketTheme.border, lineWidth: 0.75))
                }

                Menu {
                    ForEach(AgentMode.allCases) { mode in
                        Button {
                            store.setMode(mode)
                        } label: {
                            Label(mode.displayName, systemImage: mode.iconName)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12.5, weight: .medium))
                        Text(store.selectedMode.displayName)
                            .font(PocketTheme.sans(12.5, weight: .medium))
                    }
                    .foregroundStyle(PocketTheme.textSecondary)
                    .padding(.horizontal, 11)
                    .frame(height: 32)
                    .background(PocketTheme.surfaceElevated)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(PocketTheme.border, lineWidth: 0.75))
                }

                Spacer()

                Button {
                    voiceRecorder.toggle()
                    PocketHaptics.light()
                } label: {
                    Image(systemName: voiceRecorder.isRecording ? "waveform" : "mic")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(voiceRecorder.isRecording ? PocketTheme.accent : PocketTheme.textSecondary)
                        .frame(width: 32, height: 32)
                        .background(voiceRecorder.isRecording ? PocketTheme.accentSoft : .clear)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                let canSend = !store.draftPromptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button {
                    let text = store.draftPromptText
                    let atts = pendingAttachments
                    store.draftPromptText = ""
                    pendingAttachments = []
                    if voiceRecorder.isRecording { voiceRecorder.stop() }
                    composerFocused = false
                    store.sendPrompt(text: text, attachments: atts)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(canSend ? PocketTheme.inkButtonFg : PocketTheme.textTertiary)
                        .frame(width: 32, height: 32)
                        .background(canSend ? PocketTheme.inkButtonBg : PocketTheme.surfaceElevated)
                        .clipShape(Circle())
                }
                .disabled(!canSend)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .paperCard(cornerRadius: 24)
    }
}

// MARK: - Inline Cowork-Style Approval Prompt inside Chat

private struct InlineApprovalCard: View {
    @EnvironmentObject var store: PocketIDEStore
    let request: PermissionRequestedPayload
    @State private var isSubmitting = false

    private var needsBiometric: Bool {
        request.requiresBiometric == true || (store.requireFaceIDForDestructive && request.riskLevel == .destructive)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "lock")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(request.riskLevel == .destructive ? PocketTheme.crimson : PocketTheme.textSecondary)
                Text("\(request.toolName.capitalized) requests permission")
                    .font(PocketTheme.sans(13.5, weight: .medium))
                    .foregroundStyle(PocketTheme.textPrimary)
                Spacer()
                Button("Details") {
                    PocketHaptics.light()
                    store.selectedTab = .approvals
                }
                .font(PocketTheme.sans(12, weight: .medium))
                .foregroundStyle(PocketTheme.textSecondary)
            }

            if let cmd = request.command, !cmd.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(cmd)
                        .font(PocketTheme.mono(12, weight: .medium))
                        .foregroundStyle(request.riskLevel == .destructive ? PocketTheme.crimson : PocketTheme.textPrimary)
                        .textSelection(.enabled)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PocketTheme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(spacing: 8) {
                Button {
                    isSubmitting = true
                    Task {
                        await store.respondToPermission(request, decision: .approve, scope: .once, reason: "")
                        isSubmitting = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        if needsBiometric {
                            Image(systemName: "faceid")
                                .font(.system(size: 14, weight: .medium))
                        }
                        Text(needsBiometric ? "Allow once with Face ID" : "Allow once")
                            .font(PocketTheme.sans(14, weight: .semibold))
                    }
                    .foregroundStyle(PocketTheme.inkButtonFg)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(PocketTheme.inkButtonBg)
                    .clipShape(Capsule())
                }
                .disabled(isSubmitting)
                .buttonStyle(.plain)

                Button {
                    isSubmitting = true
                    Task {
                        await store.respondToPermission(request, decision: .deny, scope: .once, reason: "")
                        isSubmitting = false
                    }
                } label: {
                    Text("Deny")
                        .font(PocketTheme.sans(13.5, weight: .medium))
                        .foregroundStyle(PocketTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(PocketTheme.surfaceElevated)
                        .clipShape(Capsule())
                }
                .disabled(isSubmitting)
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .paperCard(cornerRadius: 20)
    }
}

// MARK: - Markdown & Code Block Renderer

struct MarkdownCodeBlocksView: View {
    let markdown: String

    private struct Segment: Identifiable {
        let id = UUID()
        let isCode: Bool
        let language: String
        let content: String
    }

    private var segments: [Segment] {
        var out: [Segment] = []
        let lines = markdown.components(separatedBy: "\n")
        var inCode = false
        var lang = ""
        var buffer: [String] = []

        for line in lines {
            if line.hasPrefix("```") {
                if inCode {
                    out.append(Segment(isCode: true, language: lang, content: buffer.joined(separator: "\n")))
                    buffer.removeAll()
                    lang = ""
                    inCode = false
                } else {
                    if !buffer.isEmpty {
                        out.append(Segment(isCode: false, language: "", content: buffer.joined(separator: "\n")))
                        buffer.removeAll()
                    }
                    lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    inCode = true
                }
            } else {
                buffer.append(line)
            }
        }
        if !buffer.isEmpty {
            out.append(Segment(isCode: inCode, language: lang, content: buffer.joined(separator: "\n")))
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(segments) { seg in
                if seg.isCode {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(seg.language.isEmpty ? "code" : seg.language)
                                .font(PocketTheme.mono(10.5, weight: .medium))
                                .foregroundStyle(PocketTheme.textTertiary)
                            Spacer()
                            Button {
                                #if canImport(UIKit)
                                UIPasteboard.general.string = seg.content
                                #endif
                                PocketHaptics.light()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 10))
                                    Text("Copy")
                                        .font(PocketTheme.sans(11.5, weight: .medium))
                                }
                                .foregroundStyle(PocketTheme.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(PocketTheme.border).frame(height: 0.6)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(seg.content)
                                .font(PocketTheme.mono(12.5))
                                .foregroundStyle(PocketTheme.textPrimary)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .padding(12)
                        }
                    }
                    .background(PocketTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(PocketTheme.border, lineWidth: 0.75)
                    )
                } else {
                    let trimmed = seg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        if let attr = try? AttributedString(markdown: trimmed, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                            Text(attr)
                                .font(PocketTheme.sans(15))
                                .foregroundStyle(PocketTheme.textPrimary)
                                .lineSpacing(4)
                                .textSelection(.enabled)
                        } else {
                            Text(trimmed)
                                .font(PocketTheme.sans(15))
                                .foregroundStyle(PocketTheme.textPrimary)
                                .lineSpacing(4)
                        }
                    }
                }
            }
        }
    }
}

struct DiffSnippetView: View {
    let unifiedDiff: String
    var maxLines: Int = 200

    var body: some View {
        let lines = Array(unifiedDiff.components(separatedBy: "\n").prefix(maxLines))
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(PocketTheme.mono(11.5))
                        .foregroundStyle(colorForDiffLine(line))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(bgForDiffLine(line))
                }
            }
            .padding(.vertical, 6)
        }
        .background(PocketTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(PocketTheme.border, lineWidth: 0.6)
        )
    }

    private func colorForDiffLine(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return PocketTheme.emerald }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return PocketTheme.crimson }
        if line.hasPrefix("@@") { return PocketTheme.accent }
        return PocketTheme.textSecondary
    }

    private func bgForDiffLine(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return PocketTheme.diffAddBg }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return PocketTheme.diffDelBg }
        return .clear
    }
}
