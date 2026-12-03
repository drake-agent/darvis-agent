import Foundation
import NaturalLanguage
import DarvisCore

enum ConversationTextReference {
    static let contextTruncationMarker = "\n[대화 내용 일부 생략]"
    private enum Position { case first, last }
    private enum Source { case original, translated }

    static func reply(to prompt: String, context: [ConversationMessage]) -> String? {
        guard !context.isEmpty,
              matches(#"방금|직전|원문|번역|original|translated|translation|previous"#, prompt),
              !matches(#"[「『“\"':：]|[가-힣]+(?:으)?로\s+(?:번역|말|답)|말고|하지\s*마|않|그리고|설명|의미|뜻|\b(?:translate|explain|meaning|and|also|not)\b"#, prompt) else { return nil }
        let position: Position
        if matches(#"(?:첫\s*(?:번째\s*)?(?:단어|낱말|어절)만|first\s+word\s+only|only\s+the\s+first\s+word)"#, prompt) {
            position = .first
        } else if matches(#"(?:마지막\s*(?:단어|낱말|어절)만|last\s+word\s+only|only\s+the\s+last\s+word)"#, prompt) {
            position = .last
        } else { return nil }
        guard !matches(#"첫.*마지막|first.*last|마지막.*첫|last.*first"#, prompt) else { return nil }

        let languages: [(String, NLLanguage)] = [
            (#"영어|영문|\bEnglish\b"#, .english), (#"한국어|한글|국문|\bKorean\b"#, .korean),
            (#"프랑스어|\bFrench\b"#, .french),
            (#"독일어|\bGerman\b"#, .german), (#"스페인어|\bSpanish\b"#, .spanish)
        ]
        let requestedLanguages = languages.filter { matches($0.0, prompt) }.map(\.1)
        guard requestedLanguages.count <= 1 else { return nil }
        let language = requestedLanguages.first
        let original = matches(#"원문|\boriginal\b|\bsource\b"#, prompt)
        let translated = matches(#"번역문|\btranslation\b|translated\s+(?:text|sentence)"#, prompt)
        guard !(original && translated) else { return clarification }
        let source: Source? = original ? .original : translated ? .translated : nil

        for index in context.indices.reversed() where context[index].role == .user {
            guard let sourceText = translationSource(context[index].text) else {
                if matches(#"번역\s*(?:해|하)|\btranslate\b"#, context[index].text) { return clarification }
                continue
            }
            guard index + 1 < context.count, context[index + 1].role == .assistant else { return clarification }
            let translatedText = context[index + 1].text
            let candidates: [String]
            switch source {
            case .original: candidates = [sourceText]
            case .translated: candidates = [translatedText]
            case nil: candidates = [sourceText, translatedText]
            }
            let matching = candidates.filter { text in
                guard let language else { return true }
                return NLLanguageRecognizer.dominantLanguage(for: text) == language
            }
            guard matching.count == 1, let text = matching.first,
                  !text.contains(contextTruncationMarker),
                  let expression = try? NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}]+(?:['’\-][\p{L}\p{M}\p{N}]+)*"#) else { return clarification }
            let words = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
            guard let word = position == .first ? words.first : words.last,
                  let range = Range(word.range, in: text) else { return clarification }
            return String(text[range])
        }
        return context.contains(where: { $0.role == .user && matches(#"번역\s*(?:해|하)|\btranslate\b"#, $0.text) }) ? clarification : nil
    }

    private static let clarification = "원문과 번역문 중 어느 문장의 단어를 말씀하시나요? 문장이나 언어를 지정해 주세요."

    private static func translationSource(_ prompt: String) -> String? {
        let patterns = [
            #"^\s*(?:다음\s*(?:문장|글|텍스트)(?:을|를)?\s*)?[가-힣]+(?:으)?로\s*번역[^:：\n]*[:：\n]\s*(.+?)\s*$"#,
            #"^\s*(.+?)(?:을|를)?\s+[가-힣]+(?:으)?로\s*번역(?:해\s*(?:줘|주세요|줬으면\s*해)|해|해주세요|하라|해라)?[.!?。！？\s]*$"#,
            #"^\s*translate\s+(?:the\s+following\s+)?(?:text\s+)?(?:into|to)\s+[a-z]+\s*[:：\n]\s*(.+?)\s*$"#,
            #"^\s*translate\s+(.+?)\s+(?:into|to)\s+[a-z]+[.!?\s]*$"#
        ]
        for pattern in patterns {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                  let match = expression.firstMatch(in: prompt, range: NSRange(prompt.startIndex..., in: prompt)),
                  let range = Range(match.range(at: 1), in: prompt) else { continue }
            let text = String(prompt[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’「」『』"))
            return text.isEmpty ? nil : text
        }
        return nil
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
