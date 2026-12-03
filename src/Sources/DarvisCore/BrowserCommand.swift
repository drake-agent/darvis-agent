import Foundation

public enum BrowserCommand {
    public static func parse(_ prompt: String) throws -> BrowserAction? {
        if try ChromeInteractionCommand.parse(prompt) != nil {
            return BrowserAction(browser: .chrome, operation: .interact, value: prompt)
        }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = #"(?:크롬|chrome|사파리|safari)(?:에서|으로|\s+열고)\s+"#
        let searchEnd = #"\s+검색(?:해(?:\s*(?:줘|주세요))?|해요|해주세요)[.!?]?$"#
        let openEnd = #"\s+열어(?:\s*(?:줘|주세요))?[.!?]?$"#
        let patterns: [(String, BrowserOperation)] = [
            (#"^((?:크롬|chrome|사파리|safari))(?:에서|으로|\s+열고)\s+(.+?)"# + searchEnd, .search),
            (#"^((?:크롬|chrome|사파리|safari))(?:에서|으로)\s+(.+?)"# + openEnd, .openPage),
            (#"^search\s+(.+?)\s+in\s+(chrome|safari)$"#, .search),
            (#"^open\s+(.+?)\s+in\s+(chrome|safari)$"#, .openPage)
        ]
        for (index, entry) in patterns.enumerated() {
            guard let parts = capture(entry.0, in: text) else { continue }
            guard text.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw DarvisError.unsupported("브라우저 지시는 한 줄만")
            }
            let browserName = parts[index < 2 ? 0 : 1].lowercased()
            let value = parts[index < 2 ? 1 : 0].trimmingCharacters(in: .whitespaces)
            guard value.range(of: #"검색하고|검색해\s*주고|열고|열어\s*주고|검색하지|열지|결제해|주문해|구매해"#, options: .regularExpression) == nil else {
                throw DarvisError.unsupported("한 번에 한 동작만 · 사이트 열기 또는 검색")
            }
            let browser: BrowserApp = ["safari", "사파리"].contains(browserName) ? .safari : .chrome
            let action = BrowserAction(browser: browser, operation: entry.1, value: value)
            do { _ = try action.destinationURL() } catch {
                if entry.1 == .openPage, !value.contains("://") { throw RequestRoute.Unclaimed(error) }
                throw entry.1 == .search ? DarvisError.unsupported("검색어 없음 또는 길이 초과") : addressError
            }
            return action
        }
        if let parts = capture(#"^(https?://\S+)"# + openEnd, in: text) {
            guard text.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw DarvisError.unsupported("브라우저 지시는 한 줄만")
            }
            let action = BrowserAction(browser: .chrome, operation: .openPage, value: parts[0])
            do { _ = try action.destinationURL() } catch { throw addressError }
            return action
        }
        if capture("^" + prefix + ".*", in: text) != nil ||
            text.range(of: #"^(?:open|search)\s+.*\s+in\s+(?:chrome|safari)"#, options: [.regularExpression, .caseInsensitive]) != nil {
            throw RequestRoute.Unclaimed(DarvisError.unsupported("사이트 열기·검색만 지원 · 예: ‘크롬에서 무선 키보드 검색해 줘’"))
        }
        return nil
    }

    private static var addressError: DarvisError { DarvisError.unsupported("주소 열기 실패 · 공개 https 주소만") }

    private static func capture(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}
