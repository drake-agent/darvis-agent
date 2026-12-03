import Foundation

public enum ChromeTabCommand {
    public static func matches(_ prompt: String) -> Bool {
        guard prompt.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.range(of: #"^(?:(?:크롬|chrome)(?:에서|의)?\s*(?:현재|지금|이)\s*탭(?:을)?\s*읽어(?:\s*(?:줘|주세요))?|read\s+(?:the\s+)?current\s+chrome\s+tab)[.!?]?$"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }
}
