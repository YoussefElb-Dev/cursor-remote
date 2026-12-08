import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

struct ChatView: View {
    @EnvironmentObject var store: CursorRemoteStore
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showDocumentImporter = false
    @State private var showCameraScanner = false
    @State private var showMentionSheet = false
    @State private var showSlashMacros = false

    private let slashMacros: [(cmd: String, desc: String)] = [
        ("/review", "Review current git diff for bugs & regressions"),
        ("/fix-lint", "Fix all active workspace diagnostics"),
        ("/run npm test", "Run workspace test suite (triggers permission gate)"),
        ("/pr", "Generate PR summary & checklist for current branch")
    ]

    var body: some View {
        ZStack(alignment: .bottom) {
            OLEDTheme.pitchBlack.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                if let pending = store.pendingPermissions.first {
                    pendingPermissionBanner(pending)
                }
                contextMeterStrip
                messagesArea
                composerArea
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItems, maxSelectionCount: 5, matching: .images)
        .fileImporter(
            isPresented: $showDocumentImporter,
            allowedContentTypes: [.pdf, .plainText, .json, .sourceCode, .audio, .data],
            allowsMultipleSelection: true
        ) { result in
            handleDocumentImport(result)
        }
        .sheet(isPresented: $showCameraScanner) {
            CameraOcrScannerView { image, extractedText in
                if let jpeg = image.jpegData(compressionQuality: 0.72) {
                    store.pendingAttachments.append(
                        MessageAttachment(
                            kind: "image",
                            fileName: "scan-\(Int(Date().timeIntervalSince1970)).jpg",
                            mimeType: "image/jpeg",
                            sizeBytes: jpeg.count,
                            dataBase64: jpeg.base64EncodedString(),
                            transcript: extractedText.isEmpty ? nil : extractedText
                        )
                    )
                }
                if !extractedText.isEmpty {
                    store.composerText = store.composerText.isEmpty ? extractedText : store.composerText + "\n" + extractedText
                }
                store.showToast(extractedText.isEmpty ? "Captured photo attached." : "Photo + OCR text attached.")
            }
        }
        .sheet(isPresented: $showMentionSheet) {
            mentionPickerSheet
        }
        .sheet(isPresented: $store.showVoiceOverlay) {
            VoiceDictationSheet(voice: store.voice, accentColor: store.accentColor) { spoken, shouldAutoSend in
                store.showVoiceOverlay = false
                if !spoken.isEmpty {
                    store.composerText = store.composerText.isEmpty ? spoken : store.composerText + " " + spoken
                    if shouldAutoSend {
                        store.sendPrompt()
                    }
                }
            }
        }
        .onChange(of: selectedPhotoItems) { _, newItems in
            Task { await loadPhotos(newItems) }
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Image("BrandMark")
                .resizable()
                .scaledToFit()
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            Menu {
                ForEach(store.workspaces) { ws in
                    Button {
                        store.activeWorkspaceId = ws.id
                        store.syncAllFromHost()
                    } label: {
                        Label(ws.name, systemImage: ws.id == store.activeWorkspaceId ? "checkmark" : "folder")
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(store.activeWorkspace?.name ?? "Workspace")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(OLEDTheme.textSecondary)
                    }
                    HStack(spacing: 5) {
                        Circle()
                            .fill(store.isDemoMode || store.connection.isConnected ? store.accentColor : OLEDTheme.crimson)
                            .frame(width: 6, height: 6)
                        Text(store.isDemoMode ? "Sandbox Demo" : "\(store.connection.route.label) · \(store.connection.latencyMs)ms")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textSecondary)
                    }
                }
            }

            Spacer()

            Button {
                store.showCommandPalette = true
            } label: {
                Image(systemName: "command")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(OLEDTheme.textSecondary)
                    .frame(width: 34, height: 34)
                    .background(OLEDTheme.surface)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(OLEDTheme.hairline, lineWidth: 1))
            }

            Button {
                store.createNewSession()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(OLEDTheme.textPrimary)
                    .frame(width: 34, height: 34)
                    .background(OLEDTheme.surface)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(OLEDTheme.hairline, lineWidth: 1))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(OLEDTheme.pitchBlack)
        .overlay(alignment: .bottom) {
            Rectangle().fill(OLEDTheme.hairline).frame(height: 0.5)
        }
    }

    private func pendingPermissionBanner(_ req: PermissionRequest) -> some View {
        Button {
            store.activePermissionSheet = req
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(OLEDTheme.signalAmber)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Permission Needed · \(req.toolName)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(OLEDTheme.signalAmber)
                    Text(req.commandOrDiff ?? req.title)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OLEDTheme.textPrimary)
                        .lineLimit(1)
                }
                Spacer()
                Text("Review")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(OLEDTheme.pitchBlack)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(OLEDTheme.signalAmber)
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(OLEDTheme.signalAmber.opacity(0.12))
            .overlay(alignment: .bottom) {
                Rectangle().fill(OLEDTheme.signalAmber.opacity(0.35)).frame(height: 0.5)
            }
        }
        .buttonStyle(.plain)
    }

    private var contextMeterStrip: some View {
        let used = store.activeSession?.contextTokensUsed ?? 0
        let limit = max(1, store.activeSession?.contextTokensLimit ?? 200_000)
        let pct = min(1.0, Double(used) / Double(limit))

        return HStack(spacing: 10) {
            Button {
                store.showModelPicker = true
            } label: {
                HStack(spacing: 5) {
                    Circle().fill(store.accentColor).frame(width: 6, height: 6)
                    Text(store.selectedModel?.displayName ?? store.selectedModelId)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(OLEDTheme.textPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9))
                        .foregroundStyle(OLEDTheme.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(OLEDTheme.surface)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(OLEDTheme.hairline, lineWidth: 1))
            }

            Spacer()

            Button {
                store.compactActiveContext()
            } label: {
                HStack(spacing: 5) {
                    Text("\(Int(pct * 100))% ctx")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OLEDTheme.textMuted)
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10))
                        .foregroundStyle(OLEDTheme.textSecondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    private var messagesArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if let messages = store.activeSession?.messages, !messages.isEmpty {
                        ForEach(messages) { message in
                            MessageRowView(message: message, accentColor: store.accentColor)
                                .id(message.id)
                        }
                    } else {
                        emptyStateView
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .onChange(of: store.activeSession?.messages.count ?? 0) { _, _ in
                if let lastId = store.activeSession?.messages.last?.id {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(lastId, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Spacer().frame(height: 36)
            Image("BrandMark")
                .resizable()
                .scaledToFit()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text("Cursor Remote")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(OLEDTheme.textPrimary)
            Text("Control your desktop IDE, switch custom models, upload files or voice notes, and approve commands from anywhere.")
                .font(.system(size: 14))
                .foregroundStyle(OLEDTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
    }

    private var composerArea: some View {
        VStack(spacing: 8) {
            if showSlashMacros {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(slashMacros, id: \.cmd) { macro in
                        Button {
                            store.composerText = macro.cmd
                            showSlashMacros = false
                        } label: {
                            HStack {
                                Text(macro.cmd)
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    .foregroundStyle(store.accentColor)
                                Text(macro.desc)
                                    .font(.system(size: 12))
                                    .foregroundStyle(OLEDTheme.textSecondary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .padding(12)
                .oledCard(borderColor: store.accentColor.opacity(0.35))
                .padding(.horizontal, 12)
            }

            if !store.pendingAttachments.isEmpty || !store.mentionedPaths.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.mentionedPaths, id: \.self) { path in
                            HStack(spacing: 4) {
                                Text("@\(URL(fileURLWithPath: path).lastPathComponent)")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(store.accentColor)
                                Button {
                                    store.mentionedPaths.removeAll { $0 == path }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(OLEDTheme.textSecondary)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(store.accentColor.opacity(0.14))
                            .clipShape(Capsule())
                        }

                        ForEach(store.pendingAttachments) { att in
                            HStack(spacing: 5) {
                                Image(systemName: att.kind == "image" ? "photo" : (att.kind == "voice" ? "waveform" : "doc.fill"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(store.accentColor)
                                Text(att.fileName)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(OLEDTheme.textPrimary)
                                    .lineLimit(1)
                                Button {
                                    store.pendingAttachments.removeAll { $0.id == att.id }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(OLEDTheme.textSecondary)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(OLEDTheme.surfaceElevated)
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(OLEDTheme.hairline, lineWidth: 1))
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(CursorMode.allCases) { mode in
                            Button {
                                store.selectedMode = mode
                                store.haptic(.light)
                            } label: {
                                Label(mode.label, systemImage: mode.iconName)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: store.selectedMode.iconName)
                                .font(.system(size: 11, weight: .semibold))
                            Text(store.selectedMode.label)
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(store.accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(store.accentColor.opacity(0.14))
                        .clipShape(Capsule())
                    }

                    Button {
                        showMentionSheet = true
                    } label: {
                        Text("@")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textSecondary)
                            .frame(width: 28, height: 26)
                            .background(OLEDTheme.surfaceElevated)
                            .clipShape(Circle())
                    }

                    Button {
                        withAnimation(.snappy) { showSlashMacros.toggle() }
                    } label: {
                        Text("/")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(showSlashMacros ? store.accentColor : OLEDTheme.textSecondary)
                            .frame(width: 28, height: 26)
                            .background(OLEDTheme.surfaceElevated)
                            .clipShape(Circle())
                    }

                    Button {
                        store.showMcpAndRulesSheet = true
                    } label: {
                        Image(systemName: "cpu")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(OLEDTheme.textSecondary)
                            .frame(width: 28, height: 26)
                            .background(OLEDTheme.surfaceElevated)
                            .clipShape(Circle())
                    }

                    Spacer()

                    Text(store.selectedEffort.label.uppercased())
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(OLEDTheme.textMuted)
                }

                HStack(alignment: .bottom, spacing: 8) {
                    Menu {
                        Button {
                            showPhotoPicker = true
                        } label: {
                            Label("Photo Library", systemImage: "photo.on.rectangle")
                        }
                        Button {
                            showCameraScanner = true
                        } label: {
                            Label("Camera & Code OCR", systemImage: "camera.viewfinder")
                        }
                        Button {
                            showDocumentImporter = true
                        } label: {
                            Label("Files & Documents", systemImage: "doc.badge.plus")
                        }
                        Button {
                            if let clip = UIPasteboard.general.string, !clip.isEmpty {
                                store.composerText += (store.composerText.isEmpty ? "" : "\n") + clip
                            }
                        } label: {
                            Label("Paste Clipboard", systemImage: "doc.on.clipboard")
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .frame(width: 34, height: 34)
                            .background(OLEDTheme.surfaceElevated)
                            .clipShape(Circle())
                    }

                    TextField("Ask Cursor, dictate, or type /run...", text: $store.composerText, axis: .vertical)
                        .lineLimit(1...5)
                        .font(.system(size: 15))
                        .foregroundStyle(OLEDTheme.textPrimary)
                        .padding(.vertical, 6)

                    Button {
                        store.showVoiceOverlay = true
                        Task { await store.voice.startRecording() }
                    } label: {
                        Image(systemName: "waveform")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(store.voice.isRecording ? OLEDTheme.pitchBlack : store.accentColor)
                            .frame(width: 34, height: 34)
                            .background(store.voice.isRecording ? store.accentColor : store.accentColor.opacity(0.14))
                            .clipShape(Circle())
                    }

                    if store.isStreamingActive {
                        Button {
                            store.abortActiveRun()
                        } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(OLEDTheme.pitchBlack)
                                .frame(width: 34, height: 34)
                                .background(OLEDTheme.crimson)
                                .clipShape(Circle())
                        }
                    } else {
                        Button {
                            store.sendPrompt()
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(OLEDTheme.pitchBlack)
                                .frame(width: 34, height: 34)
                                .background((store.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.pendingAttachments.isEmpty) ? OLEDTheme.textMuted : store.accentColor)
                                .clipShape(Circle())
                        }
                    }
                }
            }
            .padding(12)
            .background(OLEDTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(OLEDTheme.hairline, lineWidth: 1)
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    private var mentionPickerSheet: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.pitchBlack.ignoresSafeArea()
                List(flattenFiles(store.fileTree)) { node in
                    Button {
                        if !store.mentionedPaths.contains(node.path) {
                            store.mentionedPaths.append(node.path)
                        }
                        showMentionSheet = false
                    } label: {
                        HStack {
                            Image(systemName: "doc.text")
                                .foregroundStyle(store.accentColor)
                            VStack(alignment: .leading) {
                                Text(node.name)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(OLEDTheme.textPrimary)
                                Text(node.path)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(OLEDTheme.textMuted)
                            }
                        }
                    }
                    .listRowBackground(OLEDTheme.surface)
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Mention Workspace File")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
        .preferredColorScheme(.dark)
    }

    private func flattenFiles(_ nodes: [FileNode]) -> [FileNode] {
        var result: [FileNode] = []
        for node in nodes {
            if node.isDirectory {
                result.append(contentsOf: flattenFiles(node.children ?? []))
            } else {
                result.append(node)
            }
        }
        return result
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let compressed = UIImage(data: data)?.jpegData(compressionQuality: 0.72) ?? data
                store.pendingAttachments.append(
                    MessageAttachment(
                        kind: "image",
                        fileName: "photo-\(Int(Date().timeIntervalSince1970)).jpg",
                        mimeType: "image/jpeg",
                        sizeBytes: compressed.count,
                        dataBase64: compressed.base64EncodedString()
                    )
                )
            }
        }
        selectedPhotoItems = []
    }

    private func handleDocumentImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) {
                let ext = url.pathExtension.lowercased()
                let kind = ["m4a", "mp3", "wav"].contains(ext) ? "voice" : "document"
                store.pendingAttachments.append(
                    MessageAttachment(
                        kind: kind,
                        fileName: url.lastPathComponent,
                        mimeType: ext == "pdf" ? "application/pdf" : "application/octet-stream",
                        sizeBytes: data.count,
                        dataBase64: data.base64EncodedString()
                    )
                )
            }
        }
    }
}

struct VoiceDictationSheet: View {
    @ObservedObject var voice: VoiceTranscriber
    let accentColor: Color
    let onComplete: (String, Bool) -> Void
    @State private var autoSendVoice = false

    var body: some View {
        ZStack {
            OLEDTheme.pitchBlack.ignoresSafeArea()
            VStack(spacing: 20) {
                HStack {
                    Label("On-Device Voice Transcription", systemImage: "waveform.circle.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(accentColor)
                    Spacer()
                    Toggle("Auto-Send", isOn: $autoSendVoice)
                        .labelsHidden()
                        .tint(accentColor)
                    Text("Auto")
                        .font(.system(size: 12))
                        .foregroundStyle(OLEDTheme.textSecondary)
                }

                HStack(alignment: .center, spacing: 4) {
                    ForEach(Array(voice.waveformSamples.enumerated()), id: \.offset) { _, sample in
                        Capsule()
                            .fill(accentColor)
                            .frame(width: 5, height: max(8, sample * 64))
                            .animation(.easeOut(duration: 0.08), value: sample)
                    }
                }
                .frame(height: 70)

                TextEditor(text: $voice.transcript)
                    .scrollContentBackground(.hidden)
                    .font(.system(size: 16))
                    .foregroundStyle(OLEDTheme.textPrimary)
                    .padding(12)
                    .frame(minHeight: 110)
                    .background(OLEDTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(OLEDTheme.hairline, lineWidth: 1))

                if let err = voice.errorMessage {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(OLEDTheme.signalAmber)
                }

                HStack(spacing: 12) {
                    Button {
                        voice.toggleRecording()
                    } label: {
                        Label(voice.isRecording ? "Pause" : "Record", systemImage: voice.isRecording ? "pause.fill" : "mic.fill")
                            .font(.system(size: 15, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .background(OLEDTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }

                    Button {
                        let spoken = voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                        voice.stopRecording()
                        voice.transcript = ""
                        onComplete(spoken, autoSendVoice)
                    } label: {
                        Label(autoSendVoice ? "Send Now" : "Insert Prompt", systemImage: "arrow.up.circle.fill")
                            .font(.system(size: 15, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .foregroundStyle(OLEDTheme.pitchBlack)
                            .background(accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
            .padding(20)
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .onDisappear {
            voice.stopRecording()
        }
    }
}

struct MessageRowView: View {
    let message: ChatMessage
    let accentColor: Color
    @State private var showThinking = false

    var body: some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 42)
                VStack(alignment: .trailing, spacing: 6) {
                    if let atts = message.attachments, !atts.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(atts) { att in
                                Label(att.fileName, systemImage: att.kind == "image" ? "photo" : "doc.fill")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(accentColor)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(accentColor.opacity(0.14))
                                    .clipShape(Capsule())
                            }
                        }
                    }
                    Text(message.content)
                        .font(.system(size: 15))
                        .foregroundStyle(OLEDTheme.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(OLEDTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(OLEDTheme.hairline, lineWidth: 1)
                        )
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image("BrandMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 20, height: 20)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    Text(message.modelId ?? "Cursor Agent")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(OLEDTheme.textSecondary)
                        .lineLimit(1)
                    if message.isStreaming == true {
                        ProgressView()
                            .scaleEffect(0.65)
                            .tint(accentColor)
                    }
                }

                if let thinking = message.thinkingSummary, !thinking.isEmpty {
                    Button {
                        withAnimation(.snappy) { showThinking.toggle() }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "brain.head.profile")
                                    .font(.system(size: 11))
                                    .foregroundStyle(accentColor)
                                Text("Reasoning Summary")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(OLEDTheme.textSecondary)
                                Spacer()
                                Image(systemName: showThinking ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 10))
                                    .foregroundStyle(OLEDTheme.textMuted)
                            }
                            if showThinking {
                                Text(thinking)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(OLEDTheme.textMuted)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .padding(10)
                        .oledCard(cornerRadius: 12)
                    }
                    .buttonStyle(.plain)
                }

                if let tools = message.toolCalls, !tools.isEmpty {
                    ForEach(tools) { tool in
                        HStack(spacing: 8) {
                            Image(systemName: tool.status == "denied" ? "xmark.circle.fill" : "terminal.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(tool.status == "denied" ? OLEDTheme.crimson : accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tool.name)
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .foregroundStyle(OLEDTheme.textPrimary)
                                Text(tool.summary)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(OLEDTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(10)
                        .oledCard(cornerRadius: 12)
                    }
                }

                MarkdownRendererView(markdown: message.content, accentColor: accentColor)

                if let diff = message.diffStats {
                    HStack(spacing: 10) {
                        Label("\(diff.filesChanged) files", systemImage: "doc.badge.gearshape")
                            .foregroundStyle(OLEDTheme.textSecondary)
                        Text("+\(diff.additions)")
                            .foregroundStyle(OLEDTheme.bioMint)
                        Text("-\(diff.deletions)")
                            .foregroundStyle(OLEDTheme.crimson)
                    }
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(OLEDTheme.surface)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(OLEDTheme.hairline, lineWidth: 1))
                }
            }
        }
    }
}
