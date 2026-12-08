import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import Vision

struct ChatView: View {
    @EnvironmentObject var store: CursorRemoteStore
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var showCameraSheet = false
    @State private var showMentionSheet = false
    @State private var showRenameAlert = false
    @State private var renameTitleDraft = ""
    @FocusState private var isComposerFocused: Bool

    private var currentMessages: [ChatMessage] {
        store.activeSession?.messages ?? []
    }

    var body: some View {
        ZStack {
            OLEDTheme.pitchBlack.ignoresSafeArea()

            if currentMessages.isEmpty {
                RadialGradient(
                    colors: [
                        store.accentColor.opacity(0.14),
                        OLEDTheme.geminiSapphire.opacity(0.08),
                        Color.clear
                    ],
                    center: .init(x: 0.5, y: 0.14),
                    startRadius: 10,
                    endRadius: 340
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                topFloatingHeader
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 8)

                if let pending = store.pendingPermissions.first {
                    pendingPermissionBanner(pending)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                }

                if currentMessages.isEmpty {
                    emptyStateCanvas
                } else {
                    chatMessagesList
                }

                floatingBottomComposer
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItems, maxSelectionCount: 4, matching: .images)
        .onChange(of: selectedPhotoItems) { _, items in
            Task { await handlePhotoSelection(items) }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.data, .pdf, .plainText, .sourceCode, .json, .image], allowsMultipleSelection: true) { result in
            handleFileImport(result)
        }
        .sheet(isPresented: $showCameraSheet) {
            CameraCaptureView { image in
                Task { await attachCapturedImageWithOCR(image) }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showMentionSheet) {
            MentionFilePickerSheet()
                .environmentObject(store)
                .presentationDetents([.medium])
                .presentationBackground(OLEDTheme.surface)
        }
        .sheet(isPresented: $store.showToolsSheet) {
            GeminiToolsSheet(
                onCamera: { showCameraSheet = true },
                onPhotos: { showPhotoPicker = true },
                onFiles: { showFileImporter = true },
                onMention: { showMentionSheet = true }
            )
            .environmentObject(store)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(OLEDTheme.surface)
        }
        .sheet(isPresented: $store.showVoiceOverlay) {
            VoiceDictationSheet()
                .environmentObject(store)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(OLEDTheme.pitchBlack)
        }
        .alert("Rename Chat", isPresented: $showRenameAlert) {
            TextField("Chat title", text: $renameTitleDraft)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if let id = store.activeSession?.id {
                    store.renameSession(id, to: renameTitleDraft)
                }
            }
        }
    }

    private var topFloatingHeader: some View {
        HStack(spacing: 10) {
            Button {
                isComposerFocused = false
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    store.isSidebarOpen.toggle()
                }
                store.haptic(.light)
            } label: {
                VStack(alignment: .leading, spacing: 4.5) {
                    Capsule()
                        .fill(OLEDTheme.textPrimary)
                        .frame(width: 16, height: 1.8)
                    Capsule()
                        .fill(OLEDTheme.textPrimary)
                        .frame(width: 11, height: 1.8)
                }
                .frame(width: 40, height: 40)
                .background(OLEDTheme.glassPill.opacity(0.95))
                .clipShape(Circle())
                .overlay(Circle().stroke(OLEDTheme.glassStroke, lineWidth: 0.9))
            }

            Button {
                isComposerFocused = false
                store.showModelPicker = true
                store.haptic(.light)
            } label: {
                HStack(spacing: 5) {
                    Text("Cursor")
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(OLEDTheme.textPrimary)
                    Text(store.selectedModel?.displayName ?? "Auto")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(OLEDTheme.textSecondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(OLEDTheme.textMuted)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                Button {
                    isComposerFocused = false
                    store.createNewSession(closeSidebar: false)
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(OLEDTheme.textPrimary)
                        .frame(width: 38, height: 38)
                }

                Menu {
                    if let session = store.activeSession {
                        Button {
                            renameTitleDraft = session.title
                            showRenameAlert = true
                        } label: {
                            Label("Rename Chat", systemImage: "pencil")
                        }
                        Button {
                            store.togglePinSession(session.id)
                        } label: {
                            Label(session.isPinned == true ? "Unpin Chat" : "Pin Chat", systemImage: session.isPinned == true ? "pin.slash" : "pin")
                        }
                        Button {
                            store.duplicateSession(session.id)
                        } label: {
                            Label("Branch / Duplicate Chat", systemImage: "arrow.triangle.branch")
                        }
                        Divider()
                    }
                    Button {
                        store.showWorkspaceSheet = true
                    } label: {
                        Label("Workspace Explorer", systemImage: "folder")
                    }
                    Button {
                        store.showLiveControlSheet = true
                    } label: {
                        Label("Live Mission Control", systemImage: "waveform.path.ecg")
                    }
                    Button {
                        store.showMcpSheet = true
                    } label: {
                        Label("MCP Servers & Rules", systemImage: "puzzlepiece.extension")
                    }
                    Button {
                        store.showCommandPalette = true
                    } label: {
                        Label("Command Palette", systemImage: "command")
                    }
                    Divider()
                    Button {
                        store.showPairingSheet = true
                    } label: {
                        Label("Pair Desktop PC (QR)", systemImage: "qrcode.viewfinder")
                    }
                    Button {
                        store.showSettingsSheet = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    if let session = store.activeSession, !session.messages.isEmpty {
                        Divider()
                        Button {
                            store.compactActiveContext()
                        } label: {
                            Label("Compact Context", systemImage: "arrow.down.right.and.arrow.up.left")
                        }
                        Button(role: .destructive) {
                            store.deleteSession(session.id)
                        } label: {
                            Label("Delete Chat", systemImage: "trash")
                        }
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .frame(width: 38, height: 38)
                        if !store.pendingPermissions.isEmpty {
                            Circle()
                                .fill(OLEDTheme.signalAmber)
                                .frame(width: 8, height: 8)
                                .offset(x: -7, y: 8)
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
            .frame(height: 40)
            .background(OLEDTheme.glassPill.opacity(0.95))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(OLEDTheme.glassStroke, lineWidth: 0.9))
        }
    }

    private func pendingPermissionBanner(_ req: PermissionRequest) -> some View {
        Button {
            store.activePermissionSheet = req
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(OLEDTheme.signalAmber)
                VStack(alignment: .leading, spacing: 1) {
                    Text(req.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(OLEDTheme.textPrimary)
                        .lineLimit(1)
                    Text(req.commandOrDiff ?? req.summary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OLEDTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                Text("Review")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(OLEDTheme.pitchBlack)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(OLEDTheme.signalAmber)
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(OLEDTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(OLEDTheme.signalAmber.opacity(0.55), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var emptyStateCanvas: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 26) {
                Spacer(minLength: 56)

                VStack(spacing: 14) {
                    Image("BrandMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: store.accentColor.opacity(0.28), radius: 18, x: 0, y: 4)

                    Text("What are we building?")
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundStyle(OLEDTheme.textPrimary)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.isDemoMode ? OLEDTheme.signalAmber : store.accentColor)
                            .frame(width: 6, height: 6)
                        Text("\(store.activeWorkspace?.name ?? "Workspace") · \(store.selectedMode.label) Mode")
                            .font(.system(size: 13))
                            .foregroundStyle(OLEDTheme.textSecondary)
                    }
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    starterCard(icon: "arrow.triangle.branch", color: store.accentColor, title: "Review git diffs", prompt: "Review my current git diff and flag any edge cases or bugs.")
                    starterCard(icon: "terminal", color: OLEDTheme.signalAmber, title: "Run test suite", prompt: "/run npm test")
                    starterCard(icon: "sparkles", color: OLEDTheme.geminiSapphire, title: "Plan a feature", prompt: "Design a clean architecture plan for offline message queueing.")
                    starterCard(icon: "ladybug", color: OLEDTheme.crimson, title: "Trace a bug", prompt: "Help me debug the WebSocket reconnect flow and propose a patch.")
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)

                Spacer(minLength: 40)
            }
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func starterCard(icon: String, color: Color, title: String, prompt: String) -> some View {
        Button {
            store.composerText = prompt
            store.sendPrompt()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(OLEDTheme.textPrimary)
                    .lineLimit(1)
                Text(prompt)
                    .font(.system(size: 12))
                    .foregroundStyle(OLEDTheme.textMuted)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
            .background(OLEDTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(OLEDTheme.subtleStroke, lineWidth: 0.9))
        }
        .buttonStyle(.plain)
    }

    private var chatMessagesList: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(currentMessages) { message in
                        ChatMessageItemView(message: message)
                            .id(message.id)
                    }

                    if store.activeSession?.status == .thinking {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                                .tint(store.accentColor)
                            Text("Thinking with \(store.selectedModel?.displayName ?? "Cursor")...")
                                .font(.system(size: 13.5))
                                .foregroundStyle(OLEDTheme.textSecondary)
                        }
                        .padding(.top, 4)
                        .id("thinking-indicator")
                    }

                    Color.clear.frame(height: 12).id("bottom-anchor")
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: currentMessages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: currentMessages.last?.content.count ?? 0) { _, _ in
                if store.isActiveSessionRunning {
                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                }
            }
        }
    }

    private var floatingBottomComposer: some View {
        VStack(spacing: 8) {
            if !store.pendingAttachments.isEmpty || !store.mentionedPaths.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.mentionedPaths, id: \.self) { path in
                            HStack(spacing: 5) {
                                Image(systemName: "at")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(store.accentColor)
                                Text(path.components(separatedBy: "/").last ?? path)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(OLEDTheme.textPrimary)
                                Button {
                                    store.mentionedPaths.removeAll { $0 == path }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(OLEDTheme.textMuted)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .oledGlass(cornerRadius: 14)
                        }

                        ForEach(store.pendingAttachments) { att in
                            HStack(spacing: 6) {
                                Image(systemName: att.kind == "image" ? "photo" : "doc.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(store.accentColor)
                                Text(att.fileName)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(OLEDTheme.textPrimary)
                                    .lineLimit(1)
                                Button {
                                    store.pendingAttachments.removeAll { $0.id == att.id }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(OLEDTheme.textMuted)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .oledGlass(cornerRadius: 14)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                Button {
                    isComposerFocused = false
                    store.showToolsSheet = true
                    store.haptic(.light)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(OLEDTheme.textPrimary)
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .padding(.bottom, 2)

                TextField("Ask Cursor", text: $store.composerText, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($isComposerFocused)
                    .font(.system(size: 16))
                    .foregroundStyle(OLEDTheme.textPrimary)
                    .padding(.vertical, 7)

                HStack(spacing: 6) {
                    if !store.isActiveSessionRunning {
                        Button {
                            isComposerFocused = false
                            store.showVoiceOverlay = true
                            Task { await store.voice.startRecording() }
                        } label: {
                            Image(systemName: "mic")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(OLEDTheme.textSecondary)
                                .frame(width: 32, height: 34)
                        }
                    }

                    composerPrimaryActionButton
                }
                .padding(.bottom, 2)
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .oledGlass(cornerRadius: 28, strokeColor: isComposerFocused ? store.accentColor.opacity(0.35) : OLEDTheme.glassStroke)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .background(
            LinearGradient(
                colors: [OLEDTheme.pitchBlack.opacity(0), OLEDTheme.pitchBlack.opacity(0.96), OLEDTheme.pitchBlack],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    @ViewBuilder
    private var composerPrimaryActionButton: some View {
        let hasPayload = !store.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !store.pendingAttachments.isEmpty

        if store.isActiveSessionRunning {
            Button {
                store.abortActiveRun()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(OLEDTheme.pitchBlack)
                    .frame(width: 34, height: 34)
                    .background(OLEDTheme.textPrimary)
                    .clipShape(Circle())
            }
        } else if hasPayload {
            Button {
                isComposerFocused = false
                store.sendPrompt()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(OLEDTheme.pitchBlack)
                    .frame(width: 34, height: 34)
                    .background(OLEDTheme.textPrimary)
                    .clipShape(Circle())
            }
        } else {
            Button {
                isComposerFocused = false
                store.showVoiceOverlay = true
                Task { await store.voice.startRecording() }
                store.haptic(.light)
            } label: {
                Image(systemName: "waveform")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .frame(width: 34, height: 34)
                    .background(OLEDTheme.voiceOrbGradient(accent: store.accentColor))
                    .clipShape(Circle())
                    .shadow(color: store.accentColor.opacity(0.35), radius: 8, x: 0, y: 0)
            }
        }
    }

    private func handlePhotoSelection(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let att = MessageAttachment(
                    kind: "image",
                    fileName: "photo_\(Int(Date().timeIntervalSince1970)).jpg",
                    mimeType: "image/jpeg",
                    sizeBytes: data.count,
                    dataBase64: data.base64EncodedString()
                )
                store.pendingAttachments.append(att)
            }
        }
        selectedPhotoItems = []
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) {
                let att = MessageAttachment(
                    kind: "document",
                    fileName: url.lastPathComponent,
                    mimeType: "application/octet-stream",
                    sizeBytes: data.count,
                    dataBase64: data.base64EncodedString()
                )
                store.pendingAttachments.append(att)
            }
        }
    }

    private func attachCapturedImageWithOCR(_ image: UIImage) async {
        guard let jpeg = image.jpegData(compressionQuality: 0.78) else { return }
        var ocrText = ""
        if let cgImage = image.cgImage {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            let handler = VNImageRequestHandler(cgImage: cgImage)
            try? handler.perform([request])
            ocrText = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }
        let att = MessageAttachment(
            kind: "image",
            fileName: "camera_scan_\(Int(Date().timeIntervalSince1970)).jpg",
            mimeType: "image/jpeg",
            sizeBytes: jpeg.count,
            dataBase64: jpeg.base64EncodedString(),
            transcript: ocrText.isEmpty ? nil : ocrText
        )
        store.pendingAttachments.append(att)
        if !ocrText.isEmpty {
            store.composerText = store.composerText.isEmpty ? "Analyze scanned code/text:\n\(ocrText)" : store.composerText + "\n\n" + ocrText
            store.showToast("Captured photo + OCR text")
        }
    }
}

struct ChatMessageItemView: View {
    @EnvironmentObject var store: CursorRemoteStore
    let message: ChatMessage
    @State private var showThinking = false
    @State private var copied = false

    private var isUser: Bool { message.role == "user" }
    private var isEditingThis: Bool { store.editingMessageId == message.id }

    var body: some View {
        if isUser {
            userBubbleRow
        } else {
            assistantMessageRow
        }
    }

    private var userBubbleRow: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if let attachments = message.attachments, !attachments.isEmpty {
                HStack(spacing: 8) {
                    ForEach(attachments) { att in
                        if att.kind == "image", let b64 = att.dataBase64, let data = Data(base64Encoded: b64), let uiImg = UIImage(data: data) {
                            Image(uiImage: uiImg)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 88, height: 88)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(OLEDTheme.glassStroke, lineWidth: 0.8))
                        } else {
                            HStack(spacing: 5) {
                                Image(systemName: att.kind == "image" ? "photo" : "doc.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(store.accentColor)
                                Text(att.fileName)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(OLEDTheme.textPrimary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(OLEDTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }

            if isEditingThis {
                VStack(alignment: .trailing, spacing: 10) {
                    TextField("Edit prompt", text: $store.editingMessageDraft, axis: .vertical)
                        .lineLimit(1...8)
                        .font(.system(size: 15.5))
                        .foregroundStyle(OLEDTheme.textPrimary)
                        .padding(13)
                        .background(OLEDTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(store.accentColor.opacity(0.6), lineWidth: 1))

                    HStack(spacing: 10) {
                        Button("Cancel") {
                            store.cancelEditingMessage()
                        }
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(OLEDTheme.textSecondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(OLEDTheme.surfaceElevated)
                        .clipShape(Capsule())

                        Button("Save & Send") {
                            store.commitEditedMessage()
                        }
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(OLEDTheme.pitchBlack)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(OLEDTheme.textPrimary)
                        .clipShape(Capsule())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                HStack(alignment: .bottom, spacing: 6) {
                    Spacer(minLength: 36)
                    Text(message.content)
                        .font(.system(size: 15.5))
                        .foregroundStyle(OLEDTheme.textPrimary)
                        .lineSpacing(3)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 11)
                        .background(OLEDTheme.userBubble)
                        .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
                        .contextMenu {
                            Button {
                                store.beginEditingMessage(message)
                            } label: {
                                Label("Edit & Re-run", systemImage: "pencil")
                            }
                            Button {
                                UIPasteboard.general.string = message.content
                                store.showToast("Copied prompt")
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                            }
                        }
                }

                Button {
                    store.beginEditingMessage(message)
                } label: {
                    Label("Edit", systemImage: "pencil")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(OLEDTheme.textMuted)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var assistantMessageRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let thinking = message.thinkingSummary, !thinking.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { showThinking.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkle")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(store.accentColor)
                            Text(showThinking ? "Hide thinking" : "Thought for 2s")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(OLEDTheme.textSecondary)
                            Image(systemName: showThinking ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(OLEDTheme.textMuted)
                        }
                    }
                    .buttonStyle(.plain)

                    if showThinking {
                        Text(thinking)
                            .font(.system(size: 13))
                            .foregroundStyle(OLEDTheme.textSecondary)
                            .padding(.leading, 10)
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(OLEDTheme.hairline)
                                    .frame(width: 2)
                            }
                    }
                }
            }

            if let tools = message.toolCalls, !tools.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tools) { tool in
                            HStack(spacing: 5) {
                                Image(systemName: tool.status == "denied" ? "xmark.circle.fill" : "checkmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(tool.status == "denied" ? OLEDTheme.crimson : store.accentColor)
                                Text("\(tool.name): \(tool.summary)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(OLEDTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(OLEDTheme.surface)
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(OLEDTheme.subtleStroke, lineWidth: 0.8))
                        }

                        if let diff = message.diffStats {
                            Button {
                                store.showWorkspaceSheet = true
                            } label: {
                                HStack(spacing: 5) {
                                    Text("+\(diff.additions)")
                                        .foregroundStyle(store.accentColor)
                                    Text("-\(diff.deletions)")
                                        .foregroundStyle(OLEDTheme.crimson)
                                    Text("· \(diff.filesChanged)f")
                                        .foregroundStyle(OLEDTheme.textMuted)
                                }
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(OLEDTheme.surface)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(OLEDTheme.subtleStroke, lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            MarkdownRendererView(markdown: message.content, accentColor: store.accentColor)

            if message.isStreaming != true {
                HStack(spacing: 16) {
                    Button {
                        UIPasteboard.general.string = message.content
                        copied = true
                        store.haptic(.light)
                        Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(copied ? store.accentColor : OLEDTheme.textSecondary)
                    }

                    Button {
                        let wasEnabled = store.voice.ttsEnabled
                        store.voice.ttsEnabled = true
                        store.voice.speakSummary(message.content)
                        store.voice.ttsEnabled = wasEnabled
                        store.haptic(.light)
                    } label: {
                        Image(systemName: "speaker.wave.2")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(OLEDTheme.textSecondary)
                    }

                    Button {
                        store.regenerateAssistantMessage(message)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(OLEDTheme.textSecondary)
                    }

                    Menu {
                        Text("Regenerate with model")
                        ForEach(store.models) { model in
                            Button {
                                store.regenerateAssistantMessage(message, withModelId: model.id)
                            } label: {
                                Label(model.displayName, systemImage: model.id == message.modelId ? "checkmark" : "cpu")
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "cpu")
                                .font(.system(size: 13, weight: .medium))
                            Text(store.modelDisplayName(for: message.modelId))
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(OLEDTheme.textMuted)
                    }

                    ShareLink(item: message.content) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(OLEDTheme.textSecondary)
                    }

                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GeminiToolsSheet: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss
    let onCamera: () -> Void
    let onPhotos: () -> Void
    let onFiles: () -> Void
    let onMention: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 12) {
                        mediaTile(icon: "camera.viewfinder", label: "Camera + OCR") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { onCamera() }
                        }
                        mediaTile(icon: "photo.on.rectangle", label: "Photos") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { onPhotos() }
                        }
                        mediaTile(icon: "doc.badge.plus", label: "Files") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { onFiles() }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("CURSOR MODE")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(OLEDTheme.textMuted)
                        HStack(spacing: 8) {
                            ForEach(CursorMode.allCases) { mode in
                                let active = store.selectedMode == mode
                                Button {
                                    store.updateActiveSessionMode(mode)
                                    store.haptic(.light)
                                } label: {
                                    VStack(spacing: 5) {
                                        Image(systemName: mode.iconName)
                                            .font(.system(size: 15, weight: .semibold))
                                        Text(mode.label)
                                            .font(.system(size: 12, weight: .semibold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .foregroundStyle(active ? OLEDTheme.pitchBlack : OLEDTheme.textSecondary)
                                    .background(active ? store.accentColor : OLEDTheme.surfaceElevated)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("REASONING EFFORT")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(OLEDTheme.textMuted)
                        HStack(spacing: 7) {
                            ForEach(ReasoningEffort.allCases) { effort in
                                let active = store.selectedEffort == effort
                                Button {
                                    store.updateActiveSessionEffort(effort)
                                    store.haptic(.light)
                                } label: {
                                    Text(effort.label)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .foregroundStyle(active ? OLEDTheme.pitchBlack : OLEDTheme.textSecondary)
                                        .background(active ? OLEDTheme.textPrimary : OLEDTheme.surfaceElevated)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(spacing: 2) {
                        toolRow(icon: "at", color: store.accentColor, title: "Mention Workspace File", subtitle: "Attach file context into your prompt") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { onMention() }
                        }
                        toolRow(icon: "folder", color: OLEDTheme.glacialIce, title: "Workspace Explorer", subtitle: "Browse files, git diffs, terminals & preview") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { store.showWorkspaceSheet = true }
                        }
                        toolRow(icon: "puzzlepiece.extension", color: OLEDTheme.geminiSapphire, title: "MCP Servers & Rules", subtitle: "\(store.mcpServers.count) servers · \(store.cursorRules.count) rules") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { store.showMcpSheet = true }
                        }
                        toolRow(icon: "command", color: OLEDTheme.signalAmber, title: "Slash Commands & IDE Actions", subtitle: "Save, format, build, test, desktop peek") {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { store.showCommandPalette = true }
                        }
                    }
                    .background(OLEDTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(16)
            }
            .background(OLEDTheme.surface.ignoresSafeArea())
            .navigationTitle("Tools & Context")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(store.accentColor)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func mediaTile(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(OLEDTheme.textPrimary)
                Text(label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(OLEDTheme.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .background(OLEDTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(OLEDTheme.subtleStroke, lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    private func toolRow(icon: String, color: Color, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(OLEDTheme.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(OLEDTheme.textMuted)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(OLEDTheme.textMuted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct MentionFilePickerSheet: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss

    private var flattenedFiles: [FileNode] {
        func flatten(_ nodes: [FileNode]) -> [FileNode] {
            nodes.flatMap { node in
                node.isDirectory ? flatten(node.children ?? []) : [node]
            }
        }
        return flatten(store.fileTree)
    }

    var body: some View {
        NavigationStack {
            List(flattenedFiles) { file in
                Button {
                    if !store.mentionedPaths.contains(file.path) {
                        store.mentionedPaths.append(file.path)
                    }
                    dismiss()
                } label: {
                    HStack {
                        Image(systemName: "doc.text")
                            .foregroundStyle(store.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name)
                                .foregroundStyle(OLEDTheme.textPrimary)
                            Text(file.path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(OLEDTheme.textMuted)
                        }
                    }
                }
                .listRowBackground(OLEDTheme.surfaceElevated)
            }
            .scrollContentBackground(.hidden)
            .background(OLEDTheme.surface)
            .navigationTitle("@ Mention File")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct VoiceDictationSheet: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss
    @State private var pulse = false

    var body: some View {
        VoiceDictationContentView(voice: store.voice, pulse: $pulse, dismissAction: { dismiss() })
    }
}

private struct VoiceDictationContentView: View {
    @EnvironmentObject var store: CursorRemoteStore
    @ObservedObject var voice: VoiceTranscriber
    @Binding var pulse: Bool
    let dismissAction: () -> Void

    var body: some View {
        ZStack {
            OLEDTheme.pitchBlack.ignoresSafeArea()

            VStack(spacing: 26) {
                Spacer()

                ZStack {
                    Circle()
                        .fill(OLEDTheme.voiceOrbGradient(accent: store.accentColor))
                        .frame(width: 148, height: 148)
                        .blur(radius: 34)
                        .opacity(voice.isRecording ? 0.55 : 0.25)
                        .scaleEffect(pulse ? 1.18 : 0.94)

                    Circle()
                        .fill(OLEDTheme.voiceOrbGradient(accent: store.accentColor))
                        .frame(width: 112, height: 112)
                        .scaleEffect(pulse ? 1.05 : 0.96)
                        .overlay(
                            Image(systemName: "waveform")
                                .font(.system(size: 36, weight: .semibold))
                                .foregroundStyle(Color.white)
                        )
                        .shadow(color: store.accentColor.opacity(0.45), radius: 22, x: 0, y: 0)
                }
                .animation(.easeInOut(duration: 1.35).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }

                VStack(spacing: 8) {
                    Text(voice.isRecording ? "Listening..." : "Tap mic to speak")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(OLEDTheme.textPrimary)

                    Text(voice.transcript.isEmpty ? "Speak naturally — your prompt streams straight to \(store.selectedModel?.displayName ?? "Cursor")." : voice.transcript)
                        .font(.system(size: 15))
                        .foregroundStyle(voice.transcript.isEmpty ? OLEDTheme.textSecondary : OLEDTheme.textPrimary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 26)
                        .lineLimit(6)
                }

                if let err = voice.errorMessage {
                    Text(err)
                        .font(.system(size: 12.5))
                        .foregroundStyle(OLEDTheme.crimson)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                Spacer()

                HStack(spacing: 24) {
                    Button {
                        voice.stopRecording()
                        dismissAction()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .frame(width: 56, height: 56)
                            .background(OLEDTheme.surfaceElevated)
                            .clipShape(Circle())
                    }

                    Button {
                        if voice.isRecording {
                            voice.stopRecording()
                        } else {
                            Task { await voice.startRecording() }
                        }
                    } label: {
                        Image(systemName: voice.isRecording ? "mic.slash.fill" : "mic.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .frame(width: 56, height: 56)
                            .background(voice.isRecording ? OLEDTheme.crimson.opacity(0.85) : OLEDTheme.surfaceElevated)
                            .clipShape(Circle())
                    }

                    Button {
                        let text = voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                        voice.stopRecording()
                        if !text.isEmpty {
                            store.composerText = store.composerText.isEmpty ? text : store.composerText + " " + text
                            store.sendPrompt()
                        }
                        dismissAction()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(OLEDTheme.pitchBlack)
                            .frame(width: 56, height: 56)
                            .background(store.accentColor)
                            .clipShape(Circle())
                    }
                }
                .padding(.bottom, 22)
            }
        }
    }
}

struct CameraCaptureView: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraCaptureView
        init(_ parent: CameraCaptureView) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onCapture(image)
            }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
