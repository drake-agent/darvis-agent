#if os(macOS)
import AppKit
import DarvisCore

public enum TextGrabClipboard {
    public static func isSecret(_ text: String) -> Bool { SecretText.containsCredentials(text) }

    @discardableResult
    public static func write(_ text: String, to board: NSPasteboard = .general) -> Bool {
        if isSecret(text) {
            ConcealedPasteboard.write(text, to: board)
            return true
        }
        board.clearContents()
        board.setString(text, forType: .string)
        return false
    }

    public static func scrubbed(_ history: TextGrabHistory) -> TextGrabHistory {
        TextGrabHistory(records: history.records.filter { !isSecret($0.text) })
    }
}
#endif
