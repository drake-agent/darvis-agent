import Foundation

public struct AgentPlanItem: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable { case pending, inProgress, completed }
    public var text: String
    public var status: Status
    public var startedAt: Date?
    public init(text: String, status: Status, startedAt: Date? = nil) {
        self.text = text; self.status = status; self.startedAt = startedAt
    }
}

public enum AgentPlan {
    public static let limit = 20
    public static let itemLimit = 120

    public static func claudeTodos(_ input: [String: Any]) -> [AgentPlanItem]? {
        guard let todos = input["todos"] as? [[String: Any]] else { return nil }
        let items = todos.compactMap { todo -> AgentPlanItem? in
            guard let text = clean(todo["content"] as? String ?? "") else { return nil }
            let status: AgentPlanItem.Status
            switch todo["status"] as? String {
            case "in_progress": status = .inProgress
            case "completed": status = .completed
            default: status = .pending
            }
            return AgentPlanItem(text: text, status: status)
        }
        return items.isEmpty ? nil : Array(items.prefix(limit))
    }

    public static func codexPlan(_ plan: [[String: Any]]) -> [AgentPlanItem]? {
        let items = plan.compactMap { entry -> AgentPlanItem? in
            guard let text = clean(entry["step"] as? String ?? "") else { return nil }
            let status: AgentPlanItem.Status
            switch entry["status"] as? String {
            case "inProgress", "in_progress": status = .inProgress
            case "completed": status = .completed
            default: status = .pending
            }
            return AgentPlanItem(text: text, status: status)
        }
        return items.isEmpty ? nil : Array(items.prefix(limit))
    }

    public static func merge(_ plan: [AgentPlanItem], previous: [AgentPlanItem]?, now: Date = Date()) -> [AgentPlanItem] {
        plan.map { item in
            var item = item
            if item.status == .inProgress {
                let old = previous?.first { $0.text == item.text && $0.status == .inProgress }
                item.startedAt = old?.startedAt ?? now
            } else {
                item.startedAt = previous?.first { $0.text == item.text }?.startedAt
            }
            return item
        }
    }

    private static func clean(_ text: String) -> String? {
        let flat = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return nil }
        return flat.count > itemLimit ? String(flat.prefix(itemLimit - 1)) + "…" : flat
    }
}

public enum AgentNarration {
    public static let limit = 140

    public static let instruction = "작업 중에는 다음에 할 일을 한국어 한 문장으로 먼저 말하고, 여러 단계면 계획(할 일 목록)을 먼저 세워 주세요."

    public static func last(_ text: String, complete: Bool = true, limit: Int = limit) -> String? {
        var parts = sentences(text)
        if !complete, let tail = parts.last, !tail.closed { parts.removeLast() }
        guard let sentence = parts.last?.text else { return nil }
        return cap(sentence, limit)
    }

    public static func leading(_ text: String, count: Int = 2, limit: Int = 200) -> String? {
        let parts = sentences(text).prefix(count).map(\.text)
        guard !parts.isEmpty else { return nil }
        return cap(parts.joined(separator: " "), limit)
    }

    private static func cap(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…" : text
    }

    static func sentences(_ text: String) -> [(text: String, closed: Bool)] {
        var result: [(String, Bool)] = []
        let enders: Set<Character> = [".", "!", "?", "。", "！", "？", "…"]
        func push(_ raw: String, closed: Bool) {
            var line = raw.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")
            line = line.replacingOccurrences(of: #"^\s*(#+|[-*•]|\d+[.)])\s+"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if line.contains(where: { $0.isLetter || $0.isNumber }) { result.append((line, closed)) }
        }
        let lines = text.components(separatedBy: .newlines)
        for (index, line) in lines.enumerated() {
            let isLastLine = index == lines.count - 1
            var current = ""
            let characters = Array(line)
            let closers: Set<Character> = ["\"", "'", "”", "’", ")", "」", "』"]
            for (i, character) in characters.enumerated() {
                current.append(character)
                let ends = enders.contains(character) || (closers.contains(character) && i > 0 && enders.contains(characters[i - 1]))
                guard ends else { continue }
                let next = i + 1 < characters.count ? characters[i + 1] : nil
                if next == nil || next!.isWhitespace { push(current, closed: true); current = "" }
            }
            if !current.isEmpty { push(current, closed: !isLastLine) }
        }
        return result
    }
}
