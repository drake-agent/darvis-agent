import Foundation
#if os(macOS)
import AppKit
import DarvisCore
import DarvisHost

func textGrabClipboardCheck() throws {
    let board = NSPasteboard(name: NSPasteboard.Name("darvis-text-grab-clipboard-\(UUID().uuidString)"))
    defer { board.clearContents() }
    let secret = "password=synthetic-test-only"
    let plain = "Hotel Sternenfeld"
    func types() -> [String] { (board.types ?? []).map(\.rawValue) }
    func checked(_ value: Bool, _ label: String) throws {
        if !value { print("FAIL: \(label)"); fflush(stdout) }
        try require(value, label)
    }

    let concealed = TextGrabClipboard.write(secret, to: board)
    try checked(concealed, "a credential-looking grab is written concealed")
    try checked(board.string(forType: .string) == secret, "the concealed grab still reads back as text")
    try checked(types().contains("org.nspasteboard.ConcealedType") && types().contains("org.nspasteboard.TransientType"),
                "the concealed grab carries the concealed and transient markers")

    let plainConcealed = TextGrabClipboard.write(plain, to: board)
    try checked(!plainConcealed, "ordinary text is written plain")
    try checked(board.string(forType: .string) == plain, "ordinary text reads back")
    try checked(!types().contains("org.nspasteboard.ConcealedType"), "ordinary text has no concealed marker")

    try checked(TextGrabClipboard.isSecret(secret), "isSecret is true for credential-looking text")
    try checked(!TextGrabClipboard.isSecret(plain), "isSecret is false for ordinary text")

    let history = TextGrabHistory(records: [TextGrabRecord(text: "a", kind: .text, engine: "check", app: nil),
                                          TextGrabRecord(text: secret, kind: .text, engine: "check", app: nil),
                                          TextGrabRecord(text: "b", kind: .text, engine: "check", app: nil)])
    let kept = TextGrabClipboard.scrubbed(history).records.map(\.text)
    try checked(kept == ["a", "b"], "a loaded history drops credential-looking records and keeps the rest in order")
    print("DARVIS_TEXT_GRAB_CLIPBOARD_OK")
}
#else
func textGrabClipboardCheck() throws {
    throw CheckError.failed("text grab clipboard is a macOS check")
}
#endif
