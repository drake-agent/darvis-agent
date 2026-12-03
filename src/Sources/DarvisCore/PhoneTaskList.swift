import Foundation

public enum PhoneTaskList {
    public enum Group: Int, CaseIterable, Sendable, Comparable {
        case continuing
        case asks
        case awaitingApproval
        case awaitingInput
        case working
        case queued
        case endedToday

        public static func < (lhs: Group, rhs: Group) -> Bool { lhs.rawValue < rhs.rawValue }

        public var title: String {
            switch self {
            case .continuing: return "이어 하기"
            case .asks: return "외부 세션 요청"
            case .awaitingApproval: return StatusWord.awaitingApproval
            case .awaitingInput: return StatusWord.awaitingAnswer
            case .working: return StatusWord.working
            case .queued: return StatusWord.waiting
            case .endedToday: return "오늘"
            }
        }
    }

    public enum Row: Identifiable, Equatable, Sendable {
        case ask(AgentInbox.Ask)
        case task(TaskRecord)
        case session(AgentInbox.Session)

        public var id: String {
            switch self {
            case .ask(let ask): return "ask:\(ask.id)"
            case .task(let task): return "task:\(task.id.uuidString)"
            case .session(let session): return "session:\(session.id)"
            }
        }

        public var date: Date {
            switch self {
            case .ask(let ask): return ask.createdAt
            case .task(let task): return task.updatedAt
            case .session(let session): return session.lastSeen
            }
        }
    }

    public struct Section: Identifiable, Equatable, Sendable {
        public var group: Group
        public var rows: [Row]
        public var id: Group { group }
    }

    public static func group(_ status: TaskStatus) -> Group {
        switch status {
        case .awaitingApproval: return .awaitingApproval
        case .awaitingInput: return .awaitingInput
        case .running, .cancelling, .unknown: return .working
        case .queued: return .queued
        case .completed, .cancelled, .failed: return .endedToday
        }
    }

    public static func sections(tasks: [TaskRecord], phone: AgentInbox.PhoneView?, now: Date, calendar: Calendar) -> [Section] {
        var rows: [Group: [Row]] = [:]
        for ask in phone?.asks ?? [] { rows[.asks, default: []].append(.ask(ask)) }
        for session in phone?.waiting ?? [] where session.state.needsYou {
            rows[.awaitingInput, default: []].append(.session(session))
        }
        for task in tasks where task.kind != .conversation {
            let bucket = AutoContinue.waits(task, in: tasks) ? .continuing : Self.group(task.status)
            if bucket == .endedToday, !calendar.isDate(task.updatedAt, inSameDayAs: now) { continue }
            rows[bucket, default: []].append(.task(task))
        }
        return Group.allCases.compactMap { group in
            guard let list = rows[group], !list.isEmpty else { return nil }
            return Section(group: group, rows: list.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id < $1.id })
        }
    }
}
