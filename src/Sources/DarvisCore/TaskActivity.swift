import Foundation

public enum TaskActivity {
    public static let dismissAfter: TimeInterval = 60

    public static let label = "코딩 작업"

    public enum Light: String, Codable, Sendable, CaseIterable { case working, needsYou, done, failed }

    public struct State: Codable, Equatable, Sendable {
        public var label: String
        public var word: String
        public var done: Int?
        public var total: Int?
        public var light: Light
        public var waitingCount: Int?
        public init(label: String = TaskActivity.label, word: String, done: Int? = nil, total: Int? = nil,
                    light: Light, waitingCount: Int? = nil) {
            self.label = label; self.word = word; self.done = done; self.total = total
            self.light = light; self.waitingCount = waitingCount
        }

        public var isValid: Bool {
            guard label == TaskActivity.label, TaskStatus.allCases.contains(where: { $0.title == word }) else { return false }
            if let waitingCount, !(1...99).contains(waitingCount) { return false }
            switch (done, total) {
            case (nil, nil): return true
            case (let done?, let total?): return total > 0 && total <= AgentPlan.limit && done >= 0 && done <= total
            default: return false
            }
        }
    }

    public static let stateKeys: Set<String> = ["label", "word", "done", "total", "light", "waitingCount"]

    public static func follows(_ record: TaskRecord) -> Bool {
        followsKind(record) && !record.status.isTerminal
    }

    public static func followsKind(_ record: TaskRecord) -> Bool {
        [.codex, .claude, .acp].contains(record.kind) && record.agentConversation != true && record.externalAgentSession == nil
    }

    public static func light(_ status: TaskStatus) -> Light {
        switch status {
        case .queued, .running, .cancelling: return .working
        case .awaitingInput, .awaitingApproval: return .needsYou
        case .completed: return .done
        case .failed, .cancelled, .unknown: return .failed
        }
    }

    public static func count(_ plan: [AgentPlanItem]?) -> (done: Int, total: Int)? {
        guard let plan, !plan.isEmpty else { return nil }
        let items = plan.prefix(AgentPlan.limit)
        return (items.filter { $0.status == .completed }.count, items.count)
    }

    public static func state(_ record: TaskRecord, keeping previous: State? = nil, waitingCount: Int? = nil) -> State {
        let boundedWaiting = waitingCount.flatMap { $0 > 0 ? min($0, 99) : nil }
        var state = State(word: record.status.title, light: light(record.status), waitingCount: boundedWaiting)
        if let count = count(record.agentPlan) {
            state.done = count.done; state.total = count.total
        } else if record.agentPlan == nil, let previous {
            state.done = previous.done; state.total = previous.total
        }
        return state
    }

    public static func newest(_ records: [TaskRecord]) -> TaskRecord? {
        records.filter(follows).max { $0.createdAt < $1.createdAt }
    }

    public static func validActivityID(_ id: String) -> Bool {
        (1...64).contains(id.count) && id.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "abcdefABCDEF0123456789-").contains($0)
        }
    }
}
