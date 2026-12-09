import SwiftUI

struct ApprovalQueueView: View {
    @EnvironmentObject var store: PocketIDEStore

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                if store.pendingApprovals.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 34, weight: .light))
                            .foregroundStyle(PocketTheme.emerald)
                        Text("All clear")
                            .font(PocketTheme.serif(24, weight: .regular))
                            .foregroundStyle(PocketTheme.textPrimary)
                        Text("No tool calls are waiting for approval. Destructive commands always require explicit confirmation and Face ID.")
                            .font(PocketTheme.sans(14))
                            .foregroundStyle(PocketTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 44)
                    .frame(maxWidth: .infinity)
                    .paperCard(cornerRadius: 22)
                    .padding(.top, 24)
                } else {
                    Text("\(store.pendingApprovals.count) pending request\(store.pendingApprovals.count == 1 ? "" : "s")")
                        .font(PocketTheme.sans(12.5, weight: .medium))
                        .foregroundStyle(PocketTheme.textTertiary)

                    ForEach(store.pendingApprovals) { req in
                        ApprovalCardView(request: req)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 104)
        }
        .background(PocketTheme.canvas)
    }
}

private struct ApprovalCardView: View {
    @EnvironmentObject var store: PocketIDEStore
    let request: PermissionRequestedPayload

    @State private var selectedScope: ApprovalScope = .once
    @State private var denyReason: String = ""
    @State private var showDenyReasonField = false
    @State private var isSubmitting = false

    private var availableScopes: [ApprovalScope] {
        ApprovalScope.sanitizedScopes(for: request.riskLevel, serverAllowed: request.allowedScopes ?? [])
    }

    private var riskColor: Color {
        switch request.riskLevel {
        case .readOnly: return PocketTheme.emerald
        case .write: return PocketTheme.textSecondary
        case .network: return PocketTheme.amber
        case .destructive: return PocketTheme.crimson
        }
    }

    private var needsBiometric: Bool {
        request.requiresBiometric == true || (store.requireFaceIDForDestructive && request.riskLevel == .destructive)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header row
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: request.riskLevel == .destructive ? "exclamationmark.shield" : "lock")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(riskColor)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text(request.title)
                        .font(PocketTheme.sans(15.5, weight: .semibold))
                        .foregroundStyle(PocketTheme.textPrimary)
                    HStack(spacing: 8) {
                        Text(request.riskLevel.displayName.uppercased())
                            .font(PocketTheme.mono(10, weight: .semibold))
                            .foregroundStyle(riskColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(riskColor.opacity(0.11))
                            .clipShape(Capsule())

                        Text(request.toolName)
                            .font(PocketTheme.mono(11))
                            .foregroundStyle(PocketTheme.textTertiary)

                        if needsBiometric {
                            Label("Face ID", systemImage: "faceid")
                                .font(PocketTheme.sans(11, weight: .medium))
                                .foregroundStyle(PocketTheme.accent)
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            if let summary = request.summary, !summary.isEmpty {
                Text(summary)
                    .font(PocketTheme.sans(13.5))
                    .foregroundStyle(PocketTheme.textSecondary)
                    .lineSpacing(3)
            }

            if let cmd = request.command, !cmd.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("COMMAND")
                        .font(PocketTheme.mono(9.5, weight: .semibold))
                        .foregroundStyle(PocketTheme.textTertiary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(cmd)
                            .font(PocketTheme.mono(12.5, weight: .medium))
                            .foregroundStyle(request.riskLevel == .destructive ? PocketTheme.crimson : PocketTheme.textPrimary)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PocketTheme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(PocketTheme.border, lineWidth: 0.6)
                )
            }

            if let diff = request.diffPreview, !diff.isEmpty {
                DiffSnippetView(unifiedDiff: diff, maxLines: 8)
            }

            if let reason = request.riskReason, !reason.isEmpty {
                Text(reason)
                    .font(PocketTheme.sans(12))
                    .foregroundStyle(PocketTheme.textTertiary)
            }

            // Scope pills (D011: Always strictly excluded for destructive actions)
            VStack(alignment: .leading, spacing: 8) {
                Text(request.riskLevel == .destructive ? "Scope (Always disabled for destructive)" : "Approval scope")
                    .font(PocketTheme.sans(11.5, weight: .medium))
                    .foregroundStyle(PocketTheme.textTertiary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        ForEach(availableScopes) { scope in
                            let active = selectedScope == scope
                            Button {
                                selectedScope = scope
                                PocketHaptics.light()
                            } label: {
                                Text(scope.displayName)
                                    .font(PocketTheme.sans(12.5, weight: active ? .semibold : .regular))
                                    .foregroundStyle(active ? PocketTheme.textPrimary : PocketTheme.textSecondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(active ? PocketTheme.surfaceElevated : .clear)
                                    .clipShape(Capsule())
                                    .overlay(
                                        Capsule()
                                            .stroke(active ? PocketTheme.borderStrong : PocketTheme.border, lineWidth: 0.75)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if showDenyReasonField {
                TextField("Optional note for the agent…", text: $denyReason)
                    .font(PocketTheme.sans(13.5))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(PocketTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            // Cowork-style stacked sleek pill actions
            VStack(spacing: 8) {
                Button {
                    submit(decision: .approve)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: needsBiometric ? "faceid" : "checkmark")
                            .font(.system(size: 14, weight: .medium))
                        Text(needsBiometric ? "Allow with Face ID" : "Allow \(selectedScope.displayName.lowercased())")
                            .font(PocketTheme.sans(14.5, weight: .semibold))
                    }
                    .foregroundStyle(PocketTheme.inkButtonFg)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(PocketTheme.inkButtonBg)
                    .clipShape(Capsule())
                }
                .disabled(isSubmitting)
                .buttonStyle(.plain)

                Button {
                    if !showDenyReasonField {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showDenyReasonField = true
                        }
                    } else {
                        submit(decision: .deny)
                    }
                } label: {
                    Text(showDenyReasonField ? "Confirm deny" : "Deny")
                        .font(PocketTheme.sans(14, weight: .medium))
                        .foregroundStyle(showDenyReasonField ? PocketTheme.crimson : PocketTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(PocketTheme.surfaceElevated)
                        .clipShape(Capsule())
                }
                .disabled(isSubmitting)
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .paperCard(cornerRadius: 22)
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(request.riskLevel == .destructive ? PocketTheme.crimson.opacity(0.28) : .clear, lineWidth: 1)
        )
        .onAppear {
            if !availableScopes.contains(selectedScope) {
                selectedScope = availableScopes.first ?? .once
            }
        }
    }

    private func submit(decision: PermissionDecision) {
        isSubmitting = true
        Task {
            await store.respondToPermission(request, decision: decision, scope: selectedScope, reason: denyReason)
            isSubmitting = false
        }
    }
}
