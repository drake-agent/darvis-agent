import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func standingApprovalCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-standing-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = root.appendingPathComponent("claude-fixture.py")
        try Data(standingClaudeFixture.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claude.path)

        let codex = root.appendingPathComponent("codex-fixture")
        try Data(approvalFixture.utf8).write(to: codex)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: codex.path)
        try standingAnswerTable()
        let traces = root.appendingPathComponent("traces")
        TraceRecorder.shared.configure(directory: traces, enabled: true)

        let claudeSide = try standingHost(root: root, name: "claude-grant", codex: codex, claude: claude)
        let granted = try await standingRun(claudeSide, kind: .claude, prompt: "two", first: .acceptForSession)
        try require(granted.firstCard != nil && !granted.laterCardShown, "claude grant: the second file change is never shown as a card")
        try require(granted.final.status == .completed, "claude grant: the task completes, \(granted.final.error ?? granted.final.status.rawValue)")
        try require(FileManager.default.fileExists(atPath: claudeSide.project.appendingPathComponent("second.txt").path),
                    "claude grant: the second file exists")
        let last = granted.final.approvalHistory?.last
        try require(last?.automatic == true && last?.submission.decision == .accept && last?.basis == .taskGrant
                    && last?.note == StandingApproval.grantNote, "claude grant: history ends with the automatic grant entry")
        print("PASS: claude grant answers the second file change")

        let codexSide = try standingHost(root: root, name: "codex-grant", codex: codex, claude: claude)
        let codexGranted = try await standingRun(codexSide, kind: .codex, prompt: "session update second.txt", first: .acceptForSession)
        try require(codexGranted.firstCard != nil && !codexGranted.laterCardShown && codexGranted.final.status == .completed
                    && FileManager.default.fileExists(atPath: codexSide.project.appendingPathComponent("effect2").path),
                    "codex grant: the second file change is answered with no card")
        try require(historyShape(granted.final) == historyShape(codexGranted.final),
                    "same history shape: claude \(historyShape(granted.final)) codex \(historyShape(codexGranted.final))")
        print("PASS: claude and codex grants leave the same history")

        let ruled = try standingHost(root: root, name: "rule", codex: codex, claude: claude)
        try await ruled.host.addApprovalRule(kind: .fileChange, command: nil, folder: ruled.project)
        for (kind, prompt) in [(TaskKind.claude, "one"), (.codex, "file")] {
            let run = try await standingRun(ruled, kind: kind, prompt: prompt, first: nil)
            let entry = run.final.approvalHistory?.last
            try require(run.firstCard == nil && !run.laterCardShown && run.final.status == .completed && entry?.automatic == true
                        && entry?.submission.decision == .accept && entry?.basis == .rule && entry?.note == StandingApproval.ruleNote,
                        "rule: a matching \(kind.rawValue) card is allowed by the rule with no card")
        }
        for rule in await ruled.host.approvalRules() { try await ruled.host.removeApprovalRule(rule.id) }
        let afterRemove = try await standingRun(ruled, kind: .claude, prompt: "one", first: .decline)
        try require(afterRemove.firstCard != nil && afterRemove.final.approvalHistory?.last?.automatic != true,
                    "rule removed: a fresh claude task asks again")
        print("PASS: an always rule answers both agents, and asks again once removed")

        var cleared = false
        for _ in 0..<500 {
            if await claudeSide.host.taskGrantCountForTesting() == 0 { cleared = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(cleared, "grant ends with the run: no grant left within 5 s")
        let next = try await standingRun(claudeSide, kind: .claude, prompt: "one", first: .decline)
        try require(next.firstCard != nil, "grant ends with the run: a new task's first file change is shown")
        let deleting = try await standingRun(codexSide, kind: .codex, prompt: "session delete gone.txt", first: .acceptForSession)
        try require(deleting.laterCardShown && deleting.final.approvalHistory?.last?.submission.decision == .decline,
                    "codex grant: a delete card after a grant is shown, then declined")
        print("PASS: a grant ends with its run and never covers a delete")
        try standingTracesCheck(traces)
        try await stopDuringRuleLookup(root: root, codex: codex, claude: claude)
        print("DARVIS_STANDING_APPROVAL_OK")
    }

    static func stopDuringRuleLookup(root: URL, codex: URL, claude: URL) async throws {
        let name = "Stop during the rule lookup sends no allow"
        func fail(_ reason: String) -> Error { print("FAIL: \(name): \(reason)"); return CheckError.failed("\(name): \(reason)") }
        let side = try standingHost(root: root, name: "stop-lookup", codex: codex, claude: claude)
        try await side.host.addApprovalRule(kind: .fileChange, command: nil, folder: side.project)
        TraceRecorder.shared.configure(directory: root.appendingPathComponent("stop-lookup-traces"), enabled: true)
        defer { TraceRecorder.shared.configure(directory: nil, enabled: nil) }
        let lookup = HoldStamps(), stop = HoldStamps()
        TimingFaults.shared.setHooks(hold: { point, id in
            switch point {
            case "host.rules.matched":
                lookup.stamp("hold reached \(id)")
                await lookup.waitForRelease()
                lookup.stamp("approval resumed")
            case "host.cancel.processed":
                lookup.stamp("stop processed")
                await stop.waitForRelease()
            default: break
            }
        }, note: { point, id in if point == "host.approval.answered" { stop.stamp("answered \(id)") } })
        defer { TimingFaults.shared.setHooks(hold: nil, note: nil) }
        var request = TaskRequest(kind: .claude, prompt: "one", projectPath: side.project.path)
        request.target = "Claude Code"; request.codexPrompt = .init(original: "one", text: "one")
        let task = try await side.host.submit(request)
        guard let reached = await lookup.first(prefix: "hold reached ", within: .seconds(10)) else {
            lookup.release(); stop.release(); _ = try? await side.host.cancel(task.id)
            throw fail("the run never reached the hold after the rule lookup")
        }
        let approvalID = String(reached.dropFirst("hold reached ".count))
        let stopping = Task { try await side.host.cancel(task.id) }
        let processed = await lookup.first(prefix: "stop processed", within: .seconds(10)) != nil
        lookup.release()
        let answered = await stop.first(prefix: "answered \(approvalID)", within: .seconds(10)) != nil
        stop.release()
        _ = try await stopping.value
        guard processed, answered else {
            throw fail(processed ? "the held approval never finished" : "the Stop never reached the task")
        }
        func traceLines() -> [[String: Any]] {
            TraceRecorder.shared.flush()
            return ((try? String(contentsOf: TraceRecorder.shared.file(for: task.id), encoding: .utf8)) ?? "")
                .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        var final: TaskRecord?
        for _ in 0..<1000 {
            if let current = await side.store.get(task.id), current.status.isTerminal,
               traceLines().contains(where: { $0["kind"] as? String == "status" && $0["status"] as? String == current.status.rawValue }) {
                final = current; break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let final else { throw fail("the task's finished status was not saved and traced within 10 s") }
        let order = lookup.stamps.map { $0.hasPrefix("hold reached ") ? "hold reached" : $0 }
        guard order == ["hold reached", "stop processed", "approval resumed"] else {
            print("FAIL: \(name): order mismatch \(order)"); throw CheckError.failed("\(name): order mismatch \(order)")
        }
        let held = traceLines().filter { ($0["approval"] as? String)?.uppercased() == approvalID.uppercased() }
        if held.contains(where: { $0["kind"] as? String == TraceEvent.Kind.approvalDispatch.rawValue }) {
            throw fail("an allow was sent (approval.dispatch \(approvalID))")
        }
        if held.contains(where: { $0["kind"] as? String == TraceEvent.Kind.approvalAwait.rawValue }) {
            throw fail("the approval was shown as a card (approval.await \(approvalID))")
        }
        if final.approvalHistory?.contains(where: { $0.automatic == true && $0.submission.approvalID.uuidString == approvalID }) == true {
            throw fail("an automatic approval was recorded")
        }
        if FileManager.default.fileExists(atPath: side.project.appendingPathComponent("one.txt").path) { throw fail("one.txt was written") }
        if final.status == .completed { throw fail("the task completed") }
        print("PASS: \(name)")
    }

    static func standingAnswerTable() throws {
        let cards: [(name: String, card: CodexApprovalRequest, grantable: Bool)] = [
            ("command", .init(kind: .command, command: "swift test", cwd: "/tmp"), false),
            ("update", .init(kind: .fileChange, files: [.init(path: "a.txt", operation: "update", diff: "")]), true),
            ("delete", .init(kind: .fileChange, files: [.init(path: "a.txt", operation: "delete", diff: "")]), false),
            ("move", .init(kind: .fileChange, files: [.init(path: "a.txt", operation: "move", diff: "", movePath: "b.txt")]), false),
        ]
        for item in cards {
            for ruleMatches in [false, true] { for off in [false, true] { for grant in [false, true] {
                let answer = StandingApproval.answer(for: item.card, ruleMatches: ruleMatches, standingRulesOff: off, taskGrant: grant)
                let expected: StandingApproval.Answer = ruleMatches && !off ? .rule : grant && item.grantable ? .taskGrant : .ask
                try require(answer == expected, "table: \(item.name) rule=\(ruleMatches) off=\(off) grant=\(grant) gave \(answer)")
            } } }
        }
        try require(StandingApproval.Answer.ask.recorded == nil && StandingApproval.Answer.rule.recorded?.basis == .rule
                    && StandingApproval.Answer.taskGrant.recorded?.basis == .taskGrant, "table: recorded bases")
        print("PASS: standing answer table \(cards.count * 8) cases")
    }

    typealias StandingSide = (host: HostClient, store: TaskStore, project: URL)
    static func standingHost(root: URL, name: String, codex: URL, claude: URL) throws -> StandingSide {
        let project = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let store = try TaskStore(directory: root.appendingPathComponent(name + "-store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude,
                              approvalDirectory: root.appendingPathComponent(name + "-rules"))
        return (host, store, project)
    }

    static func standingTracesCheck(_ traces: URL) throws {
        TraceRecorder.shared.flush()
        let results = try TraceCheck.check(path: traces)
        TraceRecorder.shared.configure(directory: nil, enabled: nil)
        for result in results { result.violations.forEach { print("     \(result.file.lastPathComponent): \($0)") } }
        try require(!results.isEmpty && results.allSatisfy { $0.violations.isEmpty && $0.skipped == 0 },
                    "standing runs keep every trace rule (\(results.count) traces)")
        let events = try results.flatMap { try TraceRecorder.read($0.file).events }
        let autos = events.filter { $0.kind == .approvalAuto && ($0.basis == "rule" || $0.basis == "taskGrant") }
        let sent = Dictionary(events.filter { $0.kind == .approvalDispatch }.compactMap { e in e.request.map { ($0, e.text) } },
                              uniquingKeysWith: { first, _ in first })
        try require(Set(autos.compactMap(\.basis)) == ["rule", "taskGrant"]
                    && autos.allSatisfy { auto in auto.request.map { (sent[$0] ?? nil) == auto.text } ?? false },
                    "every rule and grant allow is recorded under the request and decision it was dispatched with (\(autos.count))")
    }

    static func historyShape(_ record: TaskRecord) -> [String] {
        (record.approvalHistory ?? []).map { "\($0.automatic == true) \($0.submission.decision.rawValue) \($0.note ?? "-")" }
    }

    static func standingRun(_ side: StandingSide, kind: TaskKind, prompt: String, first: CodexApprovalDecision?) async throws
        -> (final: TaskRecord, firstCard: CodexApprovalRequest?, laterCardShown: Bool) {
        let (host, store, project) = side
        var request = TaskRequest(kind: kind, prompt: prompt, projectPath: project.path)
        if kind == .claude { request.target = "Claude Code"; request.codexPrompt = .init(original: prompt, text: prompt) }
        let task = try await host.submit(request)
        var firstCard: CodexApprovalRequest?
        var laterShown = false
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            guard let current = await store.get(task.id) else { throw CheckError.failed("\(prompt): missing task") }
            if current.status.isTerminal { return (current, firstCard, laterShown) }
            if let card = current.pendingApproval, card.id != firstCard?.id {
                if firstCard == nil, let first {
                    firstCard = card
                    _ = try await host.decideApproval(task.id, submission: .init(approval: card, decision: first))
                } else {
                    laterShown = true
                    _ = try? await host.decideApproval(task.id, submission: .init(approval: card, decision: .decline))
                }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = try? await host.cancel(task.id)
        throw CheckError.failed("\(prompt): \(kind.rawValue) task not finished within 10 s")
    }
}

let standingClaudeFixture = #"""
#!/usr/bin/env python3
import json, os, sys
args=sys.argv[1:]
assert args[args.index('--permission-mode')+1]=='manual'
session=args[args.index('--session-id')+1]
def emit(value): print(json.dumps(value),flush=True)
init=json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id'],'response':{}}})
mode=json.loads(sys.stdin.readline())['message']['content']
emit({'type':'system','subtype':'init','session_id':session,'cwd':os.getcwd(),'tools':['Read','Edit','Write','Bash'],'mcp_servers':[],'permissionMode':'default'})
names=['first.txt','second.txt'] if mode=='two' else ['one.txt']
for index,name in enumerate(names):
    data={'file_path':os.path.join(os.getcwd(),name),'content':'DARVIS_APPROVED'}
    emit({'type':'control_request','request_id':'permission-%d'%index,'request':{'subtype':'can_use_tool','tool_name':'Write','input':data}})
    line=sys.stdin.readline()
    if not line: sys.exit(0)
    response=json.loads(line)['response']
    assert response['request_id']=='permission-%d'%index
    if response['response']['behavior']!='allow': break
    with open(name,'w') as file: file.write('DARVIS_APPROVED')
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'done','permission_denials':[]})
"""#

final class HoldStamps: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    private var released = false
    var stamps: [String] { lock.withLock { list } }
    func stamp(_ text: String) { lock.withLock { list.append(text) } }
    func release() { lock.withLock { released = true } }
    func waitForRelease() async {
        while !lock.withLock({ released }) { try? await Task.sleep(for: .milliseconds(5)) }
    }
    func first(prefix: String, within limit: Duration) async -> String? {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            if let hit = stamps.first(where: { $0.hasPrefix(prefix) }) { return hit }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }
}
