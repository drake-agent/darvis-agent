import Foundation
import DarvisCore
import DarvisHost
import DarvisTraceKit

extension SelfTest {
    static func traceBranchCheck(_ arguments: [String]) async throws {
        setbuf(stdout, nil)
        guard let path = arguments.first else { try await traceBranchSelfTest(); return }
        let source = URL(fileURLWithPath: path)
        let read = try TraceRecorder.read(source)
        guard read.skipped == 0 else { throw ReplayError.unsupported("\(read.skipped) unreadable lines in \(source.lastPathComponent)") }
        guard arguments.count >= 2 else { throw CheckError.failed("usage: --trace-branch <trace.jsonl> list | <N> decline|<lines.jsonl>") }
        if arguments[1] == "list" {
            for (number, event) in read.events.filter(\.isReplayStep).enumerated() {
                print(String(format: "%3d %@ %@", number + 1, event.kind == .wireOut ? "→" : "←", TraceTools.wireSummary(event)))
            }
            return
        }
        guard let at = Int(arguments[1]), arguments.count >= 3 else { throw CheckError.failed("usage: --trace-branch <trace.jsonl> <N> decline|<lines.jsonl>") }
        let change: ReplayBranch.Change = arguments[2] == "decline" ? .decline : .lines(try TraceTools.stepLines(URL(fileURLWithPath: arguments[2])))
        let target = source.deletingPathExtension().appendingPathExtension("branch-\(at).jsonl")
        let run = try await branchTrace(read.events, at: at, change: change, writingTo: target)
        print("branch after line \(at) → \(target.path)")
        run.differences.forEach { print("  \($0)") }
        if run.differences.isEmpty { print("  (same steps as the recording)") }
        run.violations.forEach { print("  \($0)") }
        guard run.fake.contains("DONE"), !run.fake.contains("FAIL"), run.violations.isEmpty else {
            throw CheckError.failed("branch broke a rule or left the script: \(run.fake.split(separator: "\n").last ?? "")")
        }
        print("DARVIS_TRACE_BRANCH_WRITTEN")
    }

    static func traceBranchSelfTest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-branch-test-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let copy = root.appendingPathComponent("codex-command.jsonl")
        try FileManager.default.copyItem(at: replayFixture, to: copy)
        let before = try Data(contentsOf: copy)
        let recorded = try TraceRecorder.read(copy).events
        let steps = recorded.filter(\.isReplayStep)
        guard let request = steps.firstIndex(where: { ($0.text ?? "").contains("requestApproval") }) else {
            throw CheckError.failed("fixture has no approval request")
        }
        let at = request + 1

        let declined = try await branchTrace(recorded, at: at, change: .decline, writingTo: root.appendingPathComponent("decline.jsonl"))
        declined.differences.forEach { print("     (expected) \($0)") }
        let approvals = declined.replayed["approval"] ?? []
        try require(!declined.fake.contains("FAIL") && declined.fake.contains("reply"), "decline branch follows its script (\(declined.fake.split(separator: "\n").last ?? ""))")
        try require(approvals.contains { $0.hasPrefix("approval.claim") && $0.hasSuffix("decline") }
                    && approvals.contains("approval.dispatch decline") && !approvals.contains { $0.hasSuffix("accept") },
                    "decline branch decides the same approval the other way")
        try require(declined.replayed["approval"]?.first == declined.recorded["approval"]?.first,
                    "up to the branch the history is the recorded one (same approval shown)")
        try require(declined.violations.isEmpty && declined.replayed["status"]?.last?.hasPrefix("completed") == true,
                    "decline branch keeps every rule and ends completed")
        try require(!declined.differences.isEmpty, "the branch shows how it differs from the recording")

        let failing: [[String: Any]] = [["reply": true],
                                        ["in": ["method": "turn/completed", "params": ["threadId": "thread", "turn": ["id": "turn", "status": "failed"]]]]]
        let scripted = try await branchTrace(recorded, at: at, change: .lines(failing), writingTo: root.appendingPathComponent("lines.jsonl"))
        let end = scripted.replayed["status"]?.last ?? "-"
        try require(scripted.fake.contains("DONE") && !scripted.fake.contains("FAIL") && scripted.violations.isEmpty
                    && (end.hasPrefix("unknown") || end.hasPrefix("failed")),
                    "scripted lines take the run to the scripted failed turn (ended \(end))")

        do {
            _ = try await branchTrace(recorded, at: at + 1, change: .decline, writingTo: root.appendingPathComponent("late.jsonl"))
            throw CheckError.failed("decline branch after the decision was sent accepted")
        } catch let error as ReplayError { _ = error }
        print("PASS: a decline branch after the decision was already sent is refused")

        let cancelled = root.appendingPathComponent("cancel.jsonl")
        try await recordCodexRun(mode: "cancel", to: cancelled)
        let cancelEvents = try TraceRecorder.read(cancelled).events
        let cancelAt = (cancelEvents.filter(\.isReplayStep).firstIndex { ($0.text ?? "").contains("requestApproval") } ?? -1) + 1
        let insteadOfCancel = try await branchTrace(cancelEvents, at: cancelAt, change: .decline, writingTo: root.appendingPathComponent("cancel-decline.jsonl"))
        try require(insteadOfCancel.fake.contains("DONE") && !insteadOfCancel.fake.contains("FAIL") && insteadOfCancel.violations.isEmpty
                    && (insteadOfCancel.replayed["approval"] ?? []).contains("approval.dispatch decline")
                    && !(insteadOfCancel.replayed["approval"] ?? []).contains("cancel"),
                    "a run that was cancelled can be branched into a decline instead")

        for wrong in [0, steps.count + 1] {
            do {
                _ = try await branchTrace(recorded, at: wrong, change: .decline, writingTo: root.appendingPathComponent("wrong.jsonl"))
                throw CheckError.failed("branch at \(wrong) accepted")
            } catch let error as ReplayError { _ = error }
        }
        print("PASS: a branch point outside the recorded lines is refused")
        let written = try TraceRecorder.read(root.appendingPathComponent("decline.jsonl"))
        try require(written.skipped == 0 && TraceCheck.check(written.events).isEmpty && !written.events.isEmpty, "the branch trace is written and readable")
        try require(try Data(contentsOf: copy) == before, "the recording is left byte for byte as it was")
        print("DARVIS_TRACE_BRANCH_OK")
    }
}
