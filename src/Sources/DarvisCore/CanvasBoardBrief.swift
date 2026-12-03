import Foundation

public struct CanvasBoardBrief: Codable, Sendable, Equatable {
    public struct Line: Codable, Sendable, Equatable {
        public var text: String
        public var target: String?
        public init(text: String, target: String? = nil) { self.text = text; self.target = target }
    }

    public private(set) var decisions: [Line] = []
    public private(set) var questions: [Line] = []
    public private(set) var instructions: [String] = []

    public static let keep = 5
    public static let lineLimit = 140
    public static let blockLimit = 1_500
    public static let heading = "보드 브리프" // copy:prompt

    public init() {}

    public var isEmpty: Bool { decisions.isEmpty && questions.isEmpty && instructions.isEmpty }

    public static func asksClear(_ words: String) -> Bool {
        words.trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^(?:보드\s*)?브리프\s*(?:를|을)?\s*(?:비워|지워|초기화)(?:\s*(?:줘|주세요|해|해\s*줘))?[.!~]?$"#,
                                                                options: .regularExpression) != nil
    }

    public static func settles(_ words: String) -> Bool {
        let flat = words.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".!~ "))
        if flat.range(of: #"(?:이걸로|그걸로|저걸로|이거로|그거로|정했어|정할게|결정했|결정이야|확정)"#, options: .regularExpression) != nil { return true }
        if flat.count <= 30, flat.range(of: #"(?:으로|로)\s*(?:할게|하자|갈게|가자)$"#, options: .regularExpression) != nil { return true }
        return flat.range(of: #"^(?:[A-Za-z]|[0-9]+번|[A-Za-z]안)\s*(?:으로|로)(?:\s*(?:하자|할게|가자|해|해\s*줘|갈게))?$"#, options: .regularExpression) != nil
    }

    public static func asks(_ words: String) -> Bool {
        let flat = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return false }
        if flat.hasSuffix("?") || flat.hasSuffix("？") { return true }
        return flat.range(of: #"(?:까|나요|니|냐|어때|일까|인가|는지)\s*[.]?$"#, options: .regularExpression) != nil
    }

    static func cut(_ text: String) -> String {
        let flat = SecretText.redactNamed(SecretText.scrub(text)).split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > lineLimit ? String(flat.prefix(lineLimit - 1)) + "…" : flat
    }

    public mutating func note(_ words: String, target: String?) {
        let line = Self.cut(words)
        guard !line.isEmpty else { return }
        instructions.append(line)
        if instructions.count > Self.keep { instructions.removeFirst(instructions.count - Self.keep) }
        if Self.settles(words) {
            decisions.append(Line(text: line, target: target))
            if decisions.count > Self.keep { decisions.removeFirst(decisions.count - Self.keep) }
        }
        if Self.asks(words) {
            questions.append(Line(text: line, target: target))
            if questions.count > Self.keep { questions.removeFirst(questions.count - Self.keep) }
        } else if let target {
            answered(target)
        }
    }

    public mutating func decided(_ text: String, target: String?) {
        decisions.append(Line(text: Self.cut(text), target: target))
        if decisions.count > Self.keep { decisions.removeFirst(decisions.count - Self.keep) }
    }

    public mutating func answered(_ target: String) { questions.removeAll { $0.target == target } }

    public mutating func clear() { self = CanvasBoardBrief() }

    public var block: String? { block(fitting: Self.blockLimit) }

    public func block(fitting bytes: Int, characters: Int = .max) -> String? {
        guard !isEmpty else { return nil }
        var decisions = self.decisions.map(\.text), questions = self.questions.map(\.text), instructions = self.instructions
        func text() -> String {
            var parts = [Self.heading]
            if !decisions.isEmpty { parts.append("정한 것:\n" + decisions.map { "- " + $0 }.joined(separator: "\n")) } // copy:prompt
            if !questions.isEmpty { parts.append("남은 질문:\n" + questions.map { "- " + $0 }.joined(separator: "\n")) } // copy:prompt
            if !instructions.isEmpty { parts.append("최근 지시:\n" + instructions.map { "- " + $0 }.joined(separator: "\n")) } // copy:prompt
            return SecretText.scrub(parts.joined(separator: "\n"))
        }
        var out = text()
        while out.utf8.count > min(bytes, Self.blockLimit) || out.utf16.count > characters {
            if !instructions.isEmpty { instructions.removeFirst() }
            else if !questions.isEmpty { questions.removeFirst() }
            else if !decisions.isEmpty { decisions.removeFirst() }
            else { return nil }
            out = text()
        }
        guard out != Self.heading, !SecretText.refusesCodingSend(out, paths: []) else { return nil }
        return out
    }

    public func leading(_ text: String) -> String {
        guard let block else { return text }
        return block + "\n\n" + text
    }

    public func leading(card body: String, limit: Int = 3_000) -> String {
        let room = limit - body.utf16.count - 2
        guard room > Self.heading.utf16.count, let block = block(fitting: Self.blockLimit, characters: room) else { return body }
        return block + "\n\n" + body
    }

    public static func withoutBlock(_ text: String) -> String {
        guard text.hasPrefix(heading + "\n"), let end = text.range(of: "\n\n") else { return text }
        return String(text[end.upperBound...])
    }

    public static let leftOut = "보드 브리프 빼고 보냄 · 비밀로 보이는 내용"
}
