import Foundation
import CoreGraphics
import DarvisCore

package enum ResultCard {
    package static let storageKey = "darvis.notch.resultCard"
    package static let setting = Setting(storageKey, default: true)
    package static var enabled: Bool { setting.value() }

    package enum Mode: String, CaseIterable, Sendable {
        case look, all
        package var title: String {
            switch self {
            case .look: return "봐야 할 것만"
            case .all: return "모두"
            }
        }
    }
    package static let modeKey = "darvis.notch.resultCardMode"
    package static let modeSetting = Setting(modeKey, default: Mode.look.rawValue)
    package static var mode: Mode { Mode(rawValue: modeSetting.value()) ?? .look }
    package static let stripSlots = 3
    package static let stripThumb = CGSize(width: 56, height: 42)
    package static let stripHeight: CGFloat = 50
    package static let spotButtonsHeight: CGFloat = 36
    package static let duration: Duration = .seconds(15)
    package static let size = CGSize(width: 320, height: 48)
    package static let margin: CGFloat = 16
    package static let titleLimit = 26

    package struct Card: Equatable, Sendable {
        package let taskID: UUID
        package let success: Bool
        package let title: String
        package let agent: CodingAgent?
        package let reportedFailure: Bool
        package let reviewLine: String?
        package let rows: [Row]
        package let synthesis: String?
        package let compareGroup: UUID?
        package let lookReason: Attention.Reason?
        package let asksSpot: Bool
        package let outputs: [TaskOutput]
        package init(taskID: UUID, success: Bool, title: String, agent: CodingAgent? = nil, reportedFailure: Bool = false, reviewLine: String? = nil,
                     rows: [Row] = [], synthesis: String? = nil, compareGroup: UUID? = nil, lookReason: Attention.Reason? = nil, asksSpot: Bool = false,
                     outputs: [TaskOutput] = []) {
            self.taskID = taskID; self.success = success && !reportedFailure; self.title = title; self.agent = agent
            self.reportedFailure = reportedFailure; self.reviewLine = reviewLine; self.rows = rows
            self.synthesis = synthesis; self.compareGroup = compareGroup; self.lookReason = lookReason; self.asksSpot = asksSpot
            self.outputs = outputs
        }
        package init(_ task: TaskRecord) {
            let verdict = task.attention
            self.init(taskID: task.id, success: task.status == .completed, title: ShortTitle.text(task.title, limit: ResultCard.titleLimit),
                      agent: task.kind.codingAgent, reportedFailure: task.status == .completed && task.agentOutcome == .failed,
                      reviewLine: CrossReview.shownLine(task), lookReason: verdict?.kind == .look ? verdict?.reason : nil,
                      asksSpot: verdict?.kind == .spot && verdict?.answer == nil, outputs: task.outputs ?? [])
        }
        package init(group: CodingFanIn.Group, turnExists: Bool) {
            let outcomes = group.tasks.map(CodingFanIn.outcome)
            var counts = "성공 \(outcomes.filter { $0 == .succeeded }.count) · 실패 \(outcomes.filter { $0 == .failed }.count)"
                + " · 보고 없음 \(outcomes.filter { $0 == .noReport }.count)"
            let findings = group.tasks.filter { $0.crossReview?.state == .findings }.count
            if findings > 0 { counts += " · 리뷰 지적 \(findings)" }
            self.init(taskID: turnExists ? group.turn : group.tasks.first?.id ?? group.turn, success: outcomes.allSatisfy { $0 == .succeeded },
                      title: "맡긴 작업 \(group.tasks.count)개 끝남", reviewLine: counts,
                      rows: group.tasks.map(Row.init))
        }
        package init(compare run: CompareRun, turnExists: Bool) {
            let recommended = run.recommended.map { " · 추천 \(CompareRun.letter($0))" } ?? ""
            self.init(taskID: turnExists ? run.turn : run.entries.first?.taskID ?? run.turn,
                      success: run.entries.contains { $0.state == .succeeded }, title: "비교 실행 \(run.entries.count)개 완료",
                      reviewLine: "\(run.mode.title)\(recommended)", rows: run.entries.map(Row.init(entry:)),
                      synthesis: run.synthesis, compareGroup: run.id)
        }
        package var isSummary: Bool { !rows.isEmpty }
        package var showsStrip: Bool { !isSummary && outputs.contains(where: \.hasPicture) }
        package var strip: (pictures: [TaskOutput], more: Int) {
            let pictures = Array(outputs.filter(\.hasPicture).prefix(stripSlots))
            return (pictures, outputs.count - pictures.count)
        }
        package var mark: String { success ? "✓" : "✗" }
        package var action: String {
            if let lookReason { return lookReason.word }
            if asksSpot { return Attention.spotAction }
            return success ? "결과 보기" : reportedFailure ? "실패" : "확인"
        }
        package var text: String { "\(mark) \(title) · \(action)" }
        package var height: CGFloat {
            guard isSummary else { return size.height + (showsStrip ? stripHeight : 0) + (asksSpot ? spotButtonsHeight : 0) }
            return summaryHeading + CGFloat(rows.count) * rowHeight + (synthesis == nil ? 0 : synthesisHeight) + summaryBottom
        }
    }

    package struct Row: Equatable, Sendable {
        package let taskID: UUID
        package let agent: CodingAgent?
        package let title: String
        package let status: String
        package let outcome: CodingFanIn.Outcome
        package let review: String?
        package let branch: String?
        package init(_ task: TaskRecord) {
            taskID = task.id; agent = task.kind.codingAgent; title = ShortTitle.text(task.title, limit: ResultCard.titleLimit)
            status = task.statusTitle; outcome = CodingFanIn.outcome(task); review = CrossReview.shownLine(task)
            branch = CodingFanIn.branch(task)
        }
        package init(taskID: UUID, agent: CodingAgent?, title: String, status: String, outcome: CodingFanIn.Outcome, review: String?, branch: String?) {
            self.taskID = taskID; self.agent = agent; self.title = title; self.status = status; self.outcome = outcome
            self.review = review; self.branch = branch
        }
        package init(entry: CompareRun.Entry) {
            let first = entry.answer?.split(whereSeparator: \.isNewline).first.map(String.init) ?? entry.agent
            let outcome: CodingFanIn.Outcome = switch entry.state {
            case .succeeded: .succeeded
            case .failed: .failed
            case .noReport, .running: .noReport
            }
            var branch: String?
            if case .worktree(_, let name, let removed) = entry.artifact { branch = removed ? nil : name }
            let lead = entry.bot ?? first
            self.init(taskID: entry.taskID, agent: entry.codingAgent, title: "\(entry.letter) · " + ShortTitle.text(lead, limit: ResultCard.titleLimit),
                      status: entry.engine, outcome: outcome, review: entry.model, branch: branch)
        }
        package var detail: String {
            ([status, outcome.title] + [review, branch.map { "브랜치 " + $0 }].compactMap { $0 }).joined(separator: " · ")
        }
        package var text: String { "\(agent?.title ?? "") · \(title) — \(detail)" }
    }
    package static let summaryHeading: CGFloat = 52
    package static let rowHeight: CGFloat = 52
    package static let summaryBottom: CGFloat = 8
    package static let synthesisHeight: CGFloat = 72

    package static func ungrouped(_ tasks: [TaskRecord], in all: [TaskRecord]) -> [TaskRecord] {
        tasks.filter { !CodingFanIn.grouped($0, in: all) }
    }

    package static func summaries(in tasks: [TaskRecord]) -> [CodingFanIn.Group] {
        CodingFanIn.groups(tasks).filter(\.awaitsCard)
    }

    package static func statuses(_ tasks: [TaskRecord]) -> [UUID: TaskStatus] {
        Dictionary(tasks.filter { $0.kind.isCodingAgent }.map { ($0.id, $0.status) }, uniquingKeysWith: { _, last in last })
    }

    package static func finished(in tasks: [TaskRecord], previous: [UUID: TaskStatus], mode: Mode = .all) -> [TaskRecord] {
        tasks.filter { task in
            task.kind.isCodingAgent && task.reviewOf == nil && (task.status == .completed || task.status == .failed)
                && previous[task.id].map { !$0.isTerminal } == true && !(mode == .look && Attention.eligible(task))
        }
    }

    package static func unjudged(_ tasks: [TaskRecord]) -> Set<UUID> {
        Set(tasks.filter { WorkReceipt.qualifies($0) && $0.kind != .acp && $0.attention == nil }.map(\.id))
    }

    package static func judged(in tasks: [TaskRecord], previous: Set<UUID>, mode: Mode) -> [TaskRecord] {
        tasks.filter { task in
            guard previous.contains(task.id), Attention.eligible(task), let verdict = task.attention else { return false }
            switch verdict.kind {
            case .quiet: return false
            case .spot: return verdict.answer == nil
            case .look: return mode == .look
            }
        }
    }

    package static func announced(_ tasks: [TaskRecord], mode: Mode) -> [TaskRecord] {
        mode == .look ? tasks.filter { !Attention.eligible($0) } : tasks
    }

    package static func reviewStates(_ tasks: [TaskRecord]) -> [UUID: CrossReviewState.State] {
        Dictionary(tasks.compactMap { task in task.crossReview.map { (task.id, $0.state) } }, uniquingKeysWith: { _, last in last })
    }

    package static func reviewed(in tasks: [TaskRecord], previous: [UUID: CrossReviewState.State], mode: Mode = .all) -> [TaskRecord] {
        tasks.filter { previous[$0.id] == .pending && $0.crossReview.map { $0.state != .pending } == true
            && !(mode == .look && Attention.eligible($0)) }
    }

    package static func refreshed(_ card: Card?, in tasks: [TaskRecord]) -> Card? {
        guard let card, !card.isSummary, let task = tasks.first(where: { $0.id == card.taskID }) else { return nil }
        let next = Card(task)
        return next != card && next.success == card.success ? next : nil
    }

    package static func shows(enabled: Bool, panelVisible: Bool, panelExpanded: Bool, stripShowsTask: Bool = false) -> Bool {
        enabled && !(panelVisible && panelExpanded) && !stripShowsTask
    }

    package static func windowFrame(visibleFrame: CGRect, height: CGFloat = size.height) -> CGRect {
        CGRect(x: visibleFrame.maxX - size.width - margin, y: visibleFrame.minY + margin, width: size.width + margin, height: height)
    }
}
