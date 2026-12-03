#if os(macOS)
import SwiftUI
import DarvisCore

package enum CanvasCompare {
    package static func questionID(_ run: CompareRun) -> String { "compare-\(run.id)" }
    package static func answerID(_ entry: CompareRun.Entry) -> String { "answer-\(entry.taskID)" }

    package static func groups(in tasks: [TaskRecord], since: Date) -> [CompareRun] {
        let started = Dictionary(tasks.map { ($0.id, $0.createdAt) }, uniquingKeysWith: { first, _ in first })
        return CompareRun.groups(tasks).filter { run in run.entries.contains { (started[$0.taskID] ?? .distantPast) >= since } }
    }

    package static func excluding(_ agents: [CallCanvasAgent], _ groups: [CompareRun]) -> [CallCanvasAgent] {
        let inBlocks = Set(groups.flatMap { $0.entries.map(\.taskID) })
        return agents.filter { !inBlocks.contains($0.id) }
    }

    package static func canPick(_ run: CompareRun, _ entry: CompareRun.Entry) -> Bool {
        run.synthesis != nil && run.picked == nil && entry.state == .succeeded
    }

    package static func pickLine(_ run: CompareRun, _ entry: CompareRun.Entry) -> String {
        "비교 실행 \(run.id.uuidString)에서 \(entry.label) 결과로 골라 줘 (pick_variant로 기록만 · 다른 결과의 작업 공간 지우기는 compare_pick)" // copy:prompt
    }

    package static func blockSize(_ run: CompareRun) -> CGSize {
        let answers = CGFloat(run.entries.count) * CanvasCompareMetrics.answer.height + CGFloat(max(run.entries.count - 1, 0)) * CallCanvasNodeMetrics.rowGap
        return CGSize(width: CanvasCompareMetrics.question.width + CallCanvasNodeMetrics.columnGap + CanvasCompareMetrics.answer.width,
                      height: max(CanvasCompareMetrics.question.height, answers))
    }

    static func stateWord(_ state: CompareRun.State) -> String {
        switch state {
        case .running: return TaskStatus.running.title
        case .succeeded: return TaskStatus.completed.title
        case .failed: return TaskStatus.failed.title
        case .noReport: return "보고 없음"
        }
    }

    static func tint(_ state: CompareRun.State) -> Color {
        switch state {
        case .running: return CallPalette.run
        case .succeeded: return CallPalette.ok
        case .failed: return CallPalette.red
        case .noReport: return CallPalette.dim
        }
    }
}

extension DarvisViewModel {
    package func sendCanvasLine(_ line: String) {
        guard !isBusy, !showCodexPrompt, !showWorkPlan else { return }
        let savedDraft = draft, savedPictures = pendingAttachments, savedTarget = followUpTaskID
        draft = line
        pendingAttachments = []
        followUpTaskID = nil
        send(timingID: UUID(), fromRoom: true)
        draft = savedDraft
        pendingAttachments = savedPictures
        followUpTaskID = savedTarget
        guard let savedTarget else { return }
        let sending = sendTask
        Task { @MainActor [weak self] in
            await sending?.value
            guard let self, self.followUpTaskID == nil else { return }
            self.followUpTaskID = savedTarget
        }
    }
}

enum CanvasCompareMetrics {
    static let question = CGSize(width: 280, height: 220)
    static let answer = CGSize(width: 320, height: 150)
}

struct CanvasCompareQuestionNode: View {
    let run: CompareRun

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.tight.value) {
                Image(systemName: "square.split.2x1").font(.caption).foregroundStyle(CallPalette.silver)
                Text("비교 · \(run.mode.title) \(run.entries.count)개").font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star)
                Spacer(minLength: 0)
                if run.entries.contains(where: { $0.state == .running }) {
                    Text(StatusWord.working).font(.caption).foregroundStyle(CallPalette.run)
                }
            }
            Text("“\(run.question)”")
                .font(.callout).foregroundStyle(CallPalette.star)
                .lineLimit(4).fixedSize(horizontal: false, vertical: true)
            if let synthesis = run.synthesis, !synthesis.isEmpty {
                Rectangle().fill(CallPalette.line).frame(height: 1)
                Text("Darvis · \(synthesis)")
                    .font(.caption).foregroundStyle(CallPalette.silver)
                    .lineLimit(4).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .darvisPadding(.regular)
        .frame(width: CanvasCompareMetrics.question.width, height: CanvasCompareMetrics.question.height, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.line))
        .accessibilityElement(children: .combine)
    }
}

struct CanvasCompareAnswerNode: View {
    let run: CompareRun
    let entry: CompareRun.Entry
    let onPick: (() -> Void)?
    var asking: TaskStatus? = nil

    private var recommended: Bool { run.recommended == entry.slot }
    private var picked: Bool { run.picked == entry.slot }
    private var removed: Bool {
        if case .worktree(_, _, let removed) = entry.artifact { return removed }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Text(entry.letter)
                    .font(.caption2.weight(.bold).monospaced()).foregroundStyle(CallPalette.onAccent)
                    .frame(width: 18, height: 18)
                    .background(RoundedRectangle(cornerRadius: DarvisRadius.chip.value).fill(entry.codingAgent?.canvasTint ?? CallPalette.silver))
                Text(entry.bot ?? entry.agent).font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star).lineLimit(1)
                Text(([entry.bot == nil ? nil : entry.engine, entry.model].compactMap { $0 }).joined(separator: " · "))
                    .font(.caption).foregroundStyle(CallPalette.dim).lineLimit(1)
                Spacer(minLength: 0)
                Text(asking?.title ?? CanvasCompare.stateWord(entry.state)).font(.caption)
                    .foregroundStyle(asking == nil ? CanvasCompare.tint(entry.state) : CallPalette.corona)
            }
            Text(entry.answer ?? (entry.state == .running ? StatusWord.working : "—"))
                .font(.caption).foregroundStyle(CallPalette.silver)
                .lineLimit(4).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: DarvisSpace.compact.value) {
                if recommended { mark("추천", tint: CallPalette.corona) }
                if picked { mark("고름", tint: CallPalette.ok) }
                if removed { Text("작업 공간 지움").font(.caption2).foregroundStyle(CallPalette.dim) }
                Spacer(minLength: 0)
                if let onPick, CanvasCompare.canPick(run, entry) {
                    Button(action: onPick) {
                        Text("이걸로").font(.caption.weight(.semibold))
                            .foregroundStyle(recommended ? CallPalette.onAccent : CallPalette.star)
                            .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .hairline)
                            .background(Capsule().fill(recommended ? CallPalette.corona : CallPalette.star.opacity(0.08)))
                            .overlay(Capsule().strokeBorder(recommended ? .clear : CallPalette.line))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(entry.label) 이걸로")
                    .help("\(entry.label) 결과로 고르기")
                }
            }
        }
        .darvisPadding(.regular)
        .frame(width: CanvasCompareMetrics.answer.width, height: CanvasCompareMetrics.answer.height, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
            .strokeBorder(recommended || asking != nil ? CallPalette.corona : picked ? CallPalette.ok : CallPalette.line,
                          lineWidth: recommended || picked || asking != nil ? 1.5 : 1))
        .opacity(removed ? 0.55 : 1)
        .accessibilityElement(children: .contain)
    }

    private func mark(_ text: String, tint: Color) -> some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundStyle(CallPalette.onAccent)
            .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .hairline)
            .background(Capsule().fill(tint))
    }
}
#endif
