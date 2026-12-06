// design-ok-file:
import SwiftUI
import WidgetKit
import ActivityKit

struct DarvisWidgetEntry: TimelineEntry {
    var date: Date
    var snapshot: WidgetSnapshot
}

struct DarvisWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> DarvisWidgetEntry {
        DarvisWidgetEntry(date: .now, snapshot: .empty)
    }

    func getSnapshot(in context: Context, completion: @escaping (DarvisWidgetEntry) -> Void) {
        completion(DarvisWidgetEntry(date: .now, snapshot: WidgetSnapshotStore.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<DarvisWidgetEntry>) -> Void) {
        let now = Date(), snapshot = WidgetSnapshotStore.read()
        var entries = [DarvisWidgetEntry(date: now, snapshot: snapshot)]
        if let synced = snapshot.lastSyncedAt, synced.addingTimeInterval(15 * 60) > now {
            entries.append(DarvisWidgetEntry(date: synced.addingTimeInterval(15 * 60), snapshot: snapshot))
        }
        for end in snapshot.usageLineEnds(after: now) + snapshot.dasksLineEnds(after: now) {
            entries.append(DarvisWidgetEntry(date: end, snapshot: snapshot))
        }
        entries.sort { $0.date < $1.date }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(30 * 60))))
    }
}

struct DarvisWidgetView: View {
    let entry: DarvisWidgetEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        DarvisWidgetContent(entry: entry, family: family)
            .widgetURL(WidgetRoute(destination: .open, computerID: entry.snapshot.computerID).url)
            .containerBackground(.background, for: .widget)
    }
}

struct DarvisWidgetContent: View {
    let entry: DarvisWidgetEntry
    let family: WidgetFamily
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .headline) private var compactStatusSize: CGFloat = 17
    @ScaledMetric(relativeTo: .caption2) private var compactTimeSize: CGFloat = 11

    private var accent: Color { .primary }

    var body: some View {
        Group {
            if typeSize >= .xxxLarge {
                accessibleContent
            } else {
                ViewThatFits(in: .vertical) {
                    content(showTitle: true)
                    content(showTitle: false)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var accessibleContent: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                Text(compactStatus).font(.system(size: min(compactStatusSize, 32), weight: .medium)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(entry.snapshot.statusLabel(at: entry.date))
                    .privacySensitive()
                Spacer(minLength: 0)
                if let date = entry.snapshot.lastSyncedAt, entry.snapshot.hasRealSync {
                    Text("확인 \(date.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: min(compactTimeSize, 18))).lineLimit(1)
                        .accessibilityLabel("마지막 확인 \(date.formatted(date: .abbreviated, time: .shortened))")
                        .privacySensitive()
                } else if entry.snapshot.lastSyncedAt != nil {
                    Text("확인 없음 · 앱 열기")
                        .font(.system(size: min(compactTimeSize, 18))).lineLimit(1)
                }
            }
            if family == .systemMedium {
                Spacer(minLength: 0)
                Link(destination: WidgetRoute(destination: .compose, computerID: entry.snapshot.computerID).url) {
                    Image(systemName: "square.and.pencil").font(.title3)
                        .frame(width: 52, height: 52)
                }
                .buttonStyle(.bordered).tint(accent).widgetAccentable()
                .accessibilityLabel("새로 쓰기")
                .accessibilityHint("Darvis 입력창을 엽니다.")
            }
        }
    }

    private var compactStatus: String {
        switch entry.snapshot.statusLabel(at: entry.date) {
        case "Mac을 연결해 주세요": return "Mac 연결"
        case "앱에서 상태 확인": return "앱에서 확인"
        case "첫 요청을 보내 보세요": return "새로 쓰기"
        default: return entry.snapshot.statusLabel(at: entry.date)
        }
    }

    private func content(showTitle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if family == .systemMedium, let name = entry.snapshot.computerName {
                Text(name).font(.caption).lineLimit(1).privacySensitive()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.snapshot.statusLabel(at: entry.date))
                    .font(.headline).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .privacySensitive()
                if showTitle, let title = entry.snapshot.taskTitle {
                    Text(title).font(.caption).lineLimit(1).privacySensitive()
                }
                if let usage = entry.snapshot.usageLine(at: entry.date) {
                    Label(usage, systemImage: "gauge.with.dots.needle.67percent")
                        .font(.caption2).lineLimit(1).foregroundStyle(.secondary)
                } else if let quota = entry.snapshot.dasksQuotaDisplayLine(at: entry.date) {
                    Label(quota, systemImage: "gauge.with.dots.needle.67percent")
                        .font(.caption2).lineLimit(1).foregroundStyle(.secondary)
                }
                if let dasks = entry.snapshot.dasksSummaryLine(at: entry.date) {
                    Label(dasks, systemImage: "checklist")
                        .font(.caption2).lineLimit(1).foregroundStyle(.secondary)
                        .privacySensitive()
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 8) {
                freshness
                if family == .systemMedium {
                    Spacer(minLength: 0)
                    Link(destination: WidgetRoute(destination: .compose, computerID: entry.snapshot.computerID).url) {
                        Label("새로 쓰기", systemImage: "square.and.pencil")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 12).frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(accent)
                    .widgetAccentable()
                    .accessibilityHint("Darvis 입력창을 엽니다. 전송하거나 녹음을 시작하지 않습니다.")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var freshness: some View {
        if let date = entry.snapshot.lastSyncedAt, entry.snapshot.hasRealSync {
            Text("확인 \(date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened))").monospacedDigit()
                .font(.caption2).lineLimit(1)
                .accessibilityLabel("마지막 확인 \(date.formatted(date: .abbreviated, time: .shortened))")
                .privacySensitive()
        } else if entry.snapshot.lastSyncedAt != nil {
            Text("확인 없음 · 앱 열기").font(.caption2)
        }
    }
}

@main
struct DarvisWidgets: WidgetBundle {
    var body: some Widget {
        DarvisStatusWidget()
        DarvisTaskActivityWidget()
    }
}

struct DarvisStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.kind, provider: DarvisWidgetProvider()) { entry in
            DarvisWidgetView(entry: entry)
        }
        .configurationDisplayName("Darvis")
        .description("앱에서 마지막으로 확인한 작업 상태와 요청 바로가기")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct DarvisTaskActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DarvisTaskActivityAttributes.self) { context in
            DarvisTaskActivityLockView(state: context.state)
                .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        Text(context.state.label).font(.headline).lineLimit(1)
                    } icon: {
                        DarvisTaskLight(light: context.state.light)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 6) {
                        if let waiting = context.state.waitingBadge {
                            Text(verbatim: waiting)
                                .font(.caption.weight(.bold)).monospacedDigit()
                                .foregroundStyle(.black)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color(red: 1, green: 193/255, blue: 108/255)))
                        }
                        if let count = context.state.count {
                            Text(count).font(.headline).monospacedDigit().lineLimit(1)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 8) {
                        Text(context.state.word).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        if context.state.light == .needsYou || context.state.waitingBadge != nil {
                            Link(destination: WidgetRoute(destination: .open, computerID: nil).url) {
                                Text("열기")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 4)
                                    .background(Capsule().fill(.primary))
                                    .foregroundStyle(.background)
                            }
                        }
                    }
                }
            } compactLeading: {
                DarvisTaskLight(light: context.state.waitingBadge != nil ? .needsYou : context.state.light)
            } compactTrailing: {
                if let waiting = context.state.waitingBadge {
                    Text(verbatim: waiting)
                        .font(.caption.weight(.bold)).monospacedDigit().lineLimit(1)
                        .foregroundStyle(Color(red: 1, green: 193/255, blue: 108/255))
                } else {
                    Text(context.state.count ?? context.state.word).font(.caption).monospacedDigit().lineLimit(1)
                }
            } minimal: {
                DarvisTaskLight(light: context.state.waitingBadge != nil ? .needsYou : context.state.light)
            }
        }
    }
}

struct DarvisTaskActivityLockView: View {
    let state: DarvisTaskActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            DarvisTaskLight(light: state.waitingBadge != nil ? .needsYou : state.light)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(state.label).font(.headline).lineLimit(1)
                    if let waiting = state.waitingBadge {
                        Text(verbatim: "결재함 · \(waiting)")
                            .font(.caption.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(Color(red: 1, green: 193/255, blue: 108/255))
                    }
                }
                Text(state.word).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if state.light == .needsYou || state.waitingBadge != nil {
                Link(destination: WidgetRoute(destination: .open, computerID: nil).url) {
                    Text("열기")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(.primary))
                        .foregroundStyle(.background)
                }
            } else if let count = state.count {
                Text(count).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1)
                    .accessibilityLabel("계획 \(state.done ?? 0)개 완료, 전체 \(state.total ?? 0)개")
            }
        }
        .padding(16)
        .accessibilityElement(children: .contain)
    }
}

struct DarvisTaskLight: View {
    let light: DarvisTaskActivityAttributes.Light
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Circle().fill(color).frame(width: 10, height: 10).accessibilityHidden(true)
    }

    private var color: Color {
        switch light {
        case .working: return .primary
        case .needsYou: return scheme == .dark ? Color(red: 1, green: 193/255, blue: 108/255) : Color(red: 155/255, green: 91/255, blue: 0)
        case .done: return scheme == .dark ? Color(red: 114/255, green: 217/255, blue: 141/255) : Color(red: 40/255, green: 122/255, blue: 65/255)
        case .failed: return .red
        }
    }
}
