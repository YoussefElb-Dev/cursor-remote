import SwiftUI
import WebKit

enum WorkspaceSegment: String, CaseIterable, Identifiable {
    case files = "Files"
    case diffs = "Diffs"
    case terminals = "Terminals"
    case problems = "Problems"
    case preview = "Preview"
    var id: String { rawValue }
}

struct WorkspaceView: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss
    @State private var segment: WorkspaceSegment = .files
    @State private var terminalCommand = ""
    @State private var commitMessage = ""
    @State private var previewPort = "3000"
    @State private var showFileSheet = false

    var body: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.pitchBlack.ignoresSafeArea()
                VStack(spacing: 12) {
                    quickIdeActions
                    segmentPicker
                    Group {
                        switch segment {
                        case .files: filesSection
                        case .diffs: diffsSection
                        case .terminals: terminalsSection
                        case .problems: problemsSection
                        case .preview: previewSection
                        }
                    }
                }
                .padding(.top, 8)
            }
            .navigationTitle(store.activeWorkspace?.name ?? "Workspace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(store.accentColor)
                }
            }
            .sheet(isPresented: $showFileSheet) {
                codeViewerSheet
            }
        }
        .preferredColorScheme(.dark)
    }

    private var quickIdeActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ideButton("Save All", icon: "square.and.arrow.down", cmd: "saveAll")
                ideButton("Format", icon: "wand.and.stars", cmd: "format")
                ideButton("Build", icon: "hammer", cmd: "build")
                ideButton("Test", icon: "checkmark.seal", cmd: "test")
                ideButton("Reload IDE", icon: "arrow.clockwise", cmd: "reloadWindow")
            }
            .padding(.horizontal, 16)
        }
    }

    private func ideButton(_ title: String, icon: String, cmd: String) -> some View {
        Button {
            store.runIdeCommand(cmd)
        } label: {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(OLEDTheme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(OLEDTheme.surface)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(OLEDTheme.hairline, lineWidth: 1))
        }
    }

    private var segmentPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(WorkspaceSegment.allCases) { item in
                    Button {
                        segment = item
                        store.haptic(.light)
                    } label: {
                        Text(item.rawValue)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(segment == item ? OLEDTheme.pitchBlack : OLEDTheme.textSecondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(segment == item ? store.accentColor : OLEDTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var filesSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(store.fileTree) { node in
                    FileTreeRow(node: node, accentColor: store.accentColor) { file in
                        store.openFile(file)
                        showFileSheet = true
                    }
                }
            }
            .padding(16)
        }
    }

    private var diffsSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(store.diffBranch, systemImage: "arrow.triangle.branch")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(store.accentColor)
                        Spacer()
                        Text("\(store.diffFiles.count) changed")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textSecondary)
                    }
                    TextField("Commit message...", text: $commitMessage)
                        .textFieldStyle(.plain)
                        .padding(10)
                        .background(OLEDTheme.pitchBlack)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    HStack(spacing: 8) {
                        gitBtn("Stage All") { store.runGitAction("stageAll") }
                        gitBtn("Commit") { store.runGitAction("commit", message: commitMessage.isEmpty ? "Remote update" : commitMessage) }
                        gitBtn("Pull") { store.runGitAction("pull") }
                        gitBtn("Push", accent: true) { store.runGitAction("push") }
                    }
                }
                .padding(14)
                .oledCard()

                ForEach(store.diffFiles) { file in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(file.path)
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(OLEDTheme.textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Text("+\(file.additions)")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(OLEDTheme.bioMint)
                            Text("-\(file.deletions)")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(OLEDTheme.crimson)
                        }
                        ForEach(file.hunks) { hunk in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hunk.header)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(OLEDTheme.textMuted)
                                    .padding(.bottom, 4)
                                ForEach(hunk.lines) { line in
                                    Text((line.type == "add" ? "+ " : (line.type == "delete" ? "- " : "  ")) + line.content)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(line.type == "add" ? OLEDTheme.bioMint : (line.type == "delete" ? OLEDTheme.crimson : OLEDTheme.textSecondary))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(line.type == "add" ? OLEDTheme.bioMint.opacity(0.08) : (line.type == "delete" ? OLEDTheme.crimson.opacity(0.08) : Color.clear))
                                }
                            }
                        }
                    }
                    .padding(12)
                    .oledCard()
                }
            }
            .padding(16)
        }
    }

    private func gitBtn(_ title: String, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .foregroundStyle(accent ? OLEDTheme.pitchBlack : OLEDTheme.textPrimary)
                .background(accent ? store.accentColor : OLEDTheme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: 9))
        }
    }

    private var terminalsSection: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                TextField("Run host terminal command...", text: $terminalCommand)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, design: .monospaced))
                    .padding(11)
                    .background(OLEDTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(OLEDTheme.hairline, lineWidth: 1))
                Button {
                    store.runTerminalCommand(terminalCommand)
                    terminalCommand = ""
                } label: {
                    Image(systemName: "play.fill")
                        .foregroundStyle(OLEDTheme.pitchBlack)
                        .frame(width: 40, height: 40)
                        .background(store.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(.horizontal, 16)

            ScrollView {
                VStack(spacing: 12) {
                    ForEach(store.terminals) { term in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Circle()
                                    .fill(term.isRunning ? store.accentColor : (term.lastExitCode == 0 ? OLEDTheme.textSecondary : OLEDTheme.crimson))
                                    .frame(width: 8, height: 8)
                                Text(term.name)
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    .foregroundStyle(OLEDTheme.textPrimary)
                                Spacer()
                                if let code = term.lastExitCode {
                                    Text("exit \(code)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(code == 0 ? store.accentColor : OLEDTheme.crimson)
                                }
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                Text(term.recentOutput)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(OLEDTheme.textSecondary)
                                    .textSelection(.enabled)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(OLEDTheme.pitchBlack)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .padding(12)
                        .oledCard()
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var problemsSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !store.diagnostics.isEmpty {
                    Button {
                        let summary = store.diagnostics.map { "\($0.filePath):\($0.line) \($0.message)" }.joined(separator: "\n")
                        store.composerText = "Fix these workspace diagnostics:\n\(summary)"
                        dismiss()
                        store.sendPrompt()
                    } label: {
                        Label("Fix All \(store.diagnostics.count) Problems with Agent", systemImage: "sparkles")
                            .font(.system(size: 14, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .foregroundStyle(OLEDTheme.pitchBlack)
                            .background(store.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                ForEach(store.diagnostics) { diag in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: diag.severity == "error" ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(diag.severity == "error" ? OLEDTheme.crimson : OLEDTheme.signalAmber)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(diag.message)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(OLEDTheme.textPrimary)
                            Text("\(diag.filePath):\(diag.line):\(diag.column) · \(diag.source)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(OLEDTheme.textMuted)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .oledCard()
                }
            }
            .padding(16)
        }
    }

    private var previewSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text("localhost:")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(OLEDTheme.textSecondary)
                TextField("3000", text: $previewPort)
                    .keyboardType(.numberPad)
                    .font(.system(size: 13, design: .monospaced))
                    .padding(8)
                    .frame(width: 74)
                    .background(OLEDTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                ForEach(["3000", "5173", "8080"], id: \.self) { port in
                    Button(port) { previewPort = port }
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(previewPort == port ? OLEDTheme.pitchBlack : OLEDTheme.textSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(previewPort == port ? store.accentColor : OLEDTheme.surface)
                        .clipShape(Capsule())
                }
                Spacer()
            }
            .padding(.horizontal, 16)

            let hostIp = store.activeHost.lanAddresses.first ?? "127.0.0.1"
            let previewUrl = URL(string: "http://\(hostIp):\(store.activeHost.lanPort)/preview/\(previewPort)/")
            if store.isDemoMode {
                VStack(spacing: 12) {
                    Image(systemName: "globe.badge.chevron.backward")
                        .font(.system(size: 36))
                        .foregroundStyle(store.accentColor)
                    Text("Localhost Preview Proxy")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(OLEDTheme.textPrimary)
                    Text("Pair your Desktop Companion to inspect http://localhost:\(previewPort) right inside iOS over your LAN or encrypted tunnel.")
                        .font(.system(size: 13))
                        .foregroundStyle(OLEDTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let previewUrl {
                LocalhostWebView(url: previewUrl)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 12)
            }
        }
    }

    private var codeViewerSheet: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.pitchBlack.ignoresSafeArea()
                ScrollView {
                    CodeBlockView(language: store.openFileLanguage, code: store.openFileContent, accentColor: store.accentColor)
                        .padding(16)
                }
            }
            .navigationTitle(store.openFilePath ?? "File")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Ask Agent") {
                        if let path = store.openFilePath, !store.mentionedPaths.contains(path) {
                            store.mentionedPaths.append(path)
                        }
                        showFileSheet = false
                        dismiss()
                    }
                    .foregroundStyle(store.accentColor)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct FileTreeRow: View {
    let node: FileNode
    let accentColor: Color
    let onSelectFile: (FileNode) -> Void
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if node.isDirectory {
                    withAnimation(.snappy) { expanded.toggle() }
                } else {
                    onSelectFile(node)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: node.isDirectory ? (expanded ? "folder.fill" : "folder") : "doc.text")
                        .foregroundStyle(node.isDirectory ? accentColor : OLEDTheme.textSecondary)
                    Text(node.name)
                        .font(.system(size: 14, weight: node.isDirectory ? .semibold : .regular, design: .monospaced))
                        .foregroundStyle(OLEDTheme.textPrimary)
                    Spacer()
                    if let status = node.gitStatus {
                        Text(status.prefix(1).uppercased())
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(status == "added" ? OLEDTheme.bioMint : OLEDTheme.signalAmber)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .oledCard(cornerRadius: 12)
            }
            .buttonStyle(.plain)

            if node.isDirectory && expanded, let children = node.children {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(children) { child in
                        FileTreeRow(node: child, accentColor: accentColor, onSelectFile: onSelectFile)
                    }
                }
                .padding(.leading, 18)
            }
        }
    }
}

struct LocalhostWebView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.isOpaque = false
        view.backgroundColor = .black
        return view
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {
        if uiView.url != url {
            uiView.load(URLRequest(url: url))
        }
    }
}
