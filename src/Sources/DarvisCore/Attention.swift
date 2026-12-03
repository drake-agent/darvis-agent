import Foundation

public struct AttentionVerdict: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case look, quiet, spot }
    public enum Answer: String, Codable, Sendable { case ok, problem }
    public var kind: Kind
    public var reason: Attention.Reason?
    public var answer: Answer?
    public var answeredAt: Date?
    public var judgedAt: Date?
    public init(kind: Kind, reason: Attention.Reason? = nil, answer: Answer? = nil, answeredAt: Date? = nil, judgedAt: Date? = nil) {
        self.kind = kind; self.reason = reason; self.answer = answer; self.answeredAt = answeredAt; self.judgedAt = judgedAt
    }
}

public enum Attention {
    public enum Reason: String, Codable, Sendable, CaseIterable {
        case failed, unreported, reviewFindings, reviewNoVerdict, unknownChange, reviewNotRun, riskFile, bigChange
        public var word: String {
            switch self {
            case .failed: "실패"
            case .unreported: "결과 보고 없음"
            case .reviewFindings: "리뷰 지적"
            case .reviewNoVerdict: "리뷰 판정 없음"
            case .unknownChange: "바뀐 내용 모름"
            case .reviewNotRun: "리뷰 안 함"
            case .riskFile: "위험 파일"
            case .bigChange: "큰 변경"
            }
        }
    }

    public static let bigChangeLines = 400
    public static let defaultRate = 5
    public static let problemRate = 2
    public static let trustedRate = 10
    public static let answerWindow = 10
    public static let riskFileName = "risk-paths.txt"

    public static func eligible(_ task: TaskRecord) -> Bool {
        WorkReceipt.qualifies(task) && task.kind != .acp && task.dispatchedBy == nil && task.compare == nil && task.teamOf == nil
            && task.codingVariant == nil && [.completed, .failed, .unknown].contains(task.status)
    }

    public enum RiskRule: Equatable, Sendable {
        case none
        case patterns([String])
        case unreadable
    }

    public static func judge(_ task: TaskRecord, risk: RiskRule, rate: Int, now: Date = Date()) -> AttentionVerdict? {
        guard eligible(task), CodingFanIn.reviewFinal(task) else { return nil }
        if let reason = lookReason(task, risk: risk) { return AttentionVerdict(kind: .look, reason: reason, judgedAt: now) }
        return AttentionVerdict(kind: drawn(task.id, rate: rate) ? .spot : .quiet, judgedAt: now)
    }

    public static func lookReason(_ task: TaskRecord, risk: RiskRule) -> Reason? {
        switch WorkReceipt.outcome(task) {
        case .failed: return .failed
        case .unreported: return .unreported
        case .succeeded: break
        }
        switch task.crossReview?.state {
        case .findings?: return .reviewFindings
        case .clean?: if task.crossReview?.partial == true { return .reviewNoVerdict }
        case .missing?, .pending?: return .reviewNoVerdict
        case .notRun?, nil: break
        }
        guard let receipt = task.workReceipt, receipt.whole == true else { return .unknownChange }
        if task.crossReview.map({ $0.state == .notRun }) ?? true { return .reviewNotRun }
        if (receipt.paths ?? []).contains(riskFileName) { return .riskFile }
        switch risk {
        case .none: break
        case .unreadable: return .riskFile
        case .patterns(let patterns):
            if (receipt.paths ?? []).contains(where: { RiskPaths.matches($0, patterns: patterns) }) { return .riskFile }
        }
        if receipt.added + receipt.removed > bigChangeLines { return .bigChange }
        return nil
    }

    public static func drawn(_ id: UUID, rate: Int) -> Bool {
        StableHash.fnv1a(id.uuidString.lowercased()) % UInt64(max(1, rate)) == 0
    }

    public static func rate(for task: TaskRecord, in records: [TaskRecord]) -> Int {
        let pair = pairKey(task)
        let answers = records.filter { $0.id != task.id && pairKey($0) == pair && $0.attention?.kind == .spot && $0.attention?.answer != nil }
            .sorted { ($0.attention?.answeredAt ?? .distantPast) > ($1.attention?.answeredAt ?? .distantPast) }
            .prefix(answerWindow).compactMap { $0.attention?.answer }
        if answers.contains(.problem) { return problemRate }
        if answers.count == answerWindow { return trustedRate }
        return defaultRate
    }

    static func pairKey(_ task: TaskRecord) -> String {
        let folder = task.projectPath.map { URL(fileURLWithPath: $0).standardizedFileURL.path } ?? ""
        return "\(folder)\u{0}\(task.kind.rawValue)"
    }

    public static func riskRule(project: String?) -> RiskRule {
        guard let project else { return .none }
        let file = URL(fileURLWithPath: project).appendingPathComponent(riskFileName)
        do {
            guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else { return .unreadable }
            return .patterns(RiskPaths.patterns(text))
        } catch {
            var info = stat()
            return stat(file.path, &info) != 0 && errno == ENOENT ? .none : .unreadable
        }
    }

    public static func quietToday(_ tasks: [TaskRecord], now: Date = Date(), calendar: Calendar = .current) -> [TaskRecord] {
        tasks.filter { task in
            guard let verdict = task.attention, let judged = verdict.judgedAt, calendar.isDate(judged, inSameDayAs: now) else { return false }
            return verdict.kind == .quiet || (verdict.kind == .spot && verdict.answer == .ok)
        }.sorted { ($0.attention?.judgedAt ?? .distantPast) > ($1.attention?.judgedAt ?? .distantPast) }
    }

    public static func seenToday(_ tasks: [TaskRecord], now: Date = Date(), calendar: Calendar = .current) -> Int {
        tasks.filter { task in
            guard let verdict = task.attention, let judged = verdict.judgedAt, calendar.isDate(judged, inSameDayAs: now) else { return false }
            return verdict.kind != .quiet
        }.count
    }

    public static func quietRow(_ count: Int) -> String { "오늘 혼자 끝난 일 \(count)개" }
    public static func seenRow(_ count: Int) -> String { "오늘 본 일 \(count)개" }
    public static let spotAction = "확인"
    public static let okWord = "괜찮음"
    public static let problemWord = "문제 있음"
}

public enum RiskPaths {
    public static func patterns(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap { line in
            var line = line
            if line.hasPrefix("#") { return nil }
            if let range = line.range(of: #"\s#.*$"#, options: .regularExpression) { line.removeSubrange(range) }
            line = line.trimmingCharacters(in: .whitespaces)
            return line.isEmpty || line.hasPrefix("!") ? nil : line
        }
    }

    public static func matches(_ path: String, patterns: [String]) -> Bool {
        patterns.contains { pattern in
            guard let regex = regex(pattern) else { return false }
            return path.range(of: regex, options: .regularExpression) != nil
        }
    }

    static func regex(_ raw: String) -> String? {
        var pattern = raw
        while pattern.hasSuffix("/") { pattern.removeLast() }
        guard !pattern.isEmpty else { return nil }
        let anchored = pattern.dropLast().contains("/") || pattern.hasPrefix("/")
        if pattern.hasPrefix("/") { pattern.removeFirst() }
        var out = "", chars = Array(pattern)[...]
        while let char = chars.popFirst() {
            switch char {
            case "*":
                if chars.first == "*" {
                    chars.removeFirst()
                    if chars.first == "/" { chars.removeFirst(); out += "(?:.*/)?" } else { out += ".*" }
                } else { out += "[^/]*" }
            case "?": out += "[^/]"
            case "[":
                if let close = chars.firstIndex(of: "]") {
                    var body = String(chars[chars.startIndex..<close])
                    if body.hasPrefix("!") { body = "^" + body.dropFirst() }
                    out += "[" + body.replacingOccurrences(of: "\\", with: "\\\\") + "]"
                    chars = chars[(close + 1)...]
                } else { out += "\\[" }
            default: out += NSRegularExpression.escapedPattern(for: String(char))
            }
        }
        return (anchored ? "^" : "^(?:.*/)?") + out + "(?:/.*)?$"
    }
}
