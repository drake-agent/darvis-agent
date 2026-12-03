import Foundation

public struct WorkReceipt: Codable, Sendable, Equatable {
    public var count: Int
    public var added: Int
    public var removed: Int
    public var paths: [String]?
    public var preRun: [String]?
    public var reason: String?
    public var whole: Bool?

    public init(count: Int = 0, added: Int = 0, removed: Int = 0, paths: [String]? = nil, preRun: [String]? = nil, reason: String? = nil,
                whole: Bool? = nil) {
        self.count = count; self.added = added; self.removed = removed; self.paths = paths; self.preRun = preRun; self.reason = reason
        self.whole = whole
    }

    public static func missing(_ reason: String) -> WorkReceipt { WorkReceipt(reason: reason, whole: false) }

    public static let pathLimit = 200
    public static let pathBytes = 1_024
    public static let stepLimit = 60
    public static let detailLimit = 160
    static let toolLimit = 64

    public static func qualifies(_ task: TaskRecord) -> Bool {
        task.kind.isCodingAgent && (task.agentMode ?? .build) == .build && task.agentConversation != true
            && task.externalAgentSession == nil && task.reviewOf == nil
    }

    public static func read(paths changed: [String], preRun: [String], added: Int, removed: Int, whole: Bool = false) -> WorkReceipt {
        let paths = Array(Set(changed)).sorted()
        func kept(_ list: [String]) -> [String] { Array(list.filter { $0.utf8.count <= pathBytes }.prefix(pathLimit)) }
        let listed = kept(paths)
        return WorkReceipt(count: paths.count, added: max(0, added), removed: max(0, removed), paths: listed,
                           preRun: kept(Array(Set(preRun)).sorted()), whole: whole && preRun.isEmpty && listed.count == paths.count)
    }

    public static func logged(_ step: AgentStep) -> AgentStep {
        var step = step
        step.detail = String(TraceRecorder.sanitize(maskUserArgument(step.detail), wire: false).prefix(detailLimit))
        step.tool = String(TraceRecorder.sanitize(step.tool, wire: false).prefix(toolLimit))
        return step
    }

    static func maskUserArgument(_ text: String) -> String { SecretText.cutUserPasswords(text) }

    public static func stored(_ steps: [AgentStep]) -> [AgentStep] {
        steps.suffix(stepLimit).map { step in
            var step = step
            step.callID = nil
            if step.state == .running { step.state = .done }
            return step
        }
    }

    public enum Outcome: Sendable {
        case succeeded, failed, unreported
        public var word: String {
            switch self {
            case .succeeded: "성공"
            case .failed: "실패"
            case .unreported: "결과 보고 없음"
            }
        }
    }

    public static func outcome(_ task: TaskRecord) -> Outcome {
        if task.status == .failed || task.agentOutcome == .failed { return .failed }
        if task.status == .completed, task.agentOutcome == .succeeded { return .succeeded }
        return .unreported
    }

    public var filesLine: String { "바뀐 파일 \(count)개 · +\(added) −\(removed)" }

    public static func stepsLine(_ count: Int) -> String { "단계 \(count)개" }

    public static let preRunMark = "시작 전 바뀜"
    public static func morePaths(_ count: Int) -> String { "외 \(count)개" }
    public static let noSteps = "단계 없음"
}

extension TaskStore {
    @discardableResult
    public func setWorkReceipt(_ id: UUID, receipt: WorkReceipt, steps: [AgentStep]) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let current = records[index]
        guard WorkReceipt.qualifies(current), current.status.isTerminal, current.workReceipt == nil else { return false }
        guard WorkReceipt.fits(receipt, steps: steps) else { throw DarvisError.invalidRequest }
        var next = records
        next[index].workReceipt = receipt
        next[index].stepLog = steps
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return true
    }
}

extension WorkReceipt {
    static func fits(_ receipt: WorkReceipt, steps: [AgentStep]) -> Bool {
        (receipt.paths?.count ?? 0) <= pathLimit && (receipt.preRun?.count ?? 0) <= pathLimit && (receipt.reason?.utf8.count ?? 0) <= 1_000
            && steps.count <= stepLimit && steps.allSatisfy { $0.detail.count <= detailLimit && $0.tool.count <= toolLimit }
    }

    static func attach(_ receipt: WorkReceipt, steps: [AgentStep], to record: inout TaskRecord) {
        guard qualifies(record), record.workReceipt == nil, fits(receipt, steps: steps) else { return }
        record.workReceipt = receipt
        record.stepLog = steps
    }
}
