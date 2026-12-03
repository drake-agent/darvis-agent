import Foundation
import DarvisCore

package enum CallLiteLadder {
    package enum Step: String, Sendable, Equatable {
        case notch, column, canvas

        var rank: Int {
            switch self {
            case .notch: 0
            case .canvas: 1
            case .column: 2
            }
        }
    }

    package static let settle: TimeInterval = 3

    package struct Hand: Sendable, Equatable {
        package var pinned = false
        package var closedAt: Date?
        package init(pinned: Bool = false, closedAt: Date? = nil) { self.pinned = pinned; self.closedAt = closedAt }
    }

    package struct Pending: Sendable, Equatable {
        package let step: Step
        package let since: Date
        package init(step: Step, since: Date) { self.step = step; self.since = since }
        package var due: Date { since.addingTimeInterval(CallLiteLadder.settle) }
    }

    static func turns(in tasks: [TaskRecord], since: Date) -> [TaskRecord] {
        tasks.filter { $0.kind == .conversation && $0.createdAt >= since }
    }

    static func usesScreen(_ task: TaskRecord) -> Bool {
        !task.status.isTerminal && (task.conversationSteps ?? []).contains { $0.usesScreen }
    }

    package static func screenTurn(in tasks: [TaskRecord], since: Date) -> TaskRecord? {
        turns(in: tasks, since: since).filter(usesScreen).min { $0.createdAt < $1.createdAt }
    }

    package static func target(tasks: [TaskRecord], since: Date, hand: Hand) -> Step {
        let turns = turns(in: tasks, since: since)
        if turns.contains(where: usesScreen) { return .column }
        if hand.pinned { return .canvas }
        let ids = Set(turns.map(\.id))
        let jobs = tasks.filter { task in
            task.reviewOf == nil && task.compare == nil && task.dispatchedBy.map(ids.contains) == true
        }
        let liveJobs = jobs.filter { !$0.status.isTerminal }
        let compares = CompareRun.groups(tasks).filter { ids.contains($0.turn) }
        let liveCompares = compares.filter { !$0.finished }
        guard liveJobs.count >= 2 || !liveCompares.isEmpty else { return .notch }
        if let closed = hand.closedAt {
            let compareStarts = liveCompares.compactMap { run in
                tasks.filter { $0.compare?.group == run.id }.map(\.createdAt).min()
            }
            guard liveJobs.contains(where: { $0.createdAt > closed }) || compareStarts.contains(where: { $0 > closed }) else {
                return .notch
            }
        }
        return .canvas
    }

    package static func next(shown: Step, target: Step, pending: Pending?, now: Date, immediate: Bool = false)
        -> (step: Step, pending: Pending?) {
        if target.rank >= shown.rank || immediate { return (target, nil) }
        guard let pending, pending.step == target else { return (shown, Pending(step: target, since: now)) }
        return now >= pending.due ? (target, nil) : (shown, pending)
    }
}
