import Foundation
import DarvisCore
import DarvisHost
import DarvisTraceKit

extension SelfTest {
    typealias TraceReplay = TraceTools.TraceReplay
    typealias ReplayError = TraceTools.ReplayError
    typealias ReplayBranch = TraceTools.ReplayBranch
    static func replayTrace(_ recorded: [TraceEvent], in root: URL, faultSeed: UInt64? = nil,
                            branch: ReplayBranch? = nil) async throws -> TraceReplay {
        try await TraceTools.replayTrace(recorded, in: root, faultSeed: faultSeed, branch: branch)
    }
    static func branchTrace(_ recorded: [TraceEvent], at: Int, change: ReplayBranch.Change, writingTo target: URL) async throws -> TraceReplay {
        try await TraceTools.branchTrace(recorded, at: at, change: change, writingTo: target)
    }

    static func traceReplayCheck(_ path: String?) async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-replay-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root); TraceRecorder.shared.configure(directory: nil, enabled: nil) }
        let source = path.map { URL(fileURLWithPath: $0) } ?? replayFixture
        let read = try TraceRecorder.read(source)
        guard read.skipped == 0 else { throw ReplayError.unsupported("\(read.skipped) unreadable lines in \(source.lastPathComponent)") }
        let recorded = read.events

        let run = try await replayTrace(recorded, in: root.appendingPathComponent("same"))
        run.differences.forEach { print("     \($0)") }
        run.violations.forEach { print("     \($0)") }
        try require(run.fake.contains("DONE") && !run.fake.contains("FAIL"), "fake app-server used every recorded line (\(run.fake.split(separator: "\n").last ?? ""))")
        try require(run.differences.isEmpty, "replay takes the recorded status, result, approval and step lanes")
        try require(run.violations.isEmpty, "replay trace keeps every rule")
        guard path == nil else { print("DARVIS_TRACE_REPLAY_OK"); return }

        let changedApproval = try rewrite(recorded, kind: .wireIn) { $0.replacingOccurrences(of: #""swift test""#, with: #""swift build""#) }
        do {
            _ = try await replayTrace(changedApproval, in: root.appendingPathComponent("approval"))
            throw CheckError.failed("changed approval request replayed without notice")
        } catch let error as ReplayError {
            guard case .approvalDiffers = error else { throw error }
            print("PASS: a changed approval request is caught before the recorded decision is replayed")
        }

        let changedRequest = try rewrite(recorded, kind: .wireOut) { $0.replacingOccurrences(of: #""method":"turn\/start""#, with: #""method":"turn\/begin""#)
            .replacingOccurrences(of: #""method":"turn/start""#, with: #""method":"turn/begin""#) }
        let diverged = try await replayTrace(changedRequest, in: root.appendingPathComponent("request"))
        diverged.differences.forEach { print("     (expected) \($0)") }
        try require(diverged.fake.contains("FAIL") && diverged.fake.contains("expected turn/begin") && !diverged.differences.isEmpty,
                    "a request the recording did not have stops the fake and shows up as a difference")

        let changedParams = try rewrite(recorded, kind: .wireOut) { $0.replacingOccurrences(of: #""text":"command""#, with: #""text":"other""#) }
        let otherParams = try await replayTrace(changedParams, in: root.appendingPathComponent("params"))
        try require(otherParams.fake.contains("FAIL") && otherParams.fake.contains("params differ"), "changed request params stop the fake")

        let cancelled = root.appendingPathComponent("cancel.jsonl")
        try await recordCodexRun(mode: "cancel", to: cancelled)
        let cancelRun = try await replayTrace(try TraceRecorder.read(cancelled).events, in: root.appendingPathComponent("cancel"))
        cancelRun.differences.forEach { print("     \($0)") }
        try require(cancelRun.fake.contains("PAUSE 0") && !cancelRun.fake.contains("FAIL") && cancelRun.differences.isEmpty
                    && cancelRun.violations.isEmpty && cancelRun.recorded["approval"]?.contains("cancel") == true,
                    "a cancelled run replays its cancel at the recorded point (\(cancelRun.fake.split(separator: "\n").last ?? ""))")
        print("DARVIS_TRACE_REPLAY_OK")
    }

    static func traceRecordFixture(_ out: String?) async throws {
        guard let out else { throw CheckError.failed("usage: darvis-selftest --trace-record <out.jsonl>") }
        try await recordCodexRun(mode: "command", to: URL(fileURLWithPath: out))
        print("DARVIS_TRACE_RECORDED \(out)")
    }

    static func recordCodexRun(mode: String, to target: URL) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-record-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root); TraceRecorder.shared.configure(directory: nil, enabled: nil) }
        let script = root.appendingPathComponent("codex-fixture")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let emit = "def emit(v): print(json.dumps(v),flush=True)\n"
        guard approvalFixture.contains(emit) else { throw CheckError.failed("approval fixture changed: no emit helper") }
        let completing = approvalFixture.replacingOccurrences(of: emit, with: emit + """
        _emit=emit
        def emit(v):
            _emit(v)
            if v.get('method')=='item/agentMessage/delta':
                p=v['params']; _emit({'method':'item/completed','params':{'threadId':p['threadId'],'turnId':p['turnId'],'item':{'id':'message','type':'agentMessage','text':p['delta']}}})

        """)
        try Data(completing.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        TraceRecorder.shared.configure(directory: root.appendingPathComponent("traces"), enabled: true)
        let directory = root.appendingPathComponent("project")
        let store = try TaskStore(directory: directory)
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [directory], approvalDirectory: directory)
        let task = try await host.submit(.init(kind: .codex, prompt: mode, target: "Codex", projectPath: directory.path))
        let waiting = try await inputRecord(store, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
        guard let approval = waiting.pendingApproval else { throw CheckError.failed("no approval: \(waiting.error ?? "")") }
        if mode == "cancel" { _ = try await host.cancel(task.id) }
        else { _ = try await host.decideApproval(task.id, submission: .init(approval: approval, decision: .accept)) }
        let done = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        try require(done.status == (mode == "cancel" ? .cancelled : .completed), "recorded \(mode) run ended \(done.status.rawValue)")
        TraceRecorder.shared.flush()
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: TraceRecorder.shared.file(for: task.id), to: target)
        TraceRecorder.shared.configure(directory: nil, enabled: nil)
    }

    static var replayFixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Tests/TraceFixtures/codex-command.jsonl")
    }

    private static func rewrite(_ events: [TraceEvent], kind: TraceEvent.Kind, _ change: (String) -> String) throws -> [TraceEvent] {
        let changed = events.map { event -> TraceEvent in
            guard event.kind == kind, let text = event.text else { return event }
            var copy = event; copy.text = change(text); return copy
        }
        guard changed != events else { throw CheckError.failed("fixture has nothing to change for \(kind.rawValue)") }
        return changed
    }
}
