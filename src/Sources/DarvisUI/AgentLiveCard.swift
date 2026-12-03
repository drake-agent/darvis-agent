import SwiftUI
import DarvisCore

package struct AgentLiveCard: View {
    let task: TaskRecord
    let showsStateWord: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || forcedReduceMotion }
    package init(task: TaskRecord, showsStateWord: Bool? = nil) {
        self.task = task
        self.showsStateWord = showsStateWord ?? (task.status == .running)
    }

    private var steps: [AgentStep] { task.steps ?? [] }
    private var running: Bool { !task.status.isTerminal }
    private var waiting: Bool { task.status.waitingTitle != nil }

    @AppStorage(AgentWorkCard.setting) private var detailed: Bool

    package var body: some View {
        if let mode = AgentWorkCard.modeLabel(task.agentMode) {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                ModeChip(text: mode)
                styled
                instructionRows
            }
        } else if Self.showsInstructionChanges(task) {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                styled
                instructionRows
            }
        } else {
            styled
        }
    }

    package static func showsInstructionChanges(_ task: TaskRecord) -> Bool {
        #if os(macOS)
        task.status.isTerminal && task.instructionChanges?.isEmpty == false
        #else
        false
        #endif
    }

    @ViewBuilder private var instructionRows: some View {
        if Self.showsInstructionChanges(task), let changes = task.instructionChanges { InstructionChangeRows(changes: changes) }
    }

    private var styled: some View {
        let style = AgentWorkCard.style(task, detailed: detailed)
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            AgentWorkHeader(task: task, showsStateWord: showsStateWord)
            let team = TeamRun.steps(task)
            if !team.isEmpty { TeamRunSteps(steps: team) }
            switch style {
            case .simple: EmptyView()
            case .plan: planBody
            case .steps, .legacy: stepsBody
            }
        }
    }

    @ViewBuilder private var narration: some View {
        if task.status != .completed, let narration = AgentWorkCard.narration(task) {
            AgentNarrationBox(narration: narration, done: false)
        }
    }

    private var planBody: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            narration
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                ForEach(AgentWorkCard.rows(task)) { AgentPlanRow(row: $0) }
            }
            let current = running && AgentWorkCard.rows(task).contains(where: { $0.mark == .now }) ? AgentLiveLine.currentStep(steps) : nil
            if let current { toolBox(current) }
            if let history = AgentWorkCard.history(task, currentShown: current != nil) { AgentToolHistory(task: task, history: history) }
        }
    }

    private var stepsBody: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            narration
            if running {
                if let current = steps.last {
                    trail
                    toolBox(current)
                } else if !(task.activity ?? task.progress).isEmpty,
                          task.activity != nil || task.progress != TaskRecord.receivedProgress {
                    Text(verbatim: task.activity ?? task.progress)
                        .font(.caption)
                        .foregroundStyle(.darvisSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityLabel("지금 하는 일: \(task.activity ?? task.progress)")
                }
            } else if let history = AgentWorkCard.history(task) {
                AgentToolHistory(task: task, history: history)
            }
        }
    }

    private func toolBox(_ current: AgentStep) -> some View {
        AgentNowCard(step: current, waiting: waiting)
            .id(current.id)
            .transition(Self.swap(reduceMotion))
            .animation(reduceMotion ? DarvisNotchMotion.reducedFade : DarvisNotchMotion.swapTiming, value: current.id)
    }

    private var trail: some View {
        let shown = Array(steps.dropLast().suffix(4))
        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            let total = task.stepSummary?.count ?? steps.count
            if total - 1 > shown.count {
                Text(verbatim: "+\(total - 1 - shown.count) 단계").font(.liveCardSmall).foregroundStyle(.darvisSecondary)
            }
            ForEach(shown) { step in
                let state = step.state ?? (step.id == steps.last?.id ? .running : .done)
                let isNow = state == .running
                HStack(spacing: DarvisSpace.compact.value) {
                    Image(systemName: isNow ? AgentStepMark.now : (state == .failed ? "xmark" : "checkmark"))
                        .font(.liveCardSmall).imageScale(.small)
                        .foregroundStyle(isNow ? DarvisTheme.accent(for: colorScheme)
                                         : (state == .failed ? DarvisTheme.error(for: colorScheme) : .secondary))
                        .frame(width: 12)
                    Text(verbatim: Self.label(step))
                        .font(.caption.weight(isNow ? .semibold : .regular))
                        .foregroundStyle(isNow ? AnyShapeStyle(.primary) : AnyShapeStyle(.darvisSecondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .transition(Self.swap(reduceMotion))
                .accessibilityElement(children: .combine)
                .accessibilityLabel((isNow ? "\(StatusWord.working): " : (state == .failed ? "\(StatusWord.failed): " : "\(StatusWord.done): ")) + Self.label(step))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    package static func label(_ step: AgentStep) -> String {
        let verb = Self.verb(step)
        return step.detail.isEmpty ? verb : "\(verb) · \(step.detail)"
    }

    static func verb(_ step: AgentStep) -> String {
        let verb: String
        switch step.kind {
        case .read: verb = "읽기"
        case .search: verb = "찾기"
        case .edit: verb = "고치기"
        case .write: verb = "새 파일"
        case .run: verb = "실행"
        case .web: verb = "웹"
        case .other: verb = step.tool
        }
        return verb
    }

    package static func swap(_ reduceMotion: Bool) -> AnyTransition { DarvisNotchMotion.swap(reduceMotion: reduceMotion) }

    package static func elapsed(_ seconds: TimeInterval) -> String { ElapsedClock.text(seconds) }
}

private struct ElapsedText: View {
    let since: Date
    let until: Date?
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || forcedReduceMotion }
    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            let seconds = Int((until ?? context.date).timeIntervalSince(since))
            Text(verbatim: AgentLiveCard.elapsed(TimeInterval(seconds)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.darvisSecondary)
                .contentTransition(reduceMotion ? .identity : .numericText(countsDown: false))
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: seconds)
        }
        .accessibilityLabel("경과 시간")
    }
}

struct LineCounts: View {
    let added: Int
    let removed: Int
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        HStack(spacing: DarvisSpace.tight.value) {
            Text(verbatim: "+\(added)").foregroundStyle(DarvisTheme.success(for: colorScheme))
            Text(verbatim: "−\(removed)").foregroundStyle(DarvisTheme.error(for: colorScheme))
        }
        .font(.caption.monospacedDigit().weight(.medium))
        .accessibilityLabel("\(added)줄 추가, \(removed)줄 삭제")
    }
}

private struct AgentNowCard: View {
    let step: AgentStep
    let waiting: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Image(systemName: waiting ? "exclamationmark.circle.fill" : symbol)
                    .font(.caption)
                    .foregroundStyle(waiting ? DarvisTheme.attention(for: colorScheme) : DarvisTheme.accent(for: colorScheme))
                Text(verbatim: title).font(.caption.weight(.medium))
                Spacer(minLength: 0)
                if step.kind == .edit || step.kind == .write, let added = step.added {
                    LineCounts(added: added, removed: step.removed ?? 0)
                }
            }
            detail
        }
        .darvisPadding(.regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DarvisTheme.accent(for: colorScheme).opacity(0.07), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("지금 하는 일: \(AgentLiveCard.label(step))")
    }

    @ViewBuilder private var detail: some View {
        switch step.kind {
        case .run:
            Text(verbatim: step.detail.isEmpty ? step.tool : step.detail)
                .font(.caption.monospaced())
                .foregroundStyle(.darvisSecondary)
                .lineLimit(2)
                .truncationMode(.tail)
        case .read where !waiting:
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                fileName
                ProgressView().progressViewStyle(.linear).controlSize(.mini).tint(DarvisTheme.accent(for: colorScheme))
            }
        default:
            if !step.detail.isEmpty { fileName }
        }
    }

    private var fileName: some View {
        Text(verbatim: step.detail)
            .font(.caption.monospaced())
            .foregroundStyle(.darvisSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var symbol: String {
        switch step.kind {
        case .read: return "doc.text"
        case .search: return "magnifyingglass"
        case .edit: return "pencil"
        case .write: return "doc.badge.plus"
        case .run: return "terminal"
        case .web: return "globe"
        case .other: return "gearshape"
        }
    }

    private var title: String {
        if waiting { return AgentLiveCard.verb(step) }
        switch step.kind {
        case .read: return "파일 읽는 중"
        case .search: return "찾는 중"
        case .edit: return "고치는 중"
        case .write: return "새 파일 쓰는 중"
        case .run: return "실행 중"
        case .web: return "웹 보는 중"
        case .other: return step.tool
        }
    }
}

private struct AgentWorkHeader: View {
    let task: TaskRecord
    let showsStateWord: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || forcedReduceMotion }

    var body: some View {
        let measure = AgentWorkCard.measure(task)
        HStack(spacing: DarvisSpace.compact.value) {
            AgentGlyph(kind: task.kind)
            HStack(spacing: 0) {
                if task.status.isTerminal {
                    Text(verbatim: (measure.isEmpty ? "" : measure + " · ") + AgentLiveCard.elapsed(AgentWorkCard.elapsed(task)))
                        .font(.caption.monospacedDigit()).foregroundStyle(.darvisSecondary)
                } else {
                    if showsStateWord {
                        Text(verbatim: task.status.title + " · ")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                    ElapsedText(since: task.createdAt, until: nil)
                    if !measure.isEmpty {
                        Text(verbatim: " · " + measure).font(.caption.monospacedDigit()).foregroundStyle(.darvisSecondary)
                    }
                }
            }
            .fixedSize()
            if task.status.isTerminal {
                let counts = AgentWorkCard.lineCounts(task)
                if counts.added + counts.removed > 0 { LineCounts(added: counts.added, removed: counts.removed) }
            }
            if let progress = AgentWorkCard.progress(task) {
                PlanBar(fraction: progress.fraction,
                        fill: task.status == .completed ? DarvisTheme.success(for: colorScheme)
                            : (task.status == .failed ? DarvisTheme.error(for: colorScheme) : DarvisTheme.accent(for: colorScheme)))
                    .frame(maxWidth: 200)
                    .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: progress.fraction)
                    .accessibilityLabel("진행 \(progress.text)")
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PlanBar: View {
    let fraction: Double
    let fill: Color
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(fill).frame(width: max(4, proxy.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 4)
    }
}

private struct AgentNarrationBox: View {
    let narration: AgentWorkCard.Narration
    let done: Bool
    @Environment(\.colorScheme) private var colorScheme
    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text(verbatim: done ? narration.text : "“\(narration.text)”")
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DarvisTheme.accent(for: colorScheme).opacity(0.07), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(narration.title) \(narration.text)")
    }
}

private struct AgentPlanRow: View {
    let row: AgentWorkCard.Row
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
            Image(systemName: symbol)
                .font(.liveCardSmall).imageScale(.small)
                .foregroundStyle(tint)
                .frame(width: 12)
            Text(verbatim: row.text)
                .font(.callout.weight(row.mark == .now ? .semibold : row.mark == .failed ? .medium : .regular))
                .foregroundStyle(textStyle)
                .lineLimit(2)
                .layoutPriority(1)
            if let sub = row.sub, row.mark != .now {
                Spacer(minLength: 8)
                Text(verbatim: sub)
                    .font(.caption.monospaced())
                    .foregroundStyle(row.mark == .failed ? AnyShapeStyle(DarvisTheme.error(for: colorScheme)) : AnyShapeStyle(.darvisSecondary))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityPrefix + row.text + (row.sub.map { ". \($0)" } ?? ""))
    }

    private var symbol: String {
        switch row.mark {
        case .done: return "checkmark"
        case .now: return AgentStepMark.now
        case .pending: return "circle"
        case .failed: return "xmark"
        }
    }
    private var tint: Color {
        switch row.mark {
        case .done: return .secondary
        case .now: return DarvisTheme.accent(for: colorScheme)
        case .pending: return .secondary
        case .failed: return DarvisTheme.error(for: colorScheme)
        }
    }
    private var textStyle: Color {
        switch row.mark {
        case .done: return .secondary
        case .now: return .primary
        case .pending: return .secondary
        case .failed: return DarvisTheme.error(for: colorScheme)
        }
    }
    private var accessibilityPrefix: String {
        switch row.mark {
        case .done: return "\(StatusWord.done): "
        case .now: return "\(StatusWord.working): "
        case .pending: return "할 일: "
        case .failed: return "실패: "
        }
    }
}

private struct AgentToolHistory: View {
    let task: TaskRecord
    let history: AgentWorkCard.History
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                ForEach(task.steps ?? []) { step in
                    HStack(spacing: DarvisSpace.compact.value) {
                        Image(systemName: step.state == .failed ? "xmark" : (step.state == .running ? AgentStepMark.now : "checkmark"))
                            .font(.liveCardSmall).imageScale(.small)
                            .foregroundStyle(step.state == .failed ? DarvisTheme.error(for: colorScheme) : .secondary)
                            .frame(width: 12)
                        Text(verbatim: AgentLiveCard.label(step))
                            .font(.caption).foregroundStyle(.darvisSecondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            .darvisPadding(.top, .tight)
        } label: {
            Text(verbatim: history.title)
                .font(.caption).foregroundStyle(.darvisSecondary)
                .lineLimit(1).truncationMode(.tail)
        }
        .tint(.secondary)
    }
}

private struct TeamRunSteps: View {
    let steps: [TeamRun.Step]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            ForEach(steps) { step in
                HStack(spacing: DarvisSpace.hairline.value) {
                    if let symbol = symbol(step.mark) {
                        Image(systemName: symbol).font(.liveCardSmall).imageScale(.small).foregroundStyle(tint(step.mark))
                    }
                    Text(verbatim: step.word)
                        .font(.caption.weight(step.mark == .now ? .semibold : .regular))
                        .foregroundStyle(step.mark == .now || step.mark == .failed ? AnyShapeStyle(.primary) : AnyShapeStyle(.darvisSecondary))
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(label(step))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func symbol(_ mark: TeamRun.Mark) -> String? {
        switch mark {
        case .done: "checkmark"
        case .now: AgentStepMark.now
        case .failed: "xmark"
        case .skipped: "minus"
        case .pending: nil
        }
    }

    private func tint(_ mark: TeamRun.Mark) -> Color {
        switch mark {
        case .now: DarvisTheme.accent(for: colorScheme)
        case .failed: DarvisTheme.error(for: colorScheme)
        default: .secondary
        }
    }

    private func label(_ step: TeamRun.Step) -> String {
        switch step.mark {
        case .done: "\(StatusWord.done): \(step.word)"
        case .now: "\(StatusWord.working): \(step.word)"
        case .failed: "\(StatusWord.failed): \(step.word)"
        case .skipped: "건너뜀: \(step.word)"
        case .pending: "\(StatusWord.waiting): \(step.word)"
        }
    }
}

private enum AgentStepMark {
    static let now = "arrowtriangle.right.fill"
}

private struct ModeChip: View {
    let text: String
    var body: some View {
        Text(verbatim: text)
            .font(Font.liveCardSmall.weight(.medium))
            .foregroundStyle(.darvisSecondary)
            .darvisPadding(.horizontal, .compact)
            .darvisPadding(.vertical, .hairline)
            .overlay(Capsule().strokeBorder(.secondary.opacity(0.5), lineWidth: 1))
            .fixedSize()
            .accessibilityLabel("\(text) 모드 · 읽기 전용")
    }
}

private extension Font {
    static var liveCardSmall: Font {
        #if os(macOS)
        .callout
        #else
        .caption2
        #endif
    }
}
