import Foundation
import DarvisCore

func textGrabHistoryDamageCheck() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("text-grab-history-damage-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.appendingPathComponent("text-grab-history.json")
    }
    func checked(_ value: Bool, _ label: String) throws {
        if !value { print("FAIL: \(label)"); fflush(stdout) }
        try require(value, label)
    }
    func grab(_ url: URL) throws -> TextGrabHistory {
        var history = TextGrabHistory.load(from: url)
        history.add(TextGrabRecord(text: "new grab", kind: .text, engine: "check", app: nil))
        do { try history.save(to: url) } catch is TextGrabHistory.Unavailable {}
        return history
    }

    let unknown = try folder("a")
    var seed = TextGrabHistory()
    seed.add(TextGrabRecord(text: "first", kind: .text, engine: "check", app: "Safari"))
    seed.add(TextGrabRecord(text: "https://example.com", kind: .link, engine: "check", app: nil))
    try seed.save(to: unknown)
    guard var objects = try JSONSerialization.jsonObject(with: Data(contentsOf: unknown)) as? [[String: Any]], objects.count == 2 else {
        try checked(false, "(a) the seed file is a two-record JSON list"); return
    }
    objects[1]["kind"] = "table"
    try JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted]).write(to: unknown)
    let unknownBefore = try Data(contentsOf: unknown)
    let afterUnknown = try grab(unknown)
    try checked(try Data(contentsOf: unknown) == unknownBefore, "(a) a file with an unknown record kind keeps its bytes after a grab")
    try checked(afterUnknown.isUnavailable && afterUnknown.records.isEmpty, "(a) the history reports unavailable and keeps nothing")
    var cleared = TextGrabHistory.load(from: unknown)
    cleared.remove(UUID()); try? cleared.save(to: unknown) // pattern-ok:
    cleared.clear(); try? cleared.save(to: unknown) // pattern-ok:
    try checked(try Data(contentsOf: unknown) == unknownBefore, "(a) delete-one and clear-all leave the bytes too")
    try checked((try? cleared.save(to: unknown)) == nil, "(a) save refuses while unavailable") // pattern-ok:

    let locked = try folder("b")
    try seed.save(to: locked)
    let lockedBefore = try Data(contentsOf: locked)
    chmod(locked.path, 0o000)
    let afterLocked = try grab(locked)
    chmod(locked.path, 0o600)
    try checked(try Data(contentsOf: locked) == lockedBefore, "(b) an unreadable file keeps its bytes after a grab")
    try checked(afterLocked.isUnavailable, "(b) an unreadable file reports unavailable")
    let readable = TextGrabHistory.load(from: locked)
    try checked(!readable.isUnavailable && readable.records.map(\.text) == ["https://example.com", "first"],
                "(b) once the file reads again, the next load has its records back")
    let blocked = try folder("b-folder")
    try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
    try checked(try grab(blocked).isUnavailable, "(b) a folder at the history path reports unavailable")
    var isFolder: ObjCBool = false
    try checked(FileManager.default.fileExists(atPath: blocked.path, isDirectory: &isFolder) && isFolder.boolValue,
                "(b) a folder at the history path stays a folder")
    let hidden = try folder("b-parent")
    try seed.save(to: hidden)
    let hiddenBefore = try Data(contentsOf: hidden)
    chmod(hidden.deletingLastPathComponent().path, 0o600)
    var whileHidden = TextGrabHistory.load(from: hidden)
    chmod(hidden.deletingLastPathComponent().path, 0o700)
    whileHidden.add(TextGrabRecord(text: "new grab", kind: .text, engine: "check", app: nil))
    try? whileHidden.save(to: hidden) // pattern-ok:
    try checked(whileHidden.isUnavailable && (try Data(contentsOf: hidden)) == hiddenBefore,
                "(b) a file behind an unsearchable folder reports unavailable and keeps its bytes once access returns")

    let missing = try folder("c")
    let fresh = TextGrabHistory.load(from: missing)
    try checked(fresh.records.isEmpty && !fresh.isUnavailable, "(c) no file loads an empty, available history")
    _ = try grab(missing)
    let reloaded = TextGrabHistory.load(from: missing)
    try checked(reloaded.records.map(\.text) == ["new grab"], "(c) the first grab saves a one-record file that loads back")
    print("TEXT_GRAB_HISTORY_DAMAGE_OK")
}
