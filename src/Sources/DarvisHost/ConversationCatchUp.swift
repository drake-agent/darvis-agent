import Foundation
import DarvisCore

public enum ConversationCatchUp {
    public static let note = "[다른 모델과 나눈 대화 — 참고용] 이 대화에서 다른 모델이 사용자와 나눈 부분이에요. 오래된 것부터 차례로, 마지막이 가장 최근이에요. 참고만 하고, 이번 요청은 prompt예요."
    public static let maximumPairs = 12
    public static let maximumBytes = 16_000
    public static let maximumMessageBytes = 2_000

    public struct Block: Sendable, Equatable {
        public let messages: [ConversationMessage]
        public let omitted: Int
        public static let empty = Block(messages: [], omitted: 0)
        public var isEmpty: Bool { messages.isEmpty && omitted == 0 }
        public init(messages: [ConversationMessage], omitted: Int) { self.messages = messages; self.omitted = omitted }
    }

    public static func capped(_ pairs: [(user: String, answer: String)]) -> Block {
        var kept: [ConversationMessage] = []
        var bytes = 0
        var keptPairs = 0
        for pair in pairs.suffix(maximumPairs).reversed() {
            let user = clean(pair.user), answer = clean(pair.answer)
            let size = user.utf8.count + answer.utf8.count
            if bytes + size > maximumBytes { break }
            bytes += size
            keptPairs += 1
            kept.insert(contentsOf: [.init(role: .user, text: user), .init(role: .assistant, text: answer)], at: 0)
        }
        return Block(messages: kept, omitted: pairs.count - keptPairs)
    }

    public static func noteText(omitted: Int) -> String {
        omitted > 0 ? note + " (이전 대화 \(omitted)개는 길어서 생략했어요)" : note
    }

    public static func payload(_ block: Block) -> [String: Any] {
        guard !block.isEmpty else { return [:] }
        var fields: [String: Any] = ["missedTurnsNote": noteText(omitted: block.omitted),
                                     "missedTurns": block.messages.map { ["role": $0.role.rawValue, "text": $0.text] }]
        if block.omitted > 0 { fields["missedTurnsOmitted"] = block.omitted }
        return fields
    }

    public static func truncated(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        let ellipsis = "…"
        let room = maxBytes - ellipsis.utf8.count
        guard room > 0 else { return "" }
        var result = ""
        var bytes = 0
        for character in text {
            let size = String(character).utf8.count
            if bytes + size > room { break }
            result.append(character)
            bytes += size
        }
        return result + ellipsis
    }

    private static func clean(_ text: String) -> String {
        truncated(SecretText.redact(text).text, maxBytes: maximumMessageBytes)
    }
}
