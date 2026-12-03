import Foundation
import DarvisCore

package enum WorkerChips {
    package static let storageKey = "darvis.notch.workerChips"
    package static let setting = Setting(storageKey, default: true)
    package static let finishedWindow: TimeInterval = 10 * 60
    package static let limit = 6

    package enum State: Equatable, Sendable {
        case waiting
        case working
        case question
        case approval
        case finished
        case failed

        package var word: String {
            switch self {
            case .waiting: return StatusWord.waiting
            case .working: return StatusWord.working
            case .question: return StatusWord.awaitingAnswer
            case .approval: return StatusWord.awaitingApproval
            case .finished: return StatusWord.done
            case .failed: return StatusWord.failed
            }
        }
    }

    package struct Chip: Equatable, Identifiable, Sendable {
        package let id: UUID
        package let title: String
        package let state: State
        package let startedAt: Date
        package var agent: CodingAgent = .codex
        package var acp = false

        package func trailing(now: Date) -> String {
            state == .working ? WorkerChips.elapsed(since: startedAt, now: now) : state.word
        }

        package func accessibilityLabel(now: Date) -> String {
            state == .working ? "\(title) · \(StatusWord.working) · \(WorkerChips.elapsed(since: startedAt, now: now))" : "\(title) · \(state.word)"
        }
    }

    package static func state(of task: TaskRecord) -> State? {
        switch task.status {
        case .queued: return .waiting
        case .running, .cancelling: return .working
        case .awaitingInput: return .question
        case .awaitingApproval: return .approval
        case .completed: return .finished
        case .failed: return .failed
        case .cancelled, .unknown: return nil
        }
    }

    package static func chips(in tasks: [TaskRecord], now: Date = Date()) -> [Chip] {
        var chips: [Chip] = []
        for task in tasks where task.kind.isCodingAgent {
            guard let state = state(of: task) else { continue }
            if state == .finished || state == .failed, now.timeIntervalSince(task.updatedAt) > finishedWindow { continue }
            chips.append(Chip(id: task.id, title: task.title, state: state, startedAt: task.createdAt, agent: task.kind.agent, acp: task.kind == .acp))
        }
        guard chips.count >= 2, chips.contains(where: { $0.state != .finished && $0.state != .failed }) else { return [] }
        while chips.count > limit, let old = chips.firstIndex(where: { $0.state == .finished || $0.state == .failed }) {
            chips.remove(at: old)
        }
        return chips
    }

    package static func elapsed(since start: Date, now: Date) -> String {
        let minutes = max(1, Int(now.timeIntervalSince(start)) / 60)
        if minutes < 60 { return "\(minutes)분째" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60)시간째" : "\(minutes / 60)시간 \(rest)분째"
    }
}
