import Foundation
import NaturalLanguage

public struct WorkDraftRequirements: Codable, Sendable, Equatable {
    public var sentenceCounts: [Int]
    public var sentenceRule: String
    public var sourceRequired: Bool
    public var practiceRequired: Bool

    public init(goal: String, instruction: String) {
        let request = goal + "\n" + instruction
        let numbers = SpokenNumber.words(upTo: 10)
        let pattern = #"(?i)(?<![\p{L}\d])([0-9]+|one|two|three|four|five|six|seven|eight|nine|ten|한|두|세|네|다섯|여섯|일곱|여덟|아홉|열)\s*(?:문장|(?:body\s+)?sentences?\b)"#
        let matches = Self.matches(pattern, in: request)
        let rules = Set(matches.compactMap { match -> String? in
            guard let range = Range(match.range, in: request) else { return nil }
            let before = String(request[..<range.lowerBound].suffix(24))
            let after = String(request[range.upperBound...].prefix(8))
            if before.range(of: #"(?i)(?:최대|at most|no more than|up to)\s*$"#, options: .regularExpression) != nil || after.range(of: #"^\s*(?:이내|이하)"#, options: .regularExpression) != nil { return "maximum" }
            if before.range(of: #"(?i)(?:최소|at least|no fewer than)\s*$"#, options: .regularExpression) != nil || after.range(of: #"^\s*이상"#, options: .regularExpression) != nil { return "minimum" }
            return "exact"
        })
        sentenceRule = rules.count > 1 ? "conflict" : (rules.first ?? "exact")
        sentenceCounts = Array(Set(matches.compactMap { match in
            guard let range = Range(match.range(at: 1), in: request) else { return nil }
            let number = String(request[range]).lowercased()
            return Int(number) ?? numbers[number]
        })).sorted()
        sourceRequired = request.range(of: #"(?i)출처|\bsource\s+(?:url|link|citation)|\bcite\b"#, options: .regularExpression) != nil
        practiceRequired = request.range(of: #"(?i)연습|가상|\b(?:practice|fictional|hypothetical)\b"#, options: .regularExpression) != nil
    }

    public var summary: String {
        let qualifier = sentenceRule == "maximum" ? "최대 " : sentenceRule == "minimum" ? "최소 " : ""
        var parts = sentenceCounts.map { "본문 \(qualifier)\($0)문장" }
        if sourceRequired { parts.append("근거의 출처 링크") }
        if practiceRequired { parts.append("연습·가상 표시") }
        return parts.isEmpty ? "빈 글·문서 길이 검사" : parts.joined(separator: " · ")
    }

    public func issues(in text: String, sources: [String]) -> [String] {
        var issues: [String] = []
        let body = text.components(separatedBy: .newlines).filter { line in
            line.range(of: #"(?i)^\s*(?:출처|sources?)\s*:"#, options: .regularExpression) == nil
        }.joined(separator: "\n")
            .replacingOccurrences(of: #"\[(?:연습 시나리오|가상 시나리오|Practice scenario)\]"#, with: "", options: [.regularExpression, .caseInsensitive])
        if sentenceCounts.count > 1 || sentenceRule == "conflict" { issues.append("문장 수 조건이 서로 달라요. 작업 지시를 확인해 주세요.") }
        else if let count = sentenceCounts.first {
            if !(1...50).contains(count) { issues.append("검사할 본문 문장 수는 1~50문장이어야 해요.") }
            else {
                let actual = Self.sentenceCount(body)
                let passed = sentenceRule == "maximum" ? actual > 0 && actual <= count : sentenceRule == "minimum" ? actual >= count : actual == count
                let qualifier = sentenceRule == "maximum" ? "최대" : sentenceRule == "minimum" ? "최소" : "정확히"
                if !passed { issues.append("본문은 \(qualifier) \(count)문장이어야 해요. 현재 \(actual)문장입니다. 출처 줄과 연습 표시는 문장 수에서 제외합니다.") }
            }
        }
        if sourceRequired {
            let allowed = Set(sources.flatMap(Self.urls))
            let found = Set(Self.urls(text))
            if allowed.isEmpty { issues.append("출처로 사용할 선행 자료의 URL이 없어요. 출처를 지어내면 안 됩니다.") }
            else if found.isDisjoint(with: allowed) { issues.append("선행 자료에 있는 실제 출처 URL을 적어 주세요.") }
            if !found.isSubset(of: allowed) { issues.append("선행 자료에 없는 URL을 출처로 넣지 마세요.") }
        }
        if practiceRequired && text.range(of: #"(?i)연습|가상|\b(?:practice|fictional|hypothetical)\b"#, options: .regularExpression) == nil {
            issues.append("[연습 시나리오] 표시가 필요해요.")
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { issues.append("초안이 비어 있어요.") }
        if text.utf8.count > 7000 { issues.append("초안을 7,000 UTF-8 바이트 이내로 줄여 주세요.") }
        return issues
    }

    public static func sentenceCount(_ text: String) -> Int {
        let body = text.replacingOccurrences(of: #"(?:https?://|darvis-screen://window/)[^\s<>]+"#, with: "URL", options: .regularExpression)
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = body
        var count = 0
        tokenizer.enumerateTokens(in: body.startIndex..<body.endIndex) { range, _ in
            if body[range].rangeOfCharacter(from: .letters) != nil { count += 1 }
            return true
        }
        return count
    }

    private static func urls(_ text: String) -> [String] {
        matches(#"(?:https?://|darvis-screen://window/)[^\s<>\[\]()]+"#, in: text).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;!?\""))
                .replacingOccurrences(of: #"/$"#, with: "", options: .regularExpression)
        }
    }
    private static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
    }
}

public struct WorkDraftCheck: Codable, Sendable, Equatable {
    public var requirements: WorkDraftRequirements
    public var repairs: Int
    public var screenQuotes: [String: String]?
    public var groundingPassed: Bool?
    public init(requirements: WorkDraftRequirements, repairs: Int) { self.requirements = requirements; self.repairs = repairs }
}
