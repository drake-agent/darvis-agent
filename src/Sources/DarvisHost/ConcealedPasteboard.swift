#if os(macOS)
import AppKit

public enum ConcealedPasteboard {
    @discardableResult
    public static func write(_ text: String, to board: NSPasteboard = .general) -> Int {
        board.clearContents()
        board.writeObjects([ConcealedPasteboardItem(text: text)])
        return board.changeCount
    }
}

final class ConcealedPasteboardItem: NSObject, NSPasteboardWriting {
    private let text: String
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    init(text: String) { self.text = text }

    func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        [.string, Self.concealed, Self.transient]
    }

    func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        []
    }

    func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .string ? text : ""
    }
}
#endif
