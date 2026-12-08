import SwiftUI

struct ActivityDashboardView: View {
    @EnvironmentObject var store: CursorRemoteStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.pitchBlack.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        dynamicIslandCard
                        if !store.pendingPermissions.isEmpty {
                            pendingApprovalsSection
                        }
                        ongoingTasksSection
                        productivitySection
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Live Mission Control")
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

    private var dynamicIslandCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Dynamic Island & Live Widgets", systemImage: "platter.filled.top.and.arrow.up.iphone")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(store.accentColor)
                Spacer()
                Text(store.liveActivity.isLiveActivityRunning ? "ACTIVE" : "READY")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(store.liveActivity.isLiveActivityRunning ? OLEDTheme.pitchBlack : OLEDTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(store.liveActivity.isLiveActivityRunning ? store.accentColor : OLEDTheme.surfaceElevated)
                    .clipShape(Capsule())
            }
            Text("Real-time task progress and interactive Approve / Deny buttons automatically sync to your Dynamic Island, Lock Screen, StandBy, and Home Screen widgets.")
                .font(.system(size: 13))
                .foregroundStyle(OLEDTheme.textSecondary)

            HStack(spacing: 10) {
                Button {
                    if let first = store.liveSnapshots.first {
                        store.upsertLiveSnapshot(first)
                        store.showToast("Live Activity pushed to Dynamic Island & Widgets.")
                    }
                } label: {
                    Label("Start Live Activity", systemImage: "bolt.fill")
                        .font(.system(size: 13, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(OLEDTheme.pitchBlack)
                        .background(store.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 11))
                }

                Button {
                    store.triggerDemoApproval()
                } label: {
                    Label("Test Approval", systemImage: "exclamationmark.shield")
                        .font(.system(size: 13, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(OLEDTheme.signalAmber)
                        .background(OLEDTheme.signalAmber.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 11))
                        .overlay(RoundedRectangle(cornerRadius: 11).stroke(OLEDTheme.signalAmber.opacity(0.35), lineWidth: 1))
                }
            }
        }
        .padding(16)
        .oledCard(borderColor: store.accentColor.opacity(0.35))
    }

    private var pendingApprovalsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PENDING PERMISSIONS (\(store.pendingPermissions.count))")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(OLEDTheme.signalAmber)

            ForEach(store.pendingPermissions) { req in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(req.title)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(OLEDTheme.textPrimary)
                        Spacer()
                        Text(req.riskLevel.label)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(OLEDTheme.riskColor(for: req.riskLevel))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(OLEDTheme.riskColor(for: req.riskLevel).opacity(0.14))
                            .clipShape(Capsule())
                    }
                    if let cmd = req.commandOrDiff {
                        Text(cmd)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textSecondary)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(OLEDTheme.pitchBlack)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    HStack(spacing: 8) {
                        Button {
                            store.respondToPermission(req, decision: .approve)
                        } label: {
                            Label("Approve", systemImage: req.requiresBiometric ? "faceid" : "checkmark")
                                .font(.system(size: 13, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .foregroundStyle(OLEDTheme.pitchBlack)
                                .background(store.accentColor)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        Button {
                            store.respondToPermission(req, decision: .deny)
                        } label: {
                            Text("Deny")
                                .font(.system(size: 13, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .foregroundStyle(OLEDTheme.crimson)
                                .background(OLEDTheme.crimson.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
                .padding(14)
                .oledCard(borderColor: OLEDTheme.signalAmber.opacity(0.45))
            }
        }
    }

    private var ongoingTasksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ONGOING & RECENT TASKS")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(OLEDTheme.textSecondary)

            ForEach(store.liveSnapshots) { snap in
                let tint = OLEDTheme.statusColor(for: snap.status, accent: store.accentColor)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Circle().fill(tint).frame(width: 8, height: 8)
                        Text(snap.workspaceName)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(OLEDTheme.textPrimary)
                        Spacer()
                        Text(snap.status.label)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(tint)
                    }
                    Text(snap.currentStep)
                        .font(.system(size: 13))
                        .foregroundStyle(OLEDTheme.textSecondary)
                    ProgressView(value: snap.progress)
                        .tint(tint)
                    HStack {
                        Text(snap.modelName)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textMuted)
                        Spacer()
                        Text("\(Int(snap.progress * 100))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textMuted)
                    }
                }
                .padding(14)
                .oledCard()
            }
        }
    }

    private var productivitySection: some View {
        HStack(spacing: 12) {
            metricCard(title: "TASKS SHIPPED", value: "\(store.tasksCompletedCount)", color: store.accentColor)
            metricCard(title: "AVG APPROVAL", value: String(format: "%.1fs", store.avgApprovalSeconds), color: OLEDTheme.textPrimary)
        }
    }

    private func metricCard(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(OLEDTheme.textMuted)
            Text(value)
                .font(.system(size: 24, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .oledCard()
    }
}
