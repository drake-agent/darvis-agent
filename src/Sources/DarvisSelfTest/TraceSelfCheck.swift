import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func traceFilesCheck(_ path: String?) throws {
        setbuf(stdout, nil)
        let url = path.map { URL(fileURLWithPath: $0) } ?? TraceRecorder.defaultDirectory
        var bad = 0
        if path == nil { TraceRecorder.shared.flush() }
        for result in try TraceCheck.check(path: url) {
            let verdict = !result.violations.isEmpty ? "FAIL" : result.skipped > 0 ? "INCONCLUSIVE" : "OK"
            let skipped = result.skipped > 0 ? ", \(result.skipped) unreadable lines" : ""
            print("\(verdict) \(result.file.lastPathComponent): \(result.events) events\(skipped)")
            for violation in result.violations { print("     \(violation)") }
            if verdict != "OK" { bad += 1 }
        }
        guard bad == 0 else { throw CheckError.failed("\(bad) trace file(s) broke a rule or could not be read") }
        print("DARVIS_TRACE_FILES_OK")
    }

    static func traceCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-trace-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root); TraceRecorder.shared.configure(directory: nil, enabled: nil) }
        let traces = root.appendingPathComponent("traces", isDirectory: true)

        TraceRecorder.shared.configure(directory: traces, enabled: false)
        let quiet = try TaskStore(directory: root.appendingPathComponent("off"))
        _ = try await quiet.submit(.init(kind: .codex, prompt: "nothing recorded"))
        try require(!FileManager.default.fileExists(atPath: traces.path), "tracing off writes no trace folder")

        TraceRecorder.shared.configure(directory: traces, enabled: true)
        let ids = try await recordedRuns(root)
        TraceRecorder.shared.flush()
        let results = try TraceCheck.check(path: traces)
        for result in results where !result.violations.isEmpty { result.violations.forEach { print("     \($0)") } }
        try require(!results.isEmpty && results.allSatisfy { $0.violations.isEmpty && $0.skipped == 0 },
                    "recorded store and host runs keep every rule (\(results.count) traces)")

        let approvalRun = try TraceRecorder.read(TraceRecorder.shared.file(for: ids.approval)).events
        let kinds = approvalRun.map(\.kind)
        try require([.acceptPersisted, .status, .approvalAwait, .approvalClaim, .approvalSent, .generation].allSatisfy(kinds.contains),
                    "approval run records accept, status, await, claim, sent and the restart generation")
        try require(kinds.firstIndex(of: .approvalClaim)! < kinds.firstIndex(of: .approvalSent)!, "claim line comes before sent line")
        let await_ = approvalRun.first { $0.kind == .approvalAwait }!, claim = approvalRun.first { $0.kind == .approvalClaim }!
        try require(await_.digest != nil && await_.digest == claim.digest && await_.approval == claim.approval,
                    "claim carries the digest of exactly what was shown")
        try require(approvalRun.contains { $0.kind == .status && $0.source == "store.restart" && $0.status == "unknown" },
                    "restart recovery is recorded as unknown with its own source")

        for id in ids.codex {
            let lines = try TraceRecorder.read(TraceRecorder.shared.file(for: id)).events
            try require(lines.contains { $0.kind == .wireOut && $0.source == "codex" && $0.name == "thread/start" }
                        && lines.contains { $0.kind == .wireIn && $0.source == "codex" } && lines.contains { $0.kind == .approvalAwait },
                        "codex run records its app-server lines and the approval in the task's trace")
        }

        let hosted = try TraceRecorder.read(TraceRecorder.shared.file(for: ids.conversation)).events.map(\.kind)
        try require(hosted.firstIndex(of: .acceptPersisted).map { p in hosted.firstIndex(of: .acceptAck).map { p < $0 } ?? false } == true,
                    "host acknowledges a conversation only after the store line")
        let cancelled = try TraceRecorder.read(TraceRecorder.shared.file(for: ids.cancelled)).events
        try require(cancelled.contains { $0.kind == .cancel } && cancelled.last { $0.kind == .status }?.status == "cancelled",
                    "a cancelled turn records the request and ends cancelled")

        let secret = UUID()
        let picture = String(repeating: "iVBORw0KGgoAAAANSUhEUgAA", count: 40)
        TraceRecorder.shared.record(.init(trace: secret, kind: .wireOut, source: "check", name: "turn/start",
                                          text: #"{"input":"deploy with api_key=sk-tracetest1234567890abcd please"}"#))
        TraceRecorder.shared.record(.init(trace: secret, kind: .wireOut, source: "check",
                                          text: #"{"type":"user","content":[{"type":"image","source":{"data":"\#(picture)"}}]}"#))
        TraceRecorder.shared.record(.init(trace: secret, kind: .wireOut, source: "check",
                                          text: #"{"type":"image","source":{"type":"base64","data": "R0lGODlhAQABAIAAAP\/\/\/wAAACw="}}"#))
        TraceRecorder.shared.record(.init(trace: secret, kind: .wireIn, source: "check",
                                          text: #"{"method":"item/agentMessage/delta","params":{"delta":"sk-trace"}}"#))
        TraceRecorder.shared.record(.init(trace: secret, kind: .wireIn, source: "check",
                                          text: #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"text":"test1234567890abcd"}}}"#))
        TraceRecorder.shared.flush()
        let written = String(decoding: try Data(contentsOf: TraceRecorder.shared.file(for: secret)), as: UTF8.self)
        try require(!written.contains("sk-tracetest1234567890abcd") && written.contains(SecretText.mark), "secrets are cut before the file")
        try require(!written.contains("iVBORw0KGgo") && !written.contains("R0lGODlh") && written.contains("[encoded "),
                    "pictures (even tiny inline ones) and other encoded runs are cut")
        try require(!written.contains("sk-trace") && !written.contains("test1234567890abcd")
                    && written.components(separatedBy: "[partial ").count == 3, "partial deltas keep only their size")

        let long = UUID()
        TraceRecorder.shared.record(.init(trace: long, kind: .wireIn, source: "check", text: String(repeating: "가", count: 20_000)))
        TraceRecorder.shared.flush()
        let clipped = try TraceRecorder.read(TraceRecorder.shared.file(for: long)).events.first?.text ?? ""
        try require(clipped.utf8.count < TraceRecorder.textLimit + 40 && clipped.hasSuffix("bytes]"), "long lines are clipped with their size")

        try brokenTraceCheck()
        try fixtureVerdictCheck()
        let unreadable = root.appendingPathComponent("unreadable", isDirectory: true)
        try FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
        try Data("{\"v\":1,\"seq\":1,\"kind\":\"approval.cl".utf8).write(to: unreadable.appendingPathComponent("cut.jsonl"))
        do { try traceFilesCheck(unreadable.path); throw CheckError.failed("unreadable trace reported as passing") }
        catch CheckError.failed(let message) where message.contains("could not be read") { print("PASS: an unreadable trace fails --trace-check") }
        print("DARVIS_TRACE_OK")
    }

    private static func recordedRuns(_ root: URL) async throws -> (approval: UUID, conversation: UUID, cancelled: UUID, codex: [UUID]) {
        let directory = root.appendingPathComponent("store")
        let store = try TaskStore(directory: directory)
        let task = try await store.submit(.init(kind: .codex, prompt: "trace run"))
        _ = try await store.update(task.id, generation: 0, status: .running)
        let approval = CodexApprovalRequest(kind: .command, command: "swift test", cwd: root.path)
        try await store.awaitApproval(task.id, generation: 0, approval: approval)
        let submission = CodexApprovalSubmission(approval: await store.get(task.id)!.pendingApproval!, decision: .accept)
        _ = try await store.claimApproval(task.id, generation: 0, submission: submission)
        _ = try await store.claimApproval(task.id, generation: 0, submission: submission)
        AppLaunchGate(trace: task.id).recordDispatch(submission, source: "check")
        try await store.markApprovalSent(task.id, requestID: submission.requestID)
        try await store.awaitApproval(task.id, generation: 0, approval: .init(kind: .command, command: "swift build", cwd: root.path))
        _ = try TaskStore(directory: directory)

        let hostStore = try TaskStore(directory: root.appendingPathComponent("host"))
        let conversation = LocalConversation(responder: { prompt, _, _, _ in
            if prompt.contains("오래") { try await Task.sleep(for: .seconds(30)) }
            return "답했어요"
        }, weather: { _ in throw DarvisError.invalidRequest })
        let host = HostClient(store: hostStore, codexExecutable: nil, allowedProjects: [], conversation: conversation, approvalDirectory: root.appendingPathComponent("host"))
        let answered = try await host.submit(.init(kind: .conversation, prompt: "안녕이라고 답해 줘", target: "Darvis"))
        try await settle(hostStore, answered.id) { $0.status.isTerminal }
        let slow = try await host.submit(.init(kind: .conversation, prompt: "오래 생각해 줘", target: "Darvis"))
        try await settle(hostStore, slow.id) { $0.status == .running }
        _ = try await host.cancel(slow.id)
        try await settle(hostStore, slow.id) { $0.status.isTerminal }
        return (task.id, answered.id, slow.id, try await codexRuns(root))
    }

    private static func codexRuns(_ root: URL) async throws -> [UUID] {
        let script = root.appendingPathComponent("codex-fixture")
        try Data(approvalFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        var ids: [UUID] = []
        for mode in ["command", "cancel"] {
            let directory = root.appendingPathComponent("codex-\(mode)")
            let store = try TaskStore(directory: directory)
            let host = HostClient(store: store, codexExecutable: script, allowedProjects: [directory], approvalDirectory: directory)
            let task = try await host.submit(.init(kind: .codex, prompt: mode, target: "Codex", projectPath: directory.path))
            let waiting = try await inputRecord(store, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
            guard let approval = waiting.pendingApproval else { throw CheckError.failed("\(mode): no approval \(waiting.error ?? "")") }
            if mode == "cancel" { _ = try await host.cancel(task.id) }
            else { _ = try await host.decideApproval(task.id, submission: .init(approval: approval, decision: .accept)) }
            _ = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
            ids.append(task.id)
        }
        return ids
    }

    private static func settle(_ store: TaskStore, _ id: UUID, until done: (TaskRecord) -> Bool) async throws {
        for _ in 0..<400 {
            if let record = await store.get(id), done(record) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CheckError.failed("task \(id) did not settle")
    }

    private static func fixtureVerdictCheck() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Tests/TraceFixtures/check", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "jsonl" }
        try require(!files.isEmpty, "counterexample fixtures found in \(folder.path)")
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let parts = file.lastPathComponent.split(separator: ".", maxSplits: 2).map(String.init)
            guard parts.count == 3, let line = Int(parts[1]) else { throw CheckError.failed("fixture name \(file.lastPathComponent)") }
            let read = try TraceRecorder.read(file)
            try require(read.skipped == 0, "\(file.lastPathComponent): every line reads")
            let found = TraceCheck.check(read.events)
            let ok = parts[0] == "ok" ? found.isEmpty
                : found.count == 1 && found[0].rule.rawValue == parts[0] && found[0].index + 1 == line
            try require(ok, "fixture \(file.lastPathComponent)\(ok ? "" : " (got \(found))")")
        }
    }

    private static func brokenTraceCheck() throws {
        let trace = UUID(), shown = UUID(), request = UUID()
        func line(_ kind: TraceEvent.Kind, status: String? = nil, generation: Int? = 0, approval: UUID? = nil,
                  request: UUID? = nil, digest: String? = nil, name: String? = nil) -> TraceEvent {
            .init(trace: trace, kind: kind, source: "check", generation: generation, status: status, approval: approval,
                  request: request, digest: digest, name: name)
        }
        let start = [line(.acceptPersisted, status: "queued", request: request), line(.acceptAck, request: request),
                     line(.status, status: "running")]
        let waiting = start + [line(.approvalAwait, status: "awaitingApproval", approval: shown, digest: "aa")]
        let claim = line(.approvalClaim, status: "running", approval: shown, request: request, digest: "aa")
        typealias Rule = TraceCheck.Violation.Rule
        var cases: [(label: String, events: [TraceEvent], rule: Rule?, index: Int)] = []
        func expect(_ label: String, _ events: [TraceEvent], _ rule: Rule? = nil, at index: Int = 0) {
            cases.append((label, events, rule, index))
        }
        let sent = line(.approvalSent, approval: shown, request: request, digest: "aa")
        let dispatch = line(.approvalDispatch, generation: nil, approval: shown, request: request)
        expect("clean run", waiting + [claim, dispatch, sent, line(.status, status: "completed")])
        expect("ack before the store line", [line(.acceptAck, request: request), line(.acceptPersisted, status: "queued", request: request)],
               .ackBeforePersist, at: 0)
        expect("tool after cancel", start + [line(.cancel, generation: nil), line(.toolCall, generation: nil, name: "type_text")],
               .toolAfterStop, at: 4)
        expect("tool after completed", start + [line(.status, status: "completed"), line(.toolCall, generation: nil, name: "open_app")],
               .toolAfterStop, at: 4)
        let otherContent = line(.approvalClaim, status: "running", approval: shown, request: request, digest: "bb")
        expect("decision for other content", waiting + [otherContent], .approvalMismatch, at: 4)
        expect("decision never shown", start + [claim], .approvalMismatch, at: 3)
        expect("decision after cancel", waiting + [line(.status, status: "cancelling", generation: 1), claim], .approvalAfterStop, at: 5)
        let second = line(.approvalClaim, status: "running", approval: shown, request: UUID(), digest: "aa")
        expect("decision decided twice", waiting + [claim, second], .approvalReused, at: 5)
        expect("decision sent twice", waiting + [claim, dispatch, sent, sent], .approvalReused, at: 7)
        expect("sent with no dispatch", waiting + [claim, sent], .sentWithoutDispatch, at: 5)
        var oldFormat = sent
        oldFormat.v = 1
        expect("format 1: sent with no dispatch proves nothing", waiting + [claim, oldFormat])
        expect("sent before claim", waiting + [sent, claim], .sentBeforeClaim, at: 4)
        expect("running again after completed", start + [line(.status, status: "completed"), line(.status, status: "running")],
               .afterTerminal, at: 4)
        let generationBack = [line(.generation, status: "running", generation: 2), line(.generation, status: "running", generation: 1)]
        expect("generation back", start + generationBack, .afterTerminal, at: 4)
        let resumed = [line(.status, status: "failed"), line(.generation, status: "queued", generation: 1, name: "workPlan"),
                       line(.status, status: "queued", generation: 1, name: "workPlan"), line(.toolCall, generation: nil)]
        expect("resumed work plan", start + resumed)
        expect("recovered unknown", start + [line(.status, status: "unknown", generation: 1), line(.status, status: "completed", generation: 1)])
        expect("result kept when it raced the cancel", start + [line(.status, status: "cancelling", generation: 1),
                                                                line(.status, status: "completed", generation: 1)])
        expect("decision after the approval closed", waiting + [line(.approvalCleared, status: "running", approval: shown), claim],
               .approvalAfterStop, at: 5)
        var late = claim
        late.time = Date().addingTimeInterval(120)
        var expiring = waiting
        expiring[3].expires = Date().addingTimeInterval(60)
        expect("decision after expiry", expiring + [late], .approvalAfterStop, at: 4)
        expect("dispatch after the claim", waiting + [claim, dispatch, sent])
        expect("dispatch before the claim", waiting + [dispatch, claim], .sentBeforeClaim, at: 4)
        expect("dispatch after a cancel", waiting + [claim, line(.cancel, generation: nil), dispatch], .approvalAfterStop, at: 6)
        expect("dispatched twice", waiting + [claim, dispatch, dispatch], .approvalReused, at: 6)
        expect("dispatch after the task ended", waiting + [claim, line(.status, status: "completed"), dispatch], .approvalAfterStop, at: 6)
        expect("decision after a clear, mid-history", [line(.approvalCleared, status: "running", approval: shown), claim],
               .approvalAfterStop, at: 1)
        let midway = [line(.acceptAck, request: request), line(.status, status: "running"), claim, sent]
        expect("trace that starts mid-history", midway)
        for (label, events, rule, index) in cases {
            let found = TraceCheck.check(events.enumerated().map { var event = $1; event.seq = $0 + 1; return event })
            if let rule {
                let ok = found.count == 1 && found[0].rule == rule && found[0].index == index
                try require(ok, "caught: \(label) → \(rule.rawValue) at line \(index + 1)\(ok ? "" : " (got \(found))")")
            } else {
                try require(found.isEmpty, "allowed: \(label)\(found.isEmpty ? "" : " (got \(found))")")
            }
        }
    }
}
