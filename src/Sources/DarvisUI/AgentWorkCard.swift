import Foundation
import DarvisCore

package enum AgentWorkCard {
    package static let storageKey = "darvis.agent.detail"
    package static let setting = Setting(storageKey, default: true)
    package static var detailed: Bool { setting.value() }

    package enum Style: Equatable {
        case simple
        case plan
        case steps
        case legacy
    }

    package static func style(_ task: TaskRecord, detailed: Bool) -> Style {
        guard detailed else { return .simple }
        if let plan = task.agentPlan, !plan.isEmpty { return .plan }
        return task.agentConversation == true ? .legacy : .steps
    }

    package static func name(_ kind: TaskKind) -> String { kind.agent.shortName }

    package static func modeLabel(_ mode: AgentMode?) -> String? {
        guard let mode, mode.isReadOnly else { return nil }
        return mode.title
    }

    package struct Progress: Equatable {
        package let current: Int
        package let total: Int
        package let fraction: Double
        package var text: String { "\(current) / \(total) 단계" }
    }

    package static func progress(_ task: TaskRecord) -> Progress? {
        guard let plan = task.agentPlan, !plan.isEmpty else { return nil }
        let done = plan.filter { $0.status == .completed }.count
        if task.status == .completed { return Progress(current: done, total: plan.count, fraction: Double(done) / Double(plan.count)) }
        let now = plan.contains { $0.status == .inProgress } ? 1 : 0
        return Progress(current: min(plan.count, done + now), total: plan.count,
                        fraction: min(1, (Double(done) + 0.5 * Double(now)) / Double(plan.count)))
    }

    package static func status(_ task: TaskRecord, style: Style) -> String {
        let count = task.stepSummary?.count ?? task.steps?.count ?? 0
        let measure: String
        switch style {
        case .simple, .legacy: measure = ""
        case .plan: measure = progress(task)?.text ?? ""
        case .steps: measure = count > 0 ? "\(count)단계" : ""
        }
        switch task.status {
        case .completed: return measure.isEmpty ? "✓" : "✓ \(measure)"
        case .failed, .cancelled, .unknown: return [task.status.title, measure].filter { !$0.isEmpty }.joined(separator: " · ")
        case .awaitingApproval, .awaitingInput:
            return [task.status.waitingTitle ?? "", measure].filter { !$0.isEmpty }.joined(separator: " · ")
        default:
            return style == .simple || measure.isEmpty ? task.status.title : measure
        }
    }

    package static func measure(_ task: TaskRecord) -> String {
        if let progress = progress(task) { return progress.text }
        let count = task.stepSummary?.count ?? task.steps?.count ?? 0
        return count > 0 ? "\(count)단계" : ""
    }

    package static func lineCounts(_ task: TaskRecord) -> (added: Int, removed: Int) {
        let steps = task.steps ?? []
        return (task.stepSummary?.added ?? steps.reduce(0) { $0 + ($1.added ?? 0) },
                task.stepSummary?.removed ?? steps.reduce(0) { $0 + ($1.removed ?? 0) })
    }

    package enum Mark: Equatable { case done, now, pending, failed }

    package struct Row: Identifiable, Equatable {
        package let id: Int
        package let text: String
        package let mark: Mark
        package let sub: String?
    }

    package static func rows(_ task: TaskRecord) -> [Row] {
        guard let plan = task.agentPlan else { return [] }
        let steps = task.steps ?? []
        return plan.enumerated().map { index, item in
            switch item.status {
            case .completed: return Row(id: index, text: item.text, mark: .done, sub: nil)
            case .pending: return Row(id: index, text: item.text, mark: .pending, sub: nil)
            case .inProgress:
                if task.status == .completed { return Row(id: index, text: item.text, mark: .pending, sub: nil) }
                if task.status.isTerminal {
                    return Row(id: index, text: item.text, mark: task.status == .cancelled ? .pending : .failed, sub: task.status.title)
                }
                let mine = item.startedAt.map { start in steps.filter { $0.startedAt >= start } } ?? Array(steps.suffix(1))
                if let failed = failedStep(mine) {
                    return Row(id: index, text: item.text, mark: .failed, sub: "✗ 실패 · " + detail(failed))
                }
                return Row(id: index, text: item.text, mark: .now, sub: currentLine(task, steps: mine))
            }
        }
    }

    package static func failedStep(_ steps: [AgentStep]) -> AgentStep? {
        guard let index = steps.lastIndex(where: { $0.state == .failed }) else { return nil }
        return steps[(index + 1)...].contains { $0.state == .done } ? nil : steps[index]
    }

    static func currentLine(_ task: TaskRecord, steps: [AgentStep]) -> String? {
        if let waiting = task.status.waitingTitle { return waiting }
        guard let step = AgentLiveLine.currentStep(steps) else { return nil }
        let text = detail(step)
        return text.isEmpty ? AgentLiveLine.verb(step.kind) : "\(AgentLiveLine.verb(step.kind)) · \(text)"
    }

    private static func detail(_ step: AgentStep) -> String { step.detail.isEmpty ? step.tool : step.detail }

    package struct Narration: Equatable {
        package let title: String
        package let text: String
        package init(title: String, text: String) { self.title = title; self.text = text }
    }

    package static func narration(_ task: TaskRecord) -> Narration? {
        let name = name(task.kind)
        if task.status == .completed {
            guard let result = task.result, let lead = AgentNarration.leading(result) else { return nil }
            return Narration(title: "\(name)가 정리한 결과", text: lead)
        }
        guard let sentence = task.narration, !sentence.isEmpty else { return nil }
        return Narration(title: task.status.isTerminal ? "\(name)가 마지막으로:" : "\(name)가 지금:", text: sentence)
    }

    package struct History: Equatable {
        package let title: String
        package let added: Int
        package let removed: Int
        package init(title: String, added: Int, removed: Int) { self.title = title; self.added = added; self.removed = removed }
    }

    package static func history(_ task: TaskRecord, currentShown: Bool = false) -> History? {
        let steps = task.steps ?? []
        guard !steps.isEmpty else { return nil }
        let count = task.stepSummary?.count ?? steps.count
        if task.status.isTerminal {
            let files = Set(steps.filter { [.edit, .write].contains($0.kind) && !$0.detail.isEmpty }.map(\.detail)).count
            let added = task.stepSummary?.added ?? steps.reduce(0) { $0 + ($1.added ?? 0) }
            let removed = task.stepSummary?.removed ?? steps.reduce(0) { $0 + ($1.removed ?? 0) }
            return History(title: "도구 기록 \(count)개" + (files > 0 ? " · 바뀐 파일 \(files)개" : ""), added: added, removed: removed)
        }
        if currentShown { return History(title: "도구 기록 \(count)개", added: 0, removed: 0) }
        return History(title: "도구 기록 \(count)개 · 마지막: " + AgentLiveCard.label(steps[steps.count - 1]), added: 0, removed: 0)
    }

    package static func elapsed(_ task: TaskRecord, now: Date = Date()) -> TimeInterval {
        let end = task.status.isTerminal ? (task.stepSummary?.finishedAt ?? task.updatedAt) : now
        return end.timeIntervalSince(task.createdAt)
    }
}

extension TaskStatus {
    package var waitingTitle: String? {
        switch self {
        case .awaitingApproval, .awaitingInput: title
        default: nil
        }
    }
}
