#if os(macOS)
import Foundation
import Darwin
import DarvisCore
import DarvisHost
import DarvisChrome

extension SelfTest {
    static func chromeAmbientCheck() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-chrome-ambient-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let chrome = "com.google.Chrome"
        let me = getpid()

        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--chrome-native-fixture", "app.darvis.chrome.ambient-\(UUID().uuidString.prefix(8))"]
        var environment = ProcessInfo.processInfo.environment
        environment["DARVIS_AMBIENT_DIR"] = folder.path
        environment["DARVIS_AMBIENT_FOR_ID"] = chrome
        environment["DARVIS_CHROME_KEY_DIR"] = folder.appendingPathComponent("key").path
        process.environment = environment
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.standardError
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            let deadline = Date().addingTimeInterval(3)
            while process.isRunning && Date() < deadline { usleep(20_000) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        guard let ready = try ChromeNativeBridge.readFrame(from: output.fileHandleForReading),
              String(decoding: ready, as: UTF8.self).contains("ready") else { throw CheckError.failed("chrome ambient: the bridge did not start") }
        let descriptor = folder.appendingPathComponent("\(chrome).\(me).for.\(process.processIdentifier).json")
        for _ in 0..<60 where !FileManager.default.fileExists(atPath: descriptor.path) { try await Task.sleep(for: .milliseconds(50)) }
        let file = try JSONSerialization.jsonObject(with: Data(contentsOf: descriptor)) as? [String: Any]
        let target = file?["for"] as? [String: Any]
        try require(target?["id"] as? String == chrome && target?["pid"] as? Int == Int(me)
                    && (file?["app"] as? [String: Any])?["id"] as? String == ChromeAmbient.helperID,
                    "chrome ambient: the bridge writes a helper descriptor for its parent browser")

        let row: [String: Any] = ["id": "row-2", "role": "Row", "title": "보고서 쓰기", "selected": true]
        let document: [String: Any] = ["id": "t-7", "role": "Document", "title": "Tasks", "url": "http://localhost:5173/tasks", "focused": true,
                                       "children": [["id": "tasks", "role": "List", "focused": true, "children": [row]]]]
        let plans: [(ambient: [String: Any]?, delay: Int)] = [
            (["sensitive": false, "display": ["title": "Tasks", "detail": "localhost:5173"], "nodes": [document]], 0),
            (["display": ["title": "Example Domain"], "nodes": [["id": "t-8", "role": "Document", "focused": true,
                "children": [["id": "sel-8-1", "role": "Text", "text": "Example Domain", "selected": true, "focused": true]]]]], 0),
            (["sensitive": false, "nodes": [document]], 400)]
        let responder = Task.detached {
            for plan in plans {
                guard let frame = try ChromeNativeBridge.readFrame(from: output.fileHandleForReading),
                      let request = try JSONSerialization.jsonObject(with: frame) as? [String: String],
                      request["operation"] == "ambientCurrent", let id = request["id"] else { throw CheckError.failed("chrome ambient: bad bridge request") }
                if plan.delay > 0 { try await Task.sleep(for: .milliseconds(plan.delay)) }
                var reply: [String: Any] = ["id": id]
                if let ambient = plan.ambient { reply["ambient"] = ambient }
                try ChromeNativeBridge.writeFrame(JSONSerialization.data(withJSONObject: reply), to: input.fileHandleForWriting)
            }
        }
        let reader = AmbientContextReader(folder: folder, timeout: 0.5)
        let first = try await reader.read(bundleID: chrome, pid: me).ambientValue("chrome ambient reading")
        try require(first.descriptor.forAppID == chrome && !first.answer.sensitive && first.answer.root.title == chrome
                    && first.answer.selected(limit: 12).map(\.id) == ["row-2"] && first.answer.focusPath.map(\.id) == ["t-7", "tasks"]
                    && first.answer.displayTitle == "Tasks",
                    "chrome ambient: Darvis reads the opted-in page's selected row through the bridge, as Chrome's helper")
        let summary = AmbientSummary.from(first.answer, appName: "Google Chrome", secondHand: true) { text, limit in text.map { String($0.prefix(limit)) } }
        try require(summary.payload["via"] as? String == "helper" && (summary.payload["selected"] as? [[String: Any]])?.first?["id"] as? String == "row-2",
                    "chrome ambient: moment.ambient.selected has row-2, marked as a helper's answer")
        let second = try await reader.read(bundleID: chrome, pid: me).ambientValue("chrome ambient sensitive reading")
        try require(second.answer.sensitive, "chrome ambient: an answer not marked sensitive: false is sent as sensitive")
        let started = Date()
        let late = try await reader.read(bundleID: chrome, pid: me).ambientValue("chrome ambient late reading")
        try require(late.answer.root.children.isEmpty && late.answer.root.role == "Application" && Date().timeIntervalSince(started) < 0.4,
                    "chrome ambient: a late extension gives Application only within the host's budget")
        try await responder.value
        try require(await reader.read(bundleID: "com.apple.Safari", pid: me) == nil, "chrome ambient: the helper answers only for its parent's app id")

        try input.fileHandleForWriting.close()
        for _ in 0..<60 where FileManager.default.fileExists(atPath: descriptor.path) { try await Task.sleep(for: .milliseconds(50)) }
        try require(!FileManager.default.fileExists(atPath: descriptor.path), "chrome ambient: the descriptor is removed when the port closes")
        print("DARVIS_CHROME_AMBIENT_OK")
    }
}
#endif
