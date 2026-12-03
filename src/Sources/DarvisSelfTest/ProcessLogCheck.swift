import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func processLogCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-process-log-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let log = ProcessLog(directory: root, name: "stderr")
        let pipe = Pipe()
        let reader = Task.detached { log.capture(from: pipe.fileHandleForReading) }
        for byte in "첫 줄\n\nlast line without newline".utf8 {
            try pipe.fileHandleForWriting.write(contentsOf: Data([byte]))
            try await Task.sleep(for: .milliseconds(1))
        }
        try pipe.fileHandleForWriting.close()
        await reader.value
        try pipe.fileHandleForReading.close()
        let file = root.appendingPathComponent("logs/stderr.log")
        let text = try String(contentsOf: file, encoding: .utf8)
        let lines = text.split(separator: "\n").map { line in
            line.range(of: "] ").map { String(line[$0.upperBound...]) } ?? ""
        }
        try require(lines == ["첫 줄", "", "last line without newline"], "stderr preserves UTF-8, empty lines and final unterminated line")
        try require(log.lastLine()?.hasSuffix("last line without newline") == true, "last stderr message stays available for failure reporting")

        let empty = Pipe()
        try empty.fileHandleForWriting.close()
        log.capture(from: empty.fileHandleForReading)
        try empty.fileHandleForReading.close()
        try require(try String(contentsOf: file, encoding: .utf8) == text, "empty EOF creates no phantom log entry")
        try await boundedOutputCheck(root: root)
        try rotationRaceCheck(root: root)
        print("PROCESS_LOG_OK")
    }

    private static func rotationRaceCheck(root: URL) throws {
        let logs = (0..<8).map { _ in ProcessLog(directory: root, name: "shared") }
        let file = root.appendingPathComponent("logs/shared.log"), old = root.appendingPathComponent("logs/shared.1.log")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let seed = Data(repeating: UInt8(ascii: "s"), count: 1_999_990)
        var failures: [String] = []
        for round in 0..<40 {
            try seed.write(to: file)
            DispatchQueue.concurrentPerform(iterations: logs.count) { logs[$0].append("round \(round) writer \($0)") }
            let kept = (try? Data(contentsOf: old)) ?? Data()
            let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n")
            if kept != seed || lines.count != logs.count {
                failures.append("round \(round): .1.log \(kept.count) bytes, \(lines.count) of \(logs.count) new lines")
            }
        }
        try require(failures.isEmpty, "concurrent rotation keeps the old log and every line: " + failures.prefix(3).joined(separator: "; "))
        print("PASS: concurrent writers rotate one shared log once")
    }

    private static func boundedOutputCheck(root: URL) async throws {
        var failures: [String] = []
        let log = ProcessLog(directory: root, name: "long")
        let pipe = Pipe()
        let reader = Task.detached { log.capture(from: pipe.fileHandleForReading) }
        let writer = pipe.fileHandleForWriting
        let writing = Task.detached {
            let block = Data(repeating: UInt8(ascii: "a"), count: 16 * 1024)
            for _ in 0..<64 { try writer.write(contentsOf: block) }
            try writer.write(contentsOf: Data("\nafter\n".utf8))
            try writer.close()
        }
        try await writing.value
        let peak = await reader.value
        try pipe.fileHandleForReading.close()
        let text = (try? String(contentsOf: root.appendingPathComponent("logs/long.log"), encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map { line in
            line.range(of: "] ").map { String(line[$0.upperBound...]) } ?? String(line)
        }
        let first = lines.first ?? ""
        let input = first.replacingOccurrences(of: " [truncated]", with: "")
        if !(peak <= 200_000 && lines.count == 2 && first.contains("[truncated]") && input.utf8.count <= ProcessLog.lineLimit
             && lines.last == "after") {
            failures.append("12a: peak \(peak), \(lines.count) lines, first \(first.utf8.count) bytes, truncated \(first.contains("[truncated]"))")
        }

        let flood = ChildProcess.Command(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "head -c 20000000 /dev/zero"],
                                                 environment: [:], input: Data())
        let flooded = await ChildProcess.spawn(flood, timeout: 30)
        if !(flooded.status == -1 && flooded.output == "output too large") {
            failures.append("12b: 20 MB child -> status \(flooded.status), \(flooded.output.utf8.count) bytes")
        }

        let million = ChildProcess.Command(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "head -c 1000000 /dev/zero"],
                                                   environment: [:], input: Data())
        let whole = await ChildProcess.spawn(million, timeout: 30)
        if !(whole.status == 0 && whole.output.utf8.count == 1_000_000) {
            failures.append("12c: 1,000,000-byte child -> status \(whole.status), \(whole.output.utf8.count) bytes")
        }
        try require(failures.isEmpty, "process output is bounded: " + failures.joined(separator: "; "))
        print("PASS: long stderr lines and floods of child output are bounded (12a-c)")
    }
}
