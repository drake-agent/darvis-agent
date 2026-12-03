import Foundation

public enum ResearchOpenCommand {
    public static func parse(_ prompt: String, report: ResearchResult) throws -> BrowserAction? {
        let text = try ResearchCommand.followUpText(prompt)
        let number = #"(첫\s*번째|두\s*번째|세\s*번째|[0-9]{1,3}\s*번)"#
        let browser = #"(크롬|chrome|사파리|safari)"#
        let item = number + #"\s*(?:제품|상품|후보|결과)?(?:을|를)?\s*"#
        let ending = #"열어\s*(?:줘|주세요)?[.!?]?$"#
        let patterns = [
            "^" + item + "(?:" + browser + #"(?:에서|으로)\s*)?"# + ending,
            "^" + browser + #"(?:에서|으로)\s*"# + item + ending,
            #"^open\s+(?:result|product|candidate)\s+([0-9]{1,3})(?:\s+in\s+(chrome|safari))?[.!?]?$"#
        ]
        for (patternIndex, pattern) in patterns.enumerated() {
            let regex = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            guard prompt.rangeOfCharacter(from: .controlCharacters) == nil, report.isComplete else { throw DarvisError.invalidRequest }
            func part(_ index: Int) -> String {
                Range(match.range(at: index), in: text).map { String(text[$0]).lowercased() } ?? ""
            }
            let ordinal = part(patternIndex == 1 ? 2 : 1).filter { !$0.isWhitespace }
            let browserName = part(patternIndex == 1 ? 1 : 2)
            let spoken = SpokenNumber.koreanOrdinals.first { $0.0 == ordinal }?.1
            let index = (spoken ?? Int(ordinal.replacingOccurrences(of: "번", with: "")) ?? 0) - 1
            guard report.candidates.indices.contains(index), let page = report.candidates[index].page,
                  report.candidates[index].issue == nil else {
                throw DarvisError.unsupported("카드에 없는 후보 번호 · 확인한 출처만 열기")
            }
            let action = BrowserAction(browser: ["사파리", "safari"].contains(browserName) ? .safari : .chrome,
                                       operation: .openPage, value: page.sourceURL.absoluteString)
            _ = try action.destinationURL()
            return action
        }
        if text.range(of: #"열어|열지|열고|(?:^|\s)open(?:\s|$)"#, options: [.regularExpression, .caseInsensitive]) != nil {
            throw DarvisError.unsupported("열 출처 번호 필요 · 예: ‘사파리에서 1번 열어 줘’")
        }
        return nil
    }
}
