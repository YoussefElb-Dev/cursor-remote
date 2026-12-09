import SwiftUI
import WidgetKit
#if canImport(ActivityKit)
import ActivityKit
#endif

// MARK: - Home Screen Widget Timeline

struct PocketIDETimelineEntry: TimelineEntry {
    let date: Date
    let snapshot: PocketWidgetSnapshot
}

struct PocketIDEProvider: TimelineProvider {
    func placeholder(in context: Context) -> PocketIDETimelineEntry {
        PocketIDETimelineEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (PocketIDETimelineEntry) -> Void) {
        completion(PocketIDETimelineEntry(date: Date(), snapshot: PocketSharedStore.loadSnapshot()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PocketIDETimelineEntry>) -> Void) {
        let entry = PocketIDETimelineEntry(date: Date(), snapshot: PocketSharedStore.loadSnapshot())
        let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date()) ?? Date().addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct PocketIDEWidgetView: View {
    let entry: PocketIDETimelineEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                EditorialStarburst(size: 13, color: PocketTheme.accent)
                Text(entry.snapshot.machineName)
                    .font(PocketTheme.sans(11.5, weight: .medium))
                    .foregroundStyle(PocketTheme.textSecondary)
                    .lineLimit(1)
                Spacer()
                if entry.snapshot.pendingApprovalsCount > 0 {
                    Text("\(entry.snapshot.pendingApprovalsCount)")
                        .font(PocketTheme.mono(10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(PocketTheme.accent)
                        .clipShape(Capsule())
                } else {
                    Circle()
                        .fill(entry.snapshot.connected ? PocketTheme.emerald : PocketTheme.crimson)
                        .frame(width: 6.5, height: 6.5)
                }
            }

            Text(entry.snapshot.activeSessionTitle)
                .font(PocketTheme.serif(15, weight: .medium))
                .foregroundStyle(PocketTheme.textPrimary)
                .lineLimit(2)

            Text(entry.snapshot.lastLine)
                .font(PocketTheme.sans(11.5))
                .foregroundStyle(PocketTheme.textSecondary)
                .lineLimit(2)

            Spacer(minLength: 0)

            HStack {
                Text(entry.snapshot.activeModel)
                    .font(PocketTheme.mono(10, weight: .medium))
                    .foregroundStyle(PocketTheme.accent)
                    .lineLimit(1)
                Spacer()
                Text(entry.snapshot.transportPath)
                    .font(PocketTheme.sans(10.5))
                    .foregroundStyle(PocketTheme.textTertiary)
            }
        }
        .padding(2)
        .containerBackground(PocketTheme.canvas, for: .widget)
    }
}

struct PocketIDEStatusWidget: Widget {
    let kind: String = "PocketIDEStatusWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PocketIDEProvider()) { entry in
            PocketIDEWidgetView(entry: entry)
        }
        .configurationDisplayName("PocketIDE Status")
        .description("Monitor active coding sessions and pending approvals.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Live Activity (Lock Screen & Dynamic Island)

#if canImport(ActivityKit)
@available(iOS 16.2, *)
struct PocketIDELiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PocketIDEActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    EditorialStarburst(size: 14, color: PocketTheme.accent)
                    Text(context.attributes.sessionTitle)
                        .font(PocketTheme.serif(15, weight: .medium))
                        .foregroundStyle(Color(red: 0.96, green: 0.95, blue: 0.93))
                        .lineLimit(1)
                    Spacer()
                    Text("\(context.state.rttMs) ms")
                        .font(PocketTheme.mono(10.5, weight: .medium))
                        .foregroundStyle(PocketTheme.emerald)
                }
                Text(context.state.statusDetail)
                    .font(PocketTheme.sans(12.5))
                    .foregroundStyle(Color(white: 0.72))
                    .lineLimit(2)
                HStack {
                    Text(context.attributes.workspaceName)
                        .font(PocketTheme.sans(11))
                        .foregroundStyle(Color(white: 0.55))
                    Spacer()
                    Text(context.state.modelName)
                        .font(PocketTheme.mono(10.5, weight: .medium))
                        .foregroundStyle(PocketTheme.accent)
                }
            }
            .padding(16)
            .activityBackgroundTint(PocketTheme.terminalCanvas)
            .activitySystemActionForegroundColor(Color(red: 0.96, green: 0.95, blue: 0.93))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        EditorialStarburst(size: 12, color: PocketTheme.accent)
                        Text(context.attributes.workspaceName)
                            .font(PocketTheme.sans(11.5, weight: .medium))
                            .foregroundStyle(Color(red: 0.96, green: 0.95, blue: 0.93))
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.pendingApprovals > 0 {
                        Text("\(context.state.pendingApprovals) Approve")
                            .font(PocketTheme.sans(11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(PocketTheme.accent)
                            .clipShape(Capsule())
                    } else {
                        Text("\(context.state.rttMs)ms")
                            .font(PocketTheme.mono(10.5, weight: .medium))
                            .foregroundStyle(PocketTheme.emerald)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.sessionTitle)
                            .font(PocketTheme.serif(13.5, weight: .medium))
                            .lineLimit(1)
                        Text(context.state.statusDetail)
                            .font(PocketTheme.sans(11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.pendingApprovals > 0 ? "checkmark.shield.fill" : "sparkle")
                    .foregroundStyle(PocketTheme.accent)
            } compactTrailing: {
                Text(context.state.pendingApprovals > 0 ? "\(context.state.pendingApprovals)!" : "\(context.state.rttMs)ms")
                    .font(PocketTheme.mono(10, weight: .semibold))
                    .foregroundStyle(context.state.pendingApprovals > 0 ? PocketTheme.accent : PocketTheme.emerald)
            } minimal: {
                Image(systemName: "sparkle")
                    .foregroundStyle(PocketTheme.accent)
            }
        }
    }
}
#endif

@main
struct PocketIDEWidgetsBundle: WidgetBundle {
    var body: some Widget {
        PocketIDEStatusWidget()
        #if canImport(ActivityKit)
        if #available(iOS 16.2, *) {
            PocketIDELiveActivity()
        }
        #endif
    }
}
