import Foundation
import Darwin
import DarvisCore
import DarvisHost

private actor LocalAskHeard {
    private(set) var prompts: [String] = []
    func reply(_ prompt: String) async -> String {
        prompts.append(prompt)
        if prompt.contains("느린") { try? await Task.sleep(for: .seconds(3)) }
        return "답: " + prompt
    }
}

extension SelfTest {
    static func localAskCheck() async throws {
        let root = URL(fileURLWithPath: "/tmp/dvask-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root.appendingPathComponent("store", isDirectory: true))
        let heard = LocalAskHeard()
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [],
                              conversation: .init { prompt, _, _, _ in await heard.reply(prompt) }, approvalDirectory: root)
        let now = Date()
        let inbox = AgentInbox.Snapshot(sessions: [
            AgentInbox.Session(agent: .claude, sessionID: "s-wait", cwd: "/tmp/proj-a", state: .blocked, message: "Bash 실행 허용?",
                               lastSeen: now, stateSince: now.addingTimeInterval(-60)),
            AgentInbox.Session(agent: .codex, sessionID: "s-work", cwd: "/tmp/proj-b", state: .working, message: nil,
                               lastSeen: now, stateSince: now),
        ])
        let usage = PlanUsageSnapshot(readings: [UsageReading(agent: .codex, windows: [
            UsageWindow(id: "codex.primary", minutes: 300, usedPercent: 82, resetsAt: now.addingTimeInterval(3600)),
            UsageWindow(id: "codex.old", minutes: 300, usedPercent: 99, resetsAt: now.addingTimeInterval(-10)),
        ], readAt: now)])
        let sources = LocalAskServer.Sources(appVersion: "9.9-test", inbox: { inbox }, usage: { usage })
        let path = root.appendingPathComponent("run/s.sock").path
        let server = LocalAskServer(client: host, path: path, sources: sources)
        try server.start()
        defer { server.stop() }
        var info = stat()
        try require(lstat(path, &info) == 0 && (info.st_mode & 0o777) == 0o600
                    && stat((path as NSString).deletingLastPathComponent, &info) == 0 && (info.st_mode & 0o777) == 0o700,
                    "the socket is 0600 in a 0700 folder")
        let transport = LocalAsk.socketTransport(path: path)
        var codes = Set<LocalAsk.ErrorCode>()

        func run(_ arguments: [String], socket: String = path, factory: ((String) -> LocalAsk.Transport)? = nil,
                 expect outcome: LocalAsk.Outcome, _ label: String) async throws -> [String: Any] {
            let output = await LocalAsk.main(arguments + ["--json"], socket: socket, poll: .milliseconds(100), transport: factory)
            try require(output.outcome == outcome, "\(label): exit \(outcome.rawValue), got \(output.outcome.rawValue) \(output.json)")
            try require(!output.json.contains("\n"), "\(label): the envelope is one line")
            guard let object = try JSONSerialization.jsonObject(with: Data(output.json.utf8)) as? [String: Any],
                  let ok = object["ok"] as? Bool, let meta = object["_meta"] as? [String: Any],
                  meta["version"] as? Int == LocalAsk.protocolVersion else {
                throw CheckError.failed("\(label): not an envelope: \(output.json)")
            }
            if ok {
                try require(Set(object.keys) == ["ok", "result", "_meta"], "\(label): success is ok/result/_meta: \(object.keys)")
            } else {
                guard Set(object.keys) == ["ok", "error", "_meta"], let error = object["error"] as? [String: Any],
                      let raw = error["code"] as? String, let code = LocalAsk.ErrorCode(rawValue: raw),
                      let message = error["message"] as? String, !message.isEmpty,
                      let steps = error["nextSteps"] as? [String], steps.count == 1, !steps[0].isEmpty else {
                    throw CheckError.failed("\(label): failure is ok/error{code,message,nextSteps}/_meta: \(output.json)")
                }
                try require(code.outcome == outcome, "\(label): \(raw) exits \(code.outcome.rawValue)")
                codes.insert(code)
            }
            return object
        }
        func code(_ object: [String: Any]) -> String? { (object["error"] as? [String: Any])?["code"] as? String }
        func result(_ object: [String: Any]) -> [String: Any] { object["result"] as? [String: Any] ?? [:] }

        let done = try await run(["오늘 할 일 정리해 줘", "--wait", "--timeout", "20"], expect: .done, "ask --wait")
        try require(result(done)["status"] as? String == "completed" && result(done)["result"] as? String == "답: 오늘 할 일 정리해 줘"
                    && (done["_meta"] as? [String: Any])?["app"] as? String == "9.9-test", "ask --wait gets the answer: \(done)")
        let queued = try await run(["ask", "status"], expect: .done, "ask with an explicit verb")
        let queuedID = try unwrapOrFail(result(queued)["id"] as? String, "ask returns the id")
        try await Task.sleep(for: .milliseconds(300))
        let read = try await run(["task", queuedID], expect: .done, "task <id>")
        try require(result(read)["id"] as? String == queuedID, "task reads back its own ask")
        let slow = try await run(["느린 질문", "--wait", "--timeout", "1"], expect: .timedOut, "slow --wait")
        try require((slow["error"] as? [String: Any])?["taskId"] is String, "a --wait that runs out names the task")

        let status = result(try await run(["status"], expect: .done, "status"))
        try require(status["app"] as? String == "9.9-test" && status["protocolVersion"] as? Int == 2
                    && status["inbox"] as? Bool == true && status["usage"] as? Bool == true, "status: app up, version: \(status)")
        let tasks = (result(try await run(["tasks"], expect: .done, "tasks"))["tasks"] as? [[String: Any]]) ?? []
        try require(tasks.contains { $0["title"] as? String != nil && $0["status"] as? String == "completed" }
                    && !tasks.contains { $0["result"] != nil || $0["prompt"] != nil }, "tasks: state, no answers: \(tasks)")
        let one = (result(try await run(["tasks", "--limit", "1"], expect: .done, "tasks --limit"))["tasks"] as? [[String: Any]]) ?? []
        try require(one.count == 1, "tasks --limit 1 gives one")
        let waiting = result(try await run(["inbox"], expect: .done, "inbox"))
        let sessions = waiting["waiting"] as? [[String: Any]] ?? []
        try require(waiting["enabled"] as? Bool == true && waiting["total"] as? Int == 2 && sessions.count == 1
                    && sessions[0]["sessionId"] as? String == "s-wait" && sessions[0]["state"] as? String == "blocked",
                    "inbox: the one waiting session of two: \(waiting)")
        let off = try LocalAsk.wireDecoder.decode(LocalAsk.Response.self, from: await LocalAskServer.handle(
            try LocalAsk.wireEncoder.encode(LocalAsk.Request(verb: .inbox)), client: host,
            sources: LocalAskServer.Sources(appVersion: "x", inbox: { nil }, usage: { nil })))
        try require(off.result?.inbox == LocalAsk.InboxResult(enabled: false, total: 0, waiting: []), "inbox off: enabled false, nothing listed")
        let gauge = result(try await run(["usage"], expect: .done, "usage"))
        let readings = gauge["readings"] as? [[String: Any]] ?? []
        let windows = readings.first?["windows"] as? [[String: Any]] ?? []
        try require(gauge["available"] as? Bool == true && windows.count == 1 && windows[0]["usedPercent"] as? Double == 82,
                    "usage: the reading, reset windows dropped: \(gauge)")

        let dials = Locked(0)
        let counting: (String) -> LocalAsk.Transport = { path in
            dials.mutate { $0 += 1 }
            return LocalAsk.socketTransport(path: path)
        }
        for bad in [["taks"], ["--bogus", "hi there"], ["task", "not-a-uuid"], ["tasks", "--limit", "0"], ["tasks", "--limit", "x"],
                    ["status", "extra"], ["   "], ["말 하나", "--timeout", "5"], ["inbox", "--wait"],
                    ["ask", String(repeating: "가", count: 1_001)], [], ["--socket", String(repeating: "a", count: 200), "status"]] {
            let object = try await run(bad, socket: root.appendingPathComponent("none.sock").path, factory: counting,
                                       expect: .usage, "bad input \(bad.prefix(3))")
            try require(code(object) == "bad_input", "\(bad.prefix(3)) is bad_input, not darvis_not_running")
        }
        try require(dials.value == 0, "no bad call reached the socket (\(dials.value))")
        try require(LocalAsk.parse(["--", "--json"]) == .success(.run(LocalAsk.Command(verb: .ask, text: "--json")))
                    && LocalAsk.parse(["--", "status"]) == .success(.run(LocalAsk.Command(verb: .ask, text: "status")))
                    && LocalAsk.parse(["--", "hello"]) == .success(.run(LocalAsk.Command(verb: .ask, text: "hello")))
                    && LocalAsk.parse(["--json", "--", "tasks", "알려줘"]) == .success(.run(LocalAsk.Command(verb: .ask, text: "tasks 알려줘"))),
                    "after -- everything is words: never a verb, never a typo")
        let heavy = TaskRecord(kind: .conversation, title: "e" + String(repeating: "\u{0301}", count: 30_000), prompt: "x", target: "Darvis")
        try require(LocalAsk.TaskSummary(heavy).title.utf8.count <= 4 * LocalAsk.TaskSummary.titleScalars,
                    "a task title stays small even when one character is 30,000 combining marks")

        _ = try await run(["status"], socket: root.appendingPathComponent("none.sock").path, expect: .unreachable, "no socket")
        _ = try await run(["아무 말", "--wait"], socket: root.appendingPathComponent("none.sock").path, expect: .unreachable, "no socket ask")

        let v1: (String) -> LocalAsk.Transport = { _ in { data in await LocalAskServer.handleV1(data, client: host) } }
        try require(code(try await run(["status"], factory: v1, expect: .incompatible, "v1 app")) == "incompatible_version",
                    "a v1 app fails as incompatible_version")
        let v3: (String) -> LocalAsk.Transport = { _ in { _ in try LocalAsk.wireEncoder.encode(LocalAsk.Response(app: "10", result: LocalAsk.Payload(), v: 3)) } }
        _ = try await run(["status"], factory: v3, expect: .incompatible, "app on protocol 3")
        let newer = try LocalAsk.wireDecoder.decode(LocalAsk.Response.self, from: try await transport(
            try LocalAsk.wireEncoder.encode(LocalAsk.Request(verb: .status, v: 3))))
        try require(newer.error?.code == .incompatibleVersion, "a CLI on protocol 3 is told incompatible_version")
        let unknownVerb = try LocalAsk.wireDecoder.decode(LocalAsk.Response.self, from: try await transport(
            Data(#"{"v":2,"verb":"approve"}"#.utf8)))
        try require(unknownVerb.error?.code == .incompatibleVersion, "a verb this app does not know is incompatible_version")

        let fullPath = root.appendingPathComponent("run/full.sock").path
        let full = LocalAskServer(client: host, path: fullPath, sources: sources, maxInFlight: 0)
        try full.start()
        defer { full.stop() }
        _ = try await run(["status"], socket: fullPath, expect: .busy, "a full server")

        let mutePath = root.appendingPathComponent("run/mute.sock").path
        var muteAddress = try unwrapOrFail(LocalAsk.address(mutePath), "mute address")
        let mute = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(mute); unlink(mutePath) }
        let bound = withUnsafePointer(to: &muteAddress) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(mute, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        try require(bound == 0 && listen(mute, 4) == 0, "mute listener")
        let started = ContinuousClock.now
        _ = try await run(["status"], socket: mutePath, factory: { LocalAsk.socketTransport(path: $0, seconds: 1) }, expect: .timedOut, "a silent app")
        try require(ContinuousClock.now - started < .seconds(5), "a silent app times out, not hangs")

        let big = try LocalAsk.wireEncoder.encode(LocalAsk.Response(app: "x", result: LocalAsk.Payload(
            task: LocalAsk.TaskState(id: UUID(), status: .completed, result: String(repeating: "가", count: 400_000)))))
        let capped = LocalAskServer.sized(big, app: "x")
        let cappedReply = try LocalAsk.wireDecoder.decode(LocalAsk.Response.self, from: capped)
        try require(big.count > LocalAsk.maxReplyBytes && capped.count < 4_096 && cappedReply.error?.code == .refused,
                    "a reply over 1 MB is refused with a reason, not sent")
        try require(LocalAskServer.sized(Data("{}".utf8), app: "x") == Data("{}".utf8), "a small reply goes as it is")
        _ = try await run(["아이디어 스크립트가 쓴 글"], expect: .failed, "fast intent")
        try require(!(await store.all().contains { $0.prompt.contains("스크립트가 쓴 글") }), "a refused fast intent stores nothing")
        let other = try await store.submit(TaskRequest(kind: .conversation, prompt: "폰에서 한 말", target: "Darvis"))
        try require(code(try await run(["task", other.id.uuidString], expect: .failed, "someone else's task")) == "refused",
                    "a task that did not come in here is refused")

        try require(codes == Set(LocalAsk.ErrorCode.allCases), "every error code is reachable: \(codes.map(\.rawValue).sorted())")

        let legacy = try JSONDecoder().decode(LocalAsk.Reply.self, from: try await transport(try JSONEncoder().encode(LocalAsk.Call.ask("옛 방식 질문"))))
        let legacyID = try unwrapOrFail(legacy.id, "a v1 ask is still taken")
        try await Task.sleep(for: .milliseconds(300))
        let legacyStatus = try JSONDecoder().decode(LocalAsk.Reply.self, from: try await transport(try JSONEncoder().encode(LocalAsk.Call.status(legacyID))))
        try require(legacyStatus.id == legacyID, "a v1 status still answers")
        let approval = #"{"decideApproval":{"_0":"00000000-0000-0000-0000-000000000000"}}"#
        let refused = try JSONDecoder().decode(LocalAsk.Reply.self, from: try await transport(Data(approval.utf8)))
        try require(refused.id == nil && refused.error != nil, "a phone call such as an approval is refused")
        let peek = try JSONDecoder().decode(LocalAsk.Reply.self, from: try await transport(try JSONEncoder().encode(LocalAsk.Call.status(other.id))))
        try require(peek.id == nil && peek.error != nil, "v1: a task that did not come in here cannot be read")

        var address = LocalAsk.address(path)!
        let quitter = socket(AF_UNIX, SOCK_STREAM, 0)
        LocalAsk.noSigpipe(quitter)
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(quitter, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        _ = LocalAsk.writeAll(quitter, LocalAsk.frame(try LocalAsk.wireEncoder.encode(LocalAsk.Request(verb: .ask, text: "끊고 가는 질문"))))
        close(quitter)
        try await Task.sleep(for: .milliseconds(500))
        _ = try await run(["다음 질문", "--wait", "--timeout", "20"], expect: .done, "after a hang-up")
        let asked = await store.all().filter { $0.prompt == "오늘 할 일 정리해 줘" }
        try require(asked.count == 1 && asked[0].resumable == nil, "an ask is stored like a routine's turn: not run again after a restart")
        let plain = await LocalAsk.main(["plain 질문", "--wait"], socket: path, poll: .milliseconds(100))
        try require(plain.outcome == .done && plain.lines == ["답: plain 질문"], "plain output is the answer: \(plain.lines)")
        _ = heard
        print("LOCAL_ASK_OK")
    }
}
