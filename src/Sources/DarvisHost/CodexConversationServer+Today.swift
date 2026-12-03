import Foundation

extension CodexConversationServer {
    package static func today() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd EEEE"
        return formatter.string(from: Date())
    }
}
