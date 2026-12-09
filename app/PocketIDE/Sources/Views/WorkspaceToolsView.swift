import SwiftUI

struct WorkspaceToolsView: View {
    @EnvironmentObject var store: PocketIDEStore
    @FocusState private var terminalFocused: Bool
    @State private var terminalCommand: String = ""
    @State private var filePathInput: String = "internal/parser/lexer.go"
    @State private var commitMessage: String = ""
    @State private var stageAll: Bool = true

    var body: some View {
        Group {
            switch store.workspaceSection {
            case 0: diffsView
            case 1: terminalView
            default: filesAndGitView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PocketTheme.canvas)
        .onChange(of: terminalFocused) { _, focused in
            store.isComposerFocused = focused
        }
        .onDisappear {
            if store.isComposerFocused {
                store.isComposerFocused = false
            }
        }
    }

    // MARK: - Unified Diffs

    private var diffsView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                let diffs = store.activeSession?.diffs ?? []
                if diffs.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(PocketTheme.textTertiary)
                        Text("No proposed diffs")
                            .font(PocketTheme.serif(22, weight: .regular))
                            .foregroundStyle(PocketTheme.textPrimary)
                        Text("File edits proposed by your desktop coding agent appear here for mobile review.")
                            .font(PocketTheme.sans(13.5))
                            .foregroundStyle(PocketTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 40)
                    .frame(maxWidth: .infinity)
                    .paperCard(cornerRadius: 22)
                    .padding(.top, 20)
                } else {
                    Text("\(diffs.count) modified file\(diffs.count == 1 ? "" : "s")")
                        .font(PocketTheme.sans(12.5, weight: .medium))
                        .foregroundStyle(PocketTheme.textTertiary)

                    ForEach(diffs) { diff in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 13))
                                    .foregroundStyle(PocketTheme.textSecondary)
                                Text(diff.filePath)
                                    .font(PocketTheme.mono(12.5, weight: .medium))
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
                            DiffSnippetView(unifiedDiff: diff.unifiedDiff, maxLines: 400)
                        }
                        .padding(16)
                        .paperCard(cornerRadius: 20)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 104)
        }
    }

    // MARK: - Warm-Espresso Terminal

    private var terminalView: some View {
        VStack(spacing: 12) {
            ScrollView(showsIndicators: false) {
                Text(store.activeSession?.terminalOutput.isEmpty == false ? store.activeSession!.terminalOutput : "$ Ready — connected to desktop workspace\n$ ")
                    .font(PocketTheme.mono(12.5))
                    .foregroundStyle(Color(red: 0.92, green: 0.91, blue: 0.87))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PocketTheme.terminalCanvas)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(PocketTheme.borderStrong, lineWidth: 0.8)
            )
            .padding(.horizontal, 16)
            .padding(.top, 8)

            // Quick shell helper chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    quickKey("Ctrl+C") { store.sendTerminalInput("\u{03}") }
                    quickKey("Tab") { store.sendTerminalInput("\t") }
                    quickKey("git status") { store.sendTerminalInput("git status\n") }
                    quickKey("go test ./...") { store.sendTerminalInput("go test ./...\n") }
                    quickKey("Clear") {
                        if let sid = store.activeSessionId {
                            store.sessions[sid]?.terminalOutput = "$ "
                        }
                    }
                }
                .padding(.horizontal, 16)
            }

            // Sleek terminal command bar
            HStack(spacing: 10) {
                Text("$")
                    .font(PocketTheme.mono(13.5, weight: .semibold))
                    .foregroundStyle(PocketTheme.accent)
                TextField("Run command…", text: $terminalCommand)
                    .focused($terminalFocused)
                    .font(PocketTheme.mono(13.5))
                    .foregroundStyle(PocketTheme.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .onSubmit(sendCurrentCommand)

                let canRun = !terminalCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button(action: sendCurrentCommand) {
                    Image(systemName: "return")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(canRun ? PocketTheme.inkButtonFg : PocketTheme.textTertiary)
                        .frame(width: 32, height: 32)
                        .background(canRun ? PocketTheme.inkButtonBg : PocketTheme.surfaceElevated)
                        .clipShape(Circle())
                }
                .disabled(!canRun)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .paperCard(cornerRadius: 22)
            .padding(.horizontal, 16)
            .padding(.bottom, store.isComposerFocused ? 10 : 78)
        }
    }

    private func sendCurrentCommand() {
        let cmd = terminalCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        terminalCommand = ""
        PocketHaptics.light()
        store.sendTerminalInput(cmd + "\n")
    }

    private func quickKey(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            PocketHaptics.light()
            action()
        } label: {
            Text(title)
                .font(PocketTheme.mono(11.5, weight: .medium))
                .foregroundStyle(PocketTheme.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(PocketTheme.surface)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(PocketTheme.border, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Files & Git

    private var filesAndGitView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                // Workspace file reader
                VStack(alignment: .leading, spacing: 12) {
                    Text("Workspace file")
                        .font(PocketTheme.sans(12.5, weight: .medium))
                        .foregroundStyle(PocketTheme.textTertiary)

                    HStack(spacing: 8) {
                        TextField("Relative path (e.g. src/main.go)", text: $filePathInput)
                            .font(PocketTheme.mono(13))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(PocketTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                        Button {
                            PocketHaptics.light()
                            store.readWorkspaceFile(path: filePathInput)
                        } label: {
                            Text("Read")
                                .font(PocketTheme.sans(13.5, weight: .semibold))
                                .foregroundStyle(PocketTheme.inkButtonFg)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(PocketTheme.inkButtonBg)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    if !store.fileViewerContent.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(store.fileViewerContent)
                                .font(PocketTheme.mono(12))
                                .foregroundStyle(PocketTheme.textPrimary)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .padding(12)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PocketTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(PocketTheme.border, lineWidth: 0.6)
                        )
                    }
                }
                .padding(16)
                .paperCard(cornerRadius: 20)

                // Git Status & Commit
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Git status & commit")
                            .font(PocketTheme.sans(12.5, weight: .medium))
                            .foregroundStyle(PocketTheme.textTertiary)
                        Spacer()
                        Button("Refresh") {
                            PocketHaptics.light()
                            store.refreshGitStatus()
                        }
                        .font(PocketTheme.sans(12.5, weight: .medium))
                        .foregroundStyle(PocketTheme.accent)
                    }

                    Text(store.gitStatusJSON.isEmpty ? "Tap Refresh to load workspace git status." : store.gitStatusJSON)
                        .font(PocketTheme.mono(12))
                        .foregroundStyle(PocketTheme.textSecondary)
                        .lineSpacing(3)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PocketTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Toggle("Stage all modified files", isOn: $stageAll)
                        .font(PocketTheme.sans(14))
                        .foregroundStyle(PocketTheme.textPrimary)
                        .tint(PocketTheme.accent)

                    TextField("Commit message…", text: $commitMessage)
                        .font(PocketTheme.sans(14))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(PocketTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    let canCommit = !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button {
                        let msg = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !msg.isEmpty else { return }
                        store.commitGitChanges(message: msg, stageAll: stageAll)
                        commitMessage = ""
                        PocketHaptics.success()
                    } label: {
                        Text("Commit changes")
                            .font(PocketTheme.sans(14.5, weight: .semibold))
                            .foregroundStyle(canCommit ? PocketTheme.inkButtonFg : PocketTheme.textTertiary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(canCommit ? PocketTheme.inkButtonBg : PocketTheme.surfaceElevated)
                            .clipShape(Capsule())
                    }
                    .disabled(!canCommit)
                    .buttonStyle(.plain)
                }
                .padding(16)
                .paperCard(cornerRadius: 20)
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 104)
        }
    }
}
