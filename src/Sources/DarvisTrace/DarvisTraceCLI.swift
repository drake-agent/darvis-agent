import Foundation
import DarvisCore
import DarvisTraceKit

@main struct DarvisTraceCLI {
    static let usage = """
    usage: darvis-trace <command> …
      list   [--dir D] [--since 2h|1d|<ISO time>] [--status S]   recent traces, newest first
      check  <trace|dir>                                       rules (TraceCheck); first broken line per file
      show   <trace> [--from N] [--to M]                       the lines, readable
      wire   <trace>                                           numbered wire lines (branch points)
      replay <trace>                                           run again against a fake app-server, compare
      branch <trace> <N> decline|<lines.jsonl>                 replay lines 1…N, then go another way
      fuzz   <trace> [seeds]                                   replay under seeded timing faults (default 20)
    traces: \(TraceRecorder.shared.directory.path) (record with DARVIS_TRACE=1 or defaults darvis.trace.enabled)
    exit: 0 fine, 1 rule broken or replay differs, 2 cannot read or replay
    """

    enum Exit: Error { case code(Int32, String) }

    static func main() async {
        setbuf(stdout, nil)
        var arguments = Array(CommandLine.arguments.dropFirst())
        guard !arguments.isEmpty, arguments[0] != "-h", arguments[0] != "--help" else { print(usage); exit(arguments.isEmpty ? 2 : 0) }
        let command = arguments.removeFirst()
        do {
            switch command {
            case "list": try list(arguments)
            case "check": try check(arguments)
            case "show": try show(arguments)
            case "wire": try wire(arguments)
            case "replay": try await replay(arguments)
            case "branch": try await branch(arguments)
            case "fuzz": try await fuzz(arguments)
            default: throw Exit.code(2, "unknown command \(command)\n\(usage)")
            }
        } catch Exit.code(let code, let message) {
            if !message.isEmpty { print(message) }
            exit(code)
        } catch let error as TraceTools.ReplayError {
            print("\(error)")
            if case .approvalDiffers = error { exit(1) }
            exit(2)
        } catch {
            print("error: \(error.localizedDescription)"); exit(2)
        }
    }

    static func list(_ arguments: [String]) throws {
        let directory = option("--dir", in: arguments).map { URL(fileURLWithPath: $0) } ?? TraceRecorder.shared.directory
        let since = try option("--since", in: arguments).map(parseSince)
        let status = option("--status", in: arguments)
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else {
            throw Exit.code(2, "no traces in \(directory.path)")
        }
        let dated = files.filter { $0.pathExtension == "jsonl" }
            .map { ($0, (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast) }
            .filter { since == nil || $0.1 >= since! }
            .sorted { $0.1 > $1.1 }
        var shown = 0
        for (file, modified) in dated {
            guard let read = try? TraceRecorder.read(file) else { continue }
            let kind = read.events.first { $0.kind == .acceptPersisted }?.name ?? "?"
            let final = read.events.last { $0.kind == .status || $0.kind == .acceptPersisted }?.status ?? "?"
            if let status, final != status { continue }
            let broken = TraceCheck.check(read.events).isEmpty ? "" : "  RULE BROKEN"
            let unreadable = read.skipped > 0 ? "  \(read.skipped) unreadable" : ""
            print("\(file.path)  \(kind)  \(final)  \(read.events.count) lines  \(iso(modified))\(broken)\(unreadable)")
            shown += 1
        }
        if shown == 0 { print("no matching traces in \(directory.path)") }
    }

    static func check(_ arguments: [String]) throws {
        guard let path = arguments.first else { throw Exit.code(2, usage) }
        var broken = 0, unreadable = 0
        for result in try TraceCheck.check(path: URL(fileURLWithPath: path)) {
            if let first = result.violations.first {
                broken += 1
                print("BROKEN \(result.file.path): \(first)" + (result.violations.count > 1 ? " (+\(result.violations.count - 1) more)" : ""))
            } else if result.skipped > 0 {
                unreadable += 1
                print("UNREADABLE \(result.file.path): \(result.skipped) lines could not be read")
            } else {
                print("OK \(result.file.path): \(result.events) lines")
            }
        }
        if broken > 0 { throw Exit.code(1, "") }
        if unreadable > 0 { throw Exit.code(2, "") }
    }

    static func show(_ arguments: [String]) throws {
        guard let path = arguments.first else { throw Exit.code(2, usage) }
        let read = try readable(path)
        let from = max(1, option("--from", in: arguments).flatMap(Int.init) ?? 1)
        let to = min(read.count, option("--to", in: arguments).flatMap(Int.init) ?? read.count)
        guard from <= to else { return }
        for number in from...to {
            let event = read[number - 1]
            var parts = ["\(number)", event.kind.rawValue, event.source]
            if let status = event.status { parts.append("status=\(status)") }
            if let generation = event.generation { parts.append("gen=\(generation)") }
            if let approval = event.approval { parts.append("approval=\(approval.uuidString.prefix(8))") }
            if let digest = event.digest { parts.append("digest=\(digest)") }
            if let name = event.name { parts.append("name=\(name)") }
            if let ok = event.ok { parts.append("ok=\(ok)") }
            if let text = event.text { parts.append(event.isWireLine ? TraceTools.wireSummary(event) : String(text.prefix(160)).replacingOccurrences(of: "\n", with: " ")) }
            print(parts.joined(separator: "  "))
        }
    }

    static func wire(_ arguments: [String]) throws {
        guard let path = arguments.first else { throw Exit.code(2, usage) }
        for (number, event) in try readable(path).filter(\.isReplayStep).enumerated() {
            print("\(number + 1)  \(event.kind == .wireOut ? "→" : "←")  \(TraceTools.wireSummary(event))")
        }
    }

    static func replay(_ arguments: [String]) async throws {
        guard let path = arguments.first else { throw Exit.code(2, usage) }
        let events = try readable(path)
        let root = scratch("replay")
        defer { try? FileManager.default.removeItem(at: root) }
        let run = try await TraceTools.replayTrace(events, in: root)
        try report(run, label: "replay")
    }

    static func branch(_ arguments: [String]) async throws {
        guard arguments.count >= 3, let at = Int(arguments[1]) else { throw Exit.code(2, usage) }
        let source = URL(fileURLWithPath: arguments[0])
        let events = try readable(arguments[0])
        let change: TraceTools.ReplayBranch.Change = arguments[2] == "decline"
            ? .decline : .lines(try TraceTools.stepLines(URL(fileURLWithPath: arguments[2])))
        let target = source.deletingPathExtension().appendingPathExtension("branch-\(at).jsonl")
        let run = try await TraceTools.branchTrace(events, at: at, change: change, writingTo: target)
        print("branch written: \(target.path)")
        for difference in run.differences { print("DIFF \(difference)") }
        if run.differences.isEmpty { print("SAME steps as the recording") }
        try report(run, label: "branch", differencesFail: false)
    }

    static func fuzz(_ arguments: [String]) async throws {
        guard let path = arguments.first else { throw Exit.code(2, usage) }
        let count = arguments.count > 1 ? Int(arguments[1]) : nil
        guard count.map({ $0 > 0 }) ?? true else { throw Exit.code(2, usage) }
        let events = try readable(path)
        let seeds = Array(1...UInt64(count ?? 20))
        let failures = try await TraceTools.fuzz(events, seeds: seeds)
        for failure in failures {
            print("FAIL seed \(failure.seed): \(failure.problems.joined(separator: "; "))")
        }
        print("fuzz: \(seeds.count - failures.count)/\(seeds.count) seeds kept the recorded steps and every rule")
        if !failures.isEmpty { throw Exit.code(1, "") }
    }

    static func report(_ run: TraceTools.TraceReplay, label: String, differencesFail: Bool = true) throws {
        if differencesFail { for difference in run.differences { print("DIFF \(difference)") } }
        for violation in run.violations { print("BROKEN \(violation)") }
        let fakeEnd = run.fake.split(separator: "\n").last.map(String.init) ?? ""
        if run.fake.contains("FAIL") { print("FAKE \(fakeEnd)") }
        if run.skippedPartials > 0 { print("NOTE \(run.skippedPartials) partial lines were recorded as sizes only and skipped") }
        let failed = (differencesFail && !run.differences.isEmpty) || !run.violations.isEmpty
            || run.fake.contains("FAIL") || !run.fake.contains("DONE")
        print(failed ? "\(label): DIFFERENT" : "\(label): OK (\(fakeEnd))")
        if failed { throw Exit.code(1, "") }
    }

    static func readable(_ path: String) throws -> [TraceEvent] {
        let read = try TraceRecorder.read(URL(fileURLWithPath: path))
        guard read.skipped == 0 else { throw Exit.code(2, "\(path): \(read.skipped) lines could not be read") }
        return read.events
    }

    static func option(_ name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), arguments.count > index + 1 else { return nil }
        return arguments[index + 1]
    }

    static func parseSince(_ text: String) throws -> Date {
        if let unit = text.last, let amount = Double(text.dropLast()), let seconds = ["m": 60.0, "h": 3600.0, "d": 86_400.0][String(unit)] {
            return Date().addingTimeInterval(-amount * seconds) // pattern-ok:
        }
        if let date = ISO8601DateFormatter().date(from: text) { return date }
        throw Exit.code(2, "--since takes 30m, 2h, 1d or an ISO time")
    }

    static func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    static func scratch(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("darvis-trace-\(name)-\(UUID())", isDirectory: true)
    }
}
