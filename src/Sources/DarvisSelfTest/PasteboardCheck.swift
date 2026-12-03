import Foundation
#if os(macOS)
import AppKit
import DarvisHost

func pasteboardCheck() throws {
    let board = NSPasteboard(name: NSPasteboard.Name("darvis-pasteboard-\(UUID().uuidString)"))
    defer { board.clearContents() }
    let change = ConcealedPasteboard.write("pair-code-7", to: board)
    let types = (board.types ?? []).map(\.rawValue)
    let readable = board.string(forType: .string) == "pair-code-7"
    let marked = types.contains("org.nspasteboard.ConcealedType") && types.contains("org.nspasteboard.TransientType")
    try require(readable && change == board.changeCount, "the string is written and the change count is from that write")
    try require(marked, "concealed and transient markers stay on the same item as the string")
    let accepted = MomentContext.acceptClipboard(tracked: change, before: change, after: change, typesBefore: types, typesAfter: [])
    try require(!accepted, "a concealed clipboard is left out of the moment")
}
#else
func pasteboardCheck() throws {
    throw CheckError.failed("pasteboard markers are a macOS check")
}
#endif
