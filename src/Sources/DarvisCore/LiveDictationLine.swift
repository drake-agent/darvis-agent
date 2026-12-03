import Foundation

public struct LiveDictationLine: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case live, locked, final }

    public struct Word: Equatable, Sendable {
        public var text: String
        public var changed: Bool
    }

    public static let highlightSeconds: Double = 1.5

    public private(set) var phase: Phase
    public private(set) var words: [Word]

    public var text: String { words.map(\.text).joined(separator: " ") }
    public var hasChanges: Bool { words.contains(where: \.changed) }

    public static func live(_ partial: String) -> LiveDictationLine {
        LiveDictationLine(phase: .live, words: tokens(partial).map { Word(text: $0, changed: false) })
    }

    public func locked() -> LiveDictationLine {
        LiveDictationLine(phase: .locked, words: words.map { Word(text: $0.text, changed: false) })
    }

    public func finalized(_ final: String) -> LiveDictationLine {
        let shown = words.map(\.text)
        let next = Self.tokens(final)
        let kept = Self.keptIndices(old: shown, new: next)
        return LiveDictationLine(phase: .final,
                                 words: next.enumerated().map { Word(text: $0.element, changed: !kept.contains($0.offset)) })
    }

    public func settled() -> LiveDictationLine {
        LiveDictationLine(phase: phase, words: words.map { Word(text: $0.text, changed: false) })
    }

    private static func tokens(_ text: String) -> [String] {
        SecretText.scrub(text).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func keptIndices(old: [String], new: [String]) -> Set<Int> {
        guard !old.isEmpty, !new.isEmpty else { return [] }
        var table = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                table[i][j] = old[i] == new[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var kept = Set<Int>()
        var i = 0, j = 0
        while i < old.count, j < new.count {
            if old[i] == new[j] { kept.insert(j); i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { i += 1 }
            else { j += 1 }
        }
        return kept
    }
}
