import Foundation
import DarvisCore

extension SelfTest {
    static func scratchDefaultsCheck() async throws {
        let name = "darvis.selftest.scratch-defaults.\(UUID().uuidString)"
        let preferences = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Preferences/\(name).plist")
        let defaults = try unwrapOrFail(ScratchDefaults.suite(name), "scratch suite")
        for key in 0..<5 { defaults.set("x\(key)", forKey: "darvis.scratch.\(key)") }
        try require(ScratchDefaults.suite(name)?.string(forKey: "darvis.scratch.4") == "x4", "scratch defaults: the same name reopens the suite")
        try require(ScratchDefaults.path(name).hasPrefix(ScratchDefaults.folder.path + "/") && ScratchDefaults.path(ScratchDefaults.path(name)) == ScratchDefaults.path(name),
                    "scratch defaults: the suite is in the temp folder, and its path maps to itself")
        let file = ScratchDefaults.file(name)
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(for: .milliseconds(20)) }
        try require(FileManager.default.fileExists(atPath: file.path), "scratch defaults: the plist is written in the temp folder")
        ScratchDefaults.discard(name)
        try await Task.sleep(for: .seconds(2))
        try require(!FileManager.default.fileExists(atPath: preferences.path), "scratch defaults: nothing lands in ~/Library/Preferences")
        try require(!ScratchDefaults.file("app.darvis").path.hasPrefix(preferences.deletingLastPathComponent().path),
                    "scratch defaults: even a real app's name maps into the temp folder, never to the real preferences")
    }
}
