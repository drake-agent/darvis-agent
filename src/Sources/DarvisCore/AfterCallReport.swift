import Foundation

public enum AfterCallReport {
    public static let titleLimit = 40

    public static func line(title: String, completed: Bool) -> String {
        let prefix = completed ? "통화 중 맡긴 일이 끝났어요" : "통화 중 맡긴 일이 잘 안 됐어요" // copy:voice
        return prefix + " · " + shortTitle(title)
    }

    public static func shortTitle(_ title: String) -> String {
        let clean = SecretText.redact(title.trimmingCharacters(in: .whitespacesAndNewlines)).text
        guard clean.count > titleLimit else { return clean }
        return String(clean.prefix(titleLimit - 1)) + "…"
    }
}
