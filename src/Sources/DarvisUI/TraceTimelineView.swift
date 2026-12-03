import SwiftUI
import DarvisCore

struct TraceTimelineDisclosure: View {
    let taskID: UUID
    let updatedAt: Date
    @State private var open = false
    @State private var timeline: TraceTimeline?
    @State private var loaded = false
    @State private var selected: Int?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            content.darvisPadding(.top, .compact)
        } label: {
            Text("실행 기록 · 개발용")
        }
        .task(id: open ? updatedAt : nil) {
            guard open else { return }
            let id = taskID
            let read = await Task.detached(priority: .utility) { TraceTimeline.load(task: id) }.value
            timeline = read; loaded = true
            if let read, selected == nil || !read.spans.contains(where: { $0.id == selected }) {
                selected = (read.spans.first { $0.lane == .approval } ?? read.spans.max { $0.end - $0.start < $1.end - $1.start })?.id
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let timeline {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                HStack(spacing: DarvisSpace.compact.value) {
                    chip("줄 \(timeline.lines)개")
                    chip(timeline.violations.isEmpty ? "규칙 OK" : "규칙 위반 \(timeline.violations.count)",
                         tint: timeline.violations.isEmpty ? DarvisTheme.success(for: scheme) : DarvisTheme.error(for: scheme))
                    chip(TraceTimeline.clock(timeline.duration))
                }
                ForEach(TraceTimeline.Lane.allCases, id: \.self) { laneRow($0, timeline) }
                HStack {
                    Text(verbatim: "0:00"); Spacer(); Text(verbatim: TraceTimeline.clock(timeline.duration))
                }
                .font(.caption2.monospacedDigit()).foregroundStyle(.darvisSecondary).padding(.leading, 44)  // design-ok:
                if let span = timeline.spans.first(where: { $0.id == selected }) {
                    Text(verbatim: span.detail)
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .darvisPadding(.compact).darvisFieldSurface()
                }
                if let violation = timeline.violations.first {
                    Text(verbatim: violation.description).font(.caption).foregroundStyle(DarvisTheme.error(for: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if loaded {
            Text("실행 기록 없음 · 기록을 켠 뒤 시작한 작업만").font(.caption).foregroundStyle(.darvisSecondary)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func laneRow(_ lane: TraceTimeline.Lane, _ timeline: TraceTimeline) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text(verbatim: lane.rawValue).font(.caption2).foregroundStyle(.darvisSecondary).frame(width: 36, alignment: .leading)
            GeometryReader { geometry in
                let width = geometry.size.width
                let scale = timeline.duration > 0 ? width / timeline.duration : 0
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: DarvisRadius.chip.value).fill(Color.primary.opacity(0.04))
                    ForEach(timeline.spans.filter { $0.lane == lane }) { span in
                        let x = min(width - 4, span.start * scale)
                        let barWidth = max(4, min(width - x, (span.end - span.start) * scale))
                        Button { selected = span.id } label: {
                            RoundedRectangle(cornerRadius: DarvisRadius.chip.value).fill(color(span))
                                .overlay(RoundedRectangle(cornerRadius: DarvisRadius.chip.value).strokeBorder(Color.primary, lineWidth: selected == span.id ? 1.5 : 0))
                                .frame(width: barWidth, height: 10)
                        }
                        .buttonStyle(.plain)
                        .help(span.detail)
                        .accessibilityLabel("\(lane.rawValue) \(span.title) \(TraceTimeline.clock(span.start))")
                        .offset(x: x)
                    }
                }
            }
            .frame(height: 16)
        }
    }

    private func color(_ span: TraceTimeline.Span) -> Color {
        if span.failed { return DarvisTheme.error(for: scheme) }
        return DarvisTheme.accent(for: scheme).opacity(span.open ? 0.35 : 0.6)
    }

    private func chip(_ text: String, tint: Color? = nil) -> some View {
        Text(verbatim: text).font(.caption2.monospacedDigit())
            .foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
            .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
            .background(Color.primary.opacity(0.06), in: Capsule())
    }
}
