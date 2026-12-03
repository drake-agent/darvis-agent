import Foundation

public struct ChromeInteractionStep: Codable, Sendable, Equatable {
    public let operation: String
    public let label: String
    public let value: String?
}

public enum ChromeInteractionCommand {
    public static func parse(_ prompt: String) throws -> [ChromeInteractionStep]? {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prefix = text.range(of: #"^(?:크롬|chrome)(?:에서|\s+현재\s*탭에서)\s+"#, options: [.regularExpression, .caseInsensitive]),
              text.range(of: "클릭|입력|click|type", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        guard text.utf8.count <= 8000 else { throw DarvisError.invalidRequest }
        var rest = String(text[prefix.upperBound...])
        var steps: [ChromeInteractionStep] = []
        let quote = #"["'“‘]([^"'”’\n]+)["'”’]"#
        let input = try NSRegularExpression(pattern: "^" + quote + #"(?:에|\s*칸에)\s*"# + quote + #"(?:을|를)?\s*입력"#)
        let click = try NSRegularExpression(pattern: "^" + quote + #"(?:을|를|\s*버튼을)?\s*클릭"#)
        while !rest.isEmpty, steps.count < 8 {
            let range = NSRange(rest.startIndex..., in: rest)
            if let match = input.firstMatch(in: rest, range: range), let label = Range(match.range(at: 1), in: rest),
               let value = Range(match.range(at: 2), in: rest), let whole = Range(match.range, in: rest) {
                steps.append(.init(operation: "type", label: String(rest[label]), value: String(rest[value])))
                rest = String(rest[whole.upperBound...])
            } else if let match = click.firstMatch(in: rest, range: range), let label = Range(match.range(at: 1), in: rest),
                      let whole = Range(match.range, in: rest) {
                steps.append(.init(operation: "click", label: String(rest[label]), value: nil))
                rest = String(rest[whole.upperBound...])
            } else { throw syntax }
            if let end = rest.range(of: #"^(?:해\s*(?:줘|주세요)?|해주세요)?[.!?]?\s*$"#, options: .regularExpression), end.lowerBound == rest.startIndex {
                rest = ""; break
            }
            guard let separator = rest.range(of: #"^(?:하고|한\s*뒤|한\s*다음|,|\s*그리고)\s*"#, options: .regularExpression) else { throw syntax }
            rest = String(rest[separator.upperBound...])
            guard !rest.isEmpty else { throw syntax }
        }
        guard rest.isEmpty, !steps.isEmpty, steps.allSatisfy({ !$0.label.isEmpty && $0.label.utf8.count <= 300 && ($0.value?.utf8.count ?? 0) <= 2000 }) else { throw syntax }
        return steps
    }
    private static var syntax: DarvisError {
        DarvisError.unsupported("Chrome 동작 해석 실패 · 버튼·칸 이름은 따옴표로")
    }
}
