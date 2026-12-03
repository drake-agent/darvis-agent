import Foundation
import DarvisCore

extension SelfTest {
    static func traceCLICheck() async throws {
        setbuf(stdout, nil)
        let tool = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("darvis-trace")
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { throw CheckError.failed("darvis-trace not built next to darvis-selftest (\(tool.path))") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-trace-cli-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = root.appendingPathComponent("codex-command.jsonl")
        try FileManager.default.copyItem(at: replayFixture, to: fixture)

        func run(_ arguments: String...) throws -> (code: Int32, output: String) {
            let process = Process()
            process.executableURL = tool
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe; process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }

        var result = try run("list", "--dir", root.path)
        try require(result.code == 0 && result.output.contains("codex-command.jsonl  codex  completed"), "list shows the trace with its kind and final status")
        result = try run("list", "--dir", root.path, "--status", "cancelled")
        try require(result.code == 0 && result.output.contains("no matching traces"), "list filters by final status")
        result = try run("check", fixture.path)
        try require(result.code == 0 && result.output.hasPrefix("OK "), "check passes the fixture")
        result = try run("show", fixture.path, "--from", "1", "--to", "3")
        try require(result.code == 0 && result.output.split(separator: "\n").count == 3 && result.output.hasPrefix("1  accept.persisted"), "show prints the asked lines")
        result = try run("wire", fixture.path)
        try require(result.code == 0 && result.output.contains("requestApproval") && result.output.hasPrefix("1  →  initialize"), "wire numbers the branch points")
        result = try run("replay", fixture.path)
        try require(result.code == 0 && result.output.contains("replay: OK"), "replay matches the recording")
        let request = try TraceRecorder.read(fixture).events.filter(\.isReplayStep).firstIndex { ($0.text ?? "").contains("requestApproval") }! + 1
        result = try run("branch", fixture.path, "\(request)", "decline")
        try require(result.code == 0 && result.output.contains("DIFF approval") && result.output.contains("branch: OK")
                    && FileManager.default.fileExists(atPath: root.appendingPathComponent("codex-command.branch-\(request).jsonl").path),
                    "branch declines, prints the differences and writes the branch")
        result = try run("fuzz", fixture.path, "3")
        try require(result.code == 0 && result.output.contains("fuzz: 3/3"), "fuzz replays under seeded faults")

        let broken = root.appendingPathComponent("broken.jsonl")
        let lines = try String(contentsOf: fixture, encoding: .utf8).split(separator: "\n").filter { !$0.contains("\"accept.persisted\"") }
        try (["{\"v\":1,\"seq\":0,\"time\":\"2026-10-18T00:00:00Z\",\"trace\":\"11111111-1111-1111-1111-111111111111\",\"kind\":\"accept.ack\",\"source\":\"host\",\"request\":\"22222222-2222-2222-2222-222222222222\"}",
              "{\"v\":1,\"seq\":1,\"time\":\"2026-10-18T00:00:00Z\",\"trace\":\"11111111-1111-1111-1111-111111111111\",\"kind\":\"accept.persisted\",\"source\":\"store\",\"request\":\"22222222-2222-2222-2222-222222222222\"}"]
             + lines.map(String.init)).joined(separator: "\n").write(to: broken, atomically: true, encoding: .utf8)
        result = try run("check", broken.path)
        try require(result.code == 1 && result.output.contains("BROKEN") && result.output.contains("ack-before-persist"), "check exits 1 on a broken rule")
        let cut = root.appendingPathComponent("cut.jsonl")
        try Data("{\"v\":1,\"kind\":\"accept.pe".utf8).write(to: cut)
        result = try run("replay", cut.path)
        try require(result.code == 2, "an unreadable trace exits 2")
        let changed = root.appendingPathComponent("changed.jsonl")
        try String(contentsOf: fixture, encoding: .utf8).replacingOccurrences(of: #"\"swift test\""#, with: #"\"swift build\""#)
            .write(to: changed, atomically: true, encoding: .utf8)
        result = try run("replay", changed.path)
        try require(result.code == 1 && result.output.contains("approval differs"), "a changed approval exits 1 (\(result.code))")
        let claude = root.appendingPathComponent("claude.jsonl")
        try ["{\"v\":1,\"seq\":1,\"time\":\"2026-10-18T00:00:00Z\",\"trace\":\"33333333-3333-3333-3333-333333333333\",\"kind\":\"accept.persisted\",\"source\":\"store\",\"name\":\"claude\",\"status\":\"queued\",\"request\":\"44444444-4444-4444-4444-444444444444\",\"text\":\"hi\",\"project\":\"/tmp/p\"}",
             #"{"v":1,"seq":2,"time":"2026-10-18T00:00:01Z","trace":"33333333-3333-3333-3333-333333333333","kind":"wire.in","source":"claude","text":"{\"type\":\"result\",\"subtype\":\"success\",\"result\":\"done\"}"}"#,
             #"{"v":1,"seq":3,"time":"2026-10-18T00:00:02Z","trace":"33333333-3333-3333-3333-333333333333","kind":"wire.in","source":"codex","text":"{\"id\":1,\"result\":\"plain\"}"}"#]
            .joined(separator: "\n").write(to: claude, atomically: true, encoding: .utf8)
        result = try run("show", claude.path)
        try require(result.code == 0 && result.output.contains("result (success)") && result.output.contains("reply #1 \"plain\""),
                    "show reads Claude lines and bare string results")
        result = try run("fuzz", claude.path, "2")
        try require(result.code == 2 && result.output.contains("only codex tasks replay"), "fuzz on a trace that cannot replay exits 2")
        result = try run("nonsense")
        try require(result.code == 2 && result.output.contains("usage"), "an unknown command prints usage and exits 2")
        print("DARVIS_TRACE_CLI_OK")
    }
}
