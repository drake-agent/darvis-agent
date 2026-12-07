import Foundation
import DarvisCore

package enum Acknowledgement {
    package enum Category: Equatable, CaseIterable { case screen, act, search, handOff, other }

    package static let delay: TimeInterval = 0.6

    package static func shouldSpeak(elapsed: TimeInterval, answerStarted: Bool, after wait: TimeInterval = delay) -> Bool {
        elapsed >= wait && !answerStarted
    }

    package static func category(for prompt: String, kind: TaskKind, pointed: Bool = false) -> Category {
        if kind.isCodingAgent { return .handOff }
        let text = prompt.lowercased()
        if pointed || text.range(of: #"화면|스크린|가리|가르켜|이거|이것|이건|이걸|여기|저기|읽어|클릭|보여|봐 ?줘|\b(?:screen|look|read|click|point|this|that|here)\b"#,
                                 options: .regularExpression) != nil { return .screen }
        if text.range(of: #"검색|찾아|뉴스|최신|알아봐|날씨|\b(?:search|news|look up|find|weather|latest)\b"#, options: .regularExpression) != nil { return .search }
        if text.range(of: #"열어|열고|켜 ?줘|실행|앱|입력|눌러|스크롤|띄워|\b(?:open|launch|type|press|scroll|app)\b"#, options: .regularExpression) != nil { return .act }
        return .other
    }

    package static func lines(_ category: Category, english: Bool, agent: String = "Claude Code") -> [String] {
        switch (category, english) {
        case (.screen, false): ["볼게요.", "한번 볼게요.", "화면 볼게요."]
        case (.screen, true): ["Let me look.", "Taking a look.", "Let me see."]
        case (.act, false): ["할게요.", "바로 할게요.", "해 볼게요."]
        case (.act, true): ["On it.", "Doing it now.", "Sure, on it."]
        case (.search, false): ["찾아볼게요.", "알아볼게요.", "확인해 볼게요."]
        case (.search, true): ["Let me check.", "Looking it up.", "Checking now."]
        case (.handOff, false): ["\(agent)에 넘길게요.", "\(agent)에 맡길게요."]
        case (.handOff, true): ["Handing it to \(agent).", "Passing it to \(agent)."]
        case (.other, false): ["잠깐만요.", "잠시만요.", "네, 잠깐만요."]
        case (.other, true): ["One moment.", "Just a moment.", "One sec."]
        }
    }

    package static func choose(_ category: Category, english: Bool, agent: String = "Claude Code", avoiding last: String?,
                               pick: (Int) -> Int = { Int.random(in: 0..<$0) }) -> String {
        let all = lines(category, english: english, agent: agent)
        let options = all.filter { $0 != last }
        let pool = options.isEmpty ? all : options
        return pool[min(max(0, pick(pool.count)), pool.count - 1)]
    }

    package static var prewarmCues: [String] {
        var result: [String] = []
        for category in [Category.screen, .act, .search, .other] {
            for english in [false, true] {
                if let first = lines(category, english: english).first {
                    result.append(first)
                }
            }
        }
        result.append(contentsOf: ["바로 볼게요.", "바로 확인해볼게요.", "바로 진행할게요.", "화면 바로 보고 있어요."])
        return result
    }

    package static func isStandardCue(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        for category in Category.allCases {
            for english in [false, true] {
                if lines(category, english: english, agent: "Claude Code").contains(trimmed)
                    || lines(category, english: english, agent: "Codex").contains(trimmed) {
                    return true
                }
            }
        }
        return prewarmCues.contains(trimmed)
    }
}

package struct SpokenOpening {
    package static let characters = 60
    package static let sentences = 2
    package static let wholeUpTo = 3
    private(set) var spokenCharacters = 0
    private(set) var spokenSentences = 0
    private(set) var held: [String] = []
    private(set) var seen = 0

    package init() {}

    package static func asksToReadAloud(_ prompt: String) -> Bool {
        prompt.range(of: #"읽어 ?줘|읽어 ?주|소리 ?내|\bread (?:it|this|that|them)\b|\bread aloud\b|\bread out\b"#,
                     options: [.regularExpression, .caseInsensitive]) != nil
    }

    private var full: Bool { spokenCharacters >= Self.characters || spokenSentences >= Self.sentences }

    package mutating func admit(_ sentence: String) -> Bool {
        seen += 1
        guard !full, held.isEmpty else { held.append(sentence); return false }
        spokenCharacters += sentence.count
        spokenSentences += 1
        return true
    }

    package mutating func finish(remaining: [String]) -> [String] {
        var out: [String] = []
        let total = seen + remaining.count
        if total <= Self.wholeUpTo { out = held + remaining }
        else {
            for sentence in remaining where !full && held.isEmpty {
                spokenCharacters += sentence.count; spokenSentences += 1
                out.append(sentence)
            }
        }
        held = []
        seen = total
        return out
    }

    package static func limit(_ text: String) -> String {
        let parts = sentences(in: text)
        var opening = SpokenOpening()
        var spoken: [String] = []
        for part in parts where opening.admit(part) { spoken.append(part) }
        if parts.count <= Self.wholeUpTo { return text }
        return spoken.joined(separator: " ")
    }

    package static func opening(of text: String) -> String {
        let parts = sentences(in: text)
        if parts.count <= Self.wholeUpTo { return parts.joined(separator: " ") }
        var opening = SpokenOpening()
        return parts.filter { opening.admit($0) }.joined(separator: " ")
    }

    package static func sentences(in text: String) -> [String] {
        var result: [String] = [], current = ""
        let characters = Array(text)
        for index in characters.indices {
            current.append(characters[index])
            let character = characters[index]
            let boundary = character == "\n" || (".!?。！؟？".contains(character)
                && (index + 1 == characters.count || characters[index + 1].isWhitespace))
            if boundary {
                let sentence = SpokenReply.plainText(current)
                if !sentence.isEmpty { result.append(sentence) }
                current = ""
            }
        }
        let rest = SpokenReply.plainText(current)
        if !rest.isEmpty { result.append(rest) }
        return result
    }
}
