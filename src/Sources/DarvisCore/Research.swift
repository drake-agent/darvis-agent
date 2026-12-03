import Foundation

public enum ResearchCommand {
    public static func followUpText(_ prompt: String) throws -> String {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 1000, text.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DarvisError.invalidRequest
        }
        return text
    }
    public static func parse(_ prompt: String) throws -> String? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [#"^(.+?)\s+(?:검색해서|검색하고|찾아서)\s*비교해\s*(?:줘|주세요)[.!?]?$"#, #"^research\s+(.+)$"#]
        for pattern in patterns {
            let regex = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            let query = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, query.utf8.count <= 1000, text.rangeOfCharacter(from: .controlCharacters) == nil else { throw DarvisError.invalidRequest }
            return query
        }
        return nil
    }
}

public struct ResearchPoint: Codable, Sendable, Equatable {
    public var label: String
    public var value: String
    public var quote: String
    public init(label: String, value: String, quote: String) { self.label = label; self.value = value; self.quote = quote }
}

public struct ResearchCandidate: Codable, Sendable, Equatable {
    public var name: String
    public var sourceURL: URL
    public var points: [ResearchPoint]
    public init(name: String, sourceURL: URL, points: [ResearchPoint]) { self.name = name; self.sourceURL = sourceURL; self.points = points }
}

public struct ResearchDraft: Codable, Sendable, Equatable {
    public var summary: String
    public var candidates: [ResearchCandidate]
    public var caveats: [String]
    public static func decode(_ text: String, minimumCandidates: Int = 2) throws -> Self {
        if text.utf8.count <= 32_000,
           let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
           Set(object.keys) == ["error"], object["error"] as? String == "insufficient evidence" {
            throw DarvisError.unsupported("비교 후보 근거 부족 · 후보 이름·조건을 더 자세히")
        }
        do { return try validatedDecode(text, minimumCandidates: minimumCandidates) }
        catch { throw DarvisError.unsupported("비교 결과 형식·출처 확인 실패 · 조건 줄여 다시 맡기기") }
    }
    private static func validatedDecode(_ text: String, minimumCandidates: Int) throws -> Self {
        guard text.utf8.count <= 32_000 else { throw DarvisError.invalidRequest }
        let data = Data(text.utf8)
        guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any], Set(raw.keys) == ["summary", "candidates", "caveats"],
              let candidates = raw["candidates"] as? [[String: Any]], candidates.allSatisfy({ candidate in
                  Set(candidate.keys) == ["name", "sourceURL", "points"] &&
                  (candidate["points"] as? [[String: Any]])?.allSatisfy({ Set($0.keys) == ["label", "value", "quote"] }) == true
              }) else { throw DarvisError.invalidRequest }
        let draft = try JSONDecoder().decode(Self.self, from: data)
        guard (1...2).contains(minimumCandidates), validText(draft.summary, limit: 1600), (minimumCandidates...3).contains(draft.candidates.count), draft.caveats.count <= 4,
              draft.caveats.allSatisfy({ validText($0, limit: 400) }), Set(draft.candidates.map(\.sourceURL)).count == draft.candidates.count else { throw DarvisError.invalidRequest }
        for candidate in draft.candidates {
            guard validText(candidate.name, limit: 160), (1...4).contains(candidate.points.count),
                  candidate.sourceURL.scheme == "https", candidate.sourceURL.fragment == nil else { throw DarvisError.invalidRequest }
            _ = try WebReadCommand.validatedURL(candidate.sourceURL.absoluteString)
            for point in candidate.points {
                guard validText(point.label, limit: 80), validText(point.value, limit: 600),
                      validText(point.quote, limit: 800), point.quote.count >= 8 else { throw DarvisError.invalidRequest }
            }
        }
        return draft
    }
    private static func validText(_ text: String, limit: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= limit &&
        !text.unicodeScalars.contains { scalar in
            (CharacterSet.controlCharacters.contains(scalar) && scalar.value != 10 && scalar.value != 9) ||
            (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
        }
    }
}

public struct ResearchSource: Codable, Sendable, Equatable, Identifiable {
    public var id: String { sourceURL.absoluteString }
    public var name: String
    public var sourceURL: URL
    public var points: [ResearchPoint]
    public var page: WebPageContent?
    public var issue: String?
    public init(name: String, sourceURL: URL, points: [ResearchPoint], page: WebPageContent? = nil, issue: String? = nil) {
        self.name = name; self.sourceURL = sourceURL; self.points = points; self.page = page; self.issue = issue
    }
}

public struct ResearchResult: Codable, Sendable, Equatable {
    public var summary: String?
    public var candidates: [ResearchSource]
    public var caveats: [String]
    public var engine: String?
    public var isFollowUp: Bool?
    public var readableCount: Int { candidates.filter { $0.page != nil && $0.issue == nil && !$0.points.isEmpty }.count }
    public var isComplete: Bool { readableCount >= (isFollowUp == true ? 1 : 2) && readableCount == candidates.count }
    public init(summary: String?, candidates: [ResearchSource], caveats: [String], engine: String? = nil, isFollowUp: Bool? = nil) {
        self.summary = summary; self.candidates = candidates; self.caveats = caveats; self.engine = engine; self.isFollowUp = isFollowUp
    }
}
