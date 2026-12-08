import WidgetKit
import SwiftUI
import ActivityKit
import AppIntents

@main
struct CursorRemoteWidgetBundle: WidgetBundle {
    var body: some Widget {
        CursorRemoteHomeWidget()
        CursorRemoteLiveActivityWidget()
    }
}

struct CursorRemoteTimelineEntry: TimelineEntry {
    let date: Date
    let hostName: String
    let isOnline: Bool
    let snapshots: [LiveActivitySnapshot]

    var pendingCount: Int {
        snapshots.filter { $0.pendingApproval != nil || $0.status == .awaitingApproval }.count
    }

    var activeCount: Int {
        snapshots.filter { $0.status == .thinking || $0.status == .streaming || $0.status == .runningTool || $0.status == .awaitingApproval }.count
    }
}

struct CursorRemoteTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> CursorRemoteTimelineEntry {
        CursorRemoteTimelineEntry(date: Date(), hostName: "Workstation", isOnline: true, snapshots: SharedStateBridge.sampleSnapshots())
    }

    func getSnapshot(in context: Context, completion: @escaping (CursorRemoteTimelineEntry) -> Void) {
        completion(currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CursorRemoteTimelineEntry>) -> Void) {
        let entry = currentEntry()
        let refresh = Calendar.current.date(byAdding: .minute, value: 5, to: Date()) ?? Date().addingTimeInterval(300)
        completion(Timeline(entries: [entry], policy: .after(refresh)))
    }

    private func currentEntry() -> CursorRemoteTimelineEntry {
        CursorRemoteTimelineEntry(
            date: Date(),
            hostName: SharedStateBridge.hostName(),
            isOnline: SharedStateBridge.isHostOnline(),
            snapshots: SharedStateBridge.loadSnapshots()
        )
    }
}

struct CursorRemoteHomeWidget: Widget {
    let kind: String = "CursorRemoteHomeWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CursorRemoteTimelineProvider()) { entry in
            CursorRemoteWidgetView(entry: entry)
                .containerBackground(OLEDTheme.pitchBlack, for: .widget)
        }
        .configurationDisplayName("Cursor Remote Mission Control")
        .description("Track live Cursor IDE tasks and approve or deny permissions right from your Home Screen or Lock Screen.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
    }
}

struct CursorRemoteWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CursorRemoteTimelineEntry

    var body: some View {
        switch family {
        case .systemSmall:
            smallView
        case .systemMedium:
            mediumView
        case .systemLarge:
            largeView
        case .accessoryCircular:
            circularLockView
        case .accessoryRectangular:
            rectangularLockView
        default:
            smallView
        }
    }

    private var smallView: some View {
        let first = entry.snapshots.first
        let needsApproval = entry.pendingCount > 0
        let accent = needsApproval ? OLEDTheme.signalAmber : OLEDTheme.bioMint

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(entry.isOnline ? accent : OLEDTheme.crimson).frame(width: 8, height: 8)
                Text(needsApproval ? "APPROVAL" : "CURSOR")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(accent)
                Spacer()
                Text("\(entry.activeCount)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(OLEDTheme.textPrimary)
            }
            Spacer()
            Text(first?.workspaceName ?? entry.hostName)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(OLEDTheme.textPrimary)
                .lineLimit(1)
            Text(first?.currentStep ?? "All tasks idle")
                .font(.system(size: 11))
                .foregroundStyle(OLEDTheme.textSecondary)
                .lineLimit(2)
            ProgressView(value: first?.progress ?? 1.0)
                .tint(accent)
        }
        .widgetURL(URL(string: needsApproval ? "cursorremote://approvals" : "cursorremote://voice"))
    }

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle().fill(entry.isOnline ? OLEDTheme.bioMint : OLEDTheme.crimson).frame(width: 7, height: 7)
                Text(entry.hostName)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(OLEDTheme.textPrimary)
                Spacer()
                if entry.pendingCount > 0 {
                    Text("\(entry.pendingCount) APPROVAL")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(OLEDTheme.pitchBlack)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(OLEDTheme.signalAmber)
                        .clipShape(Capsule())
                }
            }
            ForEach(entry.snapshots.prefix(3)) { snap in
                let tint = OLEDTheme.statusColor(for: snap.status)
                HStack(spacing: 8) {
                    Circle().fill(tint).frame(width: 6, height: 6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(snap.workspaceName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .lineLimit(1)
                        Text(snap.currentStep)
                            .font(.system(size: 10.5))
                            .foregroundStyle(OLEDTheme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if let req = snap.pendingApproval {
                        Button(intent: ApprovePermissionIntent(requestId: req.requestId)) {
                            Text("Approve")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(OLEDTheme.pitchBlack)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(OLEDTheme.bioMint)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("\(Int(snap.progress * 100))%")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textMuted)
                    }
                }
            }
        }
    }

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle().fill(entry.isOnline ? OLEDTheme.bioMint : OLEDTheme.crimson).frame(width: 8, height: 8)
                Text("CURSOR REMOTE · \(entry.hostName.uppercased())")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(OLEDTheme.textSecondary)
                    .lineLimit(1)
                Spacer()
                Link(destination: URL(string: "cursorremote://voice")!) {
                    Image(systemName: "waveform")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(OLEDTheme.bioMint)
                }
            }

            ForEach(entry.snapshots.prefix(3)) { snap in
                let tint = OLEDTheme.statusColor(for: snap.status)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(snap.workspaceName)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(OLEDTheme.textPrimary)
                        Spacer()
                        Text(snap.modelName)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textMuted)
                    }
                    Text(snap.currentStep)
                        .font(.system(size: 11.5))
                        .foregroundStyle(OLEDTheme.textSecondary)
                        .lineLimit(2)
                    ProgressView(value: snap.progress)
                        .tint(tint)

                    if let req = snap.pendingApproval {
                        HStack(spacing: 8) {
                            Button(intent: ApprovePermissionIntent(requestId: req.requestId)) {
                                Label("Approve", systemImage: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .foregroundStyle(OLEDTheme.pitchBlack)
                                    .background(OLEDTheme.bioMint)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            Button(intent: DenyPermissionIntent(requestId: req.requestId)) {
                                Label("Deny", systemImage: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .foregroundStyle(OLEDTheme.crimson)
                                    .background(OLEDTheme.crimson.opacity(0.18))
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(10)
                .background(OLEDTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(snap.pendingApproval != nil ? OLEDTheme.signalAmber.opacity(0.5) : OLEDTheme.hairline, lineWidth: 1))
            }
            Spacer(minLength: 0)
        }
    }

    private var circularLockView: some View {
        Gauge(value: entry.snapshots.first?.progress ?? 1.0) {
            Image(systemName: entry.pendingCount > 0 ? "exclamationmark.shield" : "chevron.left.forwardslash.chevron.right")
        } currentValueLabel: {
            Text("\(entry.activeCount)")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
        }
        .gaugeStyle(.accessoryCircular)
    }

    private var rectangularLockView: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.pendingCount > 0 ? "Permission Needed" : (entry.snapshots.first?.workspaceName ?? "Cursor Remote"))
                .font(.system(size: 12, weight: .bold))
                .lineLimit(1)
            Text(entry.snapshots.first?.currentStep ?? "Idle")
                .font(.system(size: 11))
                .lineLimit(1)
            ProgressView(value: entry.snapshots.first?.progress ?? 1.0)
        }
    }
}

struct CursorRemoteLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CursorRemoteActivityAttributes.self) { context in
            let state = context.state
            let tint = OLEDTheme.statusColor(for: state.status)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Circle().fill(tint).frame(width: 8, height: 8)
                    Text(context.attributes.workspaceName)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(OLEDTheme.textPrimary)
                    Spacer()
                    Text(state.modelName)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(OLEDTheme.textSecondary)
                }
                Text(state.currentStep)
                    .font(.system(size: 13))
                    .foregroundStyle(OLEDTheme.textPrimary)
                    .lineLimit(2)
                ProgressView(value: state.progress)
                    .tint(tint)

                if let reqId = state.pendingRequestId {
                    HStack(spacing: 8) {
                        Button(intent: ApprovePermissionIntent(requestId: reqId)) {
                            Label("Approve", systemImage: "checkmark.shield.fill")
                                .font(.system(size: 12, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .foregroundStyle(OLEDTheme.pitchBlack)
                                .background(OLEDTheme.bioMint)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        Button(intent: DenyPermissionIntent(requestId: reqId)) {
                            Label("Deny", systemImage: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .foregroundStyle(OLEDTheme.crimson)
                                .background(OLEDTheme.crimson.opacity(0.2))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    HStack {
                        Text("\(state.activeTasksCount) active · \(Int(state.progress * 100))%")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(OLEDTheme.textMuted)
                        Spacer()
                        Button(intent: AbortAgentIntent(sessionId: context.attributes.sessionId)) {
                            Label("Stop", systemImage: "stop.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(OLEDTheme.crimson)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(OLEDTheme.crimson.opacity(0.18))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
            .activityBackgroundTint(OLEDTheme.pitchBlack)
            .activitySystemActionForegroundColor(tint)
        } dynamicIsland: { context in
            let state = context.state
            let tint = OLEDTheme.statusColor(for: state.status)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Circle().fill(tint).frame(width: 8, height: 8)
                        Text(context.attributes.workspaceName)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(Int(state.progress * 100))%")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(tint)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(state.currentStep)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(OLEDTheme.textPrimary)
                            .lineLimit(2)
                        ProgressView(value: state.progress)
                            .tint(tint)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let reqId = state.pendingRequestId {
                        HStack(spacing: 8) {
                            Button(intent: ApprovePermissionIntent(requestId: reqId)) {
                                Label("Approve", systemImage: "checkmark")
                                    .font(.system(size: 12, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .foregroundStyle(OLEDTheme.pitchBlack)
                                    .background(OLEDTheme.bioMint)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            Button(intent: DenyPermissionIntent(requestId: reqId)) {
                                Label("Deny", systemImage: "xmark")
                                    .font(.system(size: 12, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .foregroundStyle(OLEDTheme.crimson)
                                    .background(OLEDTheme.crimson.opacity(0.22))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        HStack {
                            Text(state.modelName)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(OLEDTheme.textSecondary)
                            Spacer()
                            Button(intent: AbortAgentIntent(sessionId: context.attributes.sessionId)) {
                                Label("Stop", systemImage: "stop.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(OLEDTheme.crimson)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(OLEDTheme.crimson.opacity(0.2))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: state.pendingRequestId != nil ? "exclamationmark.shield.fill" : "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(tint)
            } compactTrailing: {
                Text(state.pendingRequestId != nil ? "ASK" : "\(Int(state.progress * 100))%")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(tint)
            } minimal: {
                Image(systemName: state.pendingRequestId != nil ? "exclamationmark.shield.fill" : "bolt.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(tint)
            }
            .keylineTint(tint)
        }
    }
}
