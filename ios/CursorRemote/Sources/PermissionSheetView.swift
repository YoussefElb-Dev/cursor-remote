import SwiftUI

struct PermissionSheetView: View {
    @EnvironmentObject var store: CursorRemoteStore
    let request: PermissionRequest
    @Environment(\.dismiss) private var dismiss
    @State private var denyReason: String = ""
    @State private var showDenyField = false

    private var riskColor: Color { OLEDTheme.riskColor(for: request.riskLevel) }

    var body: some View {
        ZStack {
            OLEDTheme.pitchBlack.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(riskColor)
                            .frame(width: 8, height: 8)
                        Text(request.riskLevel.label.uppercased())
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(riskColor)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(riskColor.opacity(0.14))
                    .clipShape(Capsule())

                    Spacer()

                    if request.requiresBiometric {
                        Label("Face ID", systemImage: "faceid")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(OLEDTheme.signalAmber)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(OLEDTheme.signalAmber.opacity(0.14))
                            .clipShape(Capsule())
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(request.title)
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(OLEDTheme.textPrimary)
                    Text("\(request.workspaceName) · Tool: \(request.toolName)")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(OLEDTheme.textSecondary)
                    Text(request.summary)
                        .font(.system(size: 14))
                        .foregroundStyle(OLEDTheme.textSecondary)
                }

                if let cmd = request.commandOrDiff, !cmd.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("COMMAND / PREVIEW")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textMuted)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(cmd)
                                .font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundStyle(OLEDTheme.textPrimary)
                                .padding(12)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(OLEDTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(riskColor.opacity(0.4), lineWidth: 1))
                    }
                }

                if let paths = request.filePaths, !paths.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("PROTECTED PATHS")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textMuted)
                        ForEach(paths, id: \.self) { path in
                            Label(path, systemImage: "lock.doc")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(OLEDTheme.signalAmber)
                        }
                    }
                }

                if showDenyField {
                    TextField("Optional reason to guide the agent...", text: $denyReason)
                        .textFieldStyle(.plain)
                        .padding(12)
                        .background(OLEDTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(OLEDTheme.crimson.opacity(0.5), lineWidth: 1))
                }

                Spacer()

                VStack(spacing: 10) {
                    Button {
                        store.respondToPermission(request, decision: .approve)
                        dismiss()
                    } label: {
                        Label(request.requiresBiometric ? "Authenticate & Approve" : "Approve Once", systemImage: request.requiresBiometric ? "faceid" : "checkmark.shield.fill")
                            .font(.system(size: 16, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 15)
                            .foregroundStyle(OLEDTheme.pitchBlack)
                            .background(store.accentColor)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    HStack(spacing: 10) {
                        if !request.requiresBiometric {
                            Button {
                                store.respondToPermission(request, decision: .approveSession)
                                dismiss()
                            } label: {
                                Text("Approve Session")
                                    .font(.system(size: 14, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .foregroundStyle(OLEDTheme.textPrimary)
                                    .background(OLEDTheme.surface)
                                    .clipShape(RoundedRectangle(cornerRadius: 14))
                                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(OLEDTheme.hairline, lineWidth: 1))
                            }
                        }
                        Button {
                            if !showDenyField {
                                withAnimation(.snappy) { showDenyField = true }
                            } else {
                                store.respondToPermission(request, decision: .deny, reason: denyReason)
                                dismiss()
                            }
                        } label: {
                            Text(showDenyField ? "Confirm Deny" : "Deny")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .foregroundStyle(OLEDTheme.crimson)
                                .background(OLEDTheme.crimson.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(OLEDTheme.crimson.opacity(0.35), lineWidth: 1))
                        }
                    }
                }
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }
}
