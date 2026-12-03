import Foundation
import Darwin
import CryptoKit
import DarvisCore
import DarvisHost
import DarvisUI

private final class StubAPNs: @unchecked Sendable {
    struct Sent { let request: URLRequest; let body: Data }
    private let lock = NSLock()
    private var sent: [Sent] = []
    private var reply: (Int, String?) = (200, nil)
    private var logs: [String] = []
    func answer(_ status: Int, _ reason: String?) { lock.withLock { reply = (status, reason) } }
    func take() -> [Sent] { lock.withLock { defer { sent = [] }; return sent } }
    func note(_ line: String) { lock.withLock { logs.append(line) } }
    var log: [String] { lock.withLock { logs } }
    var count: Int { lock.withLock { sent.count } }
    var send: AgentPush.Send {
        { [self] request, body in lock.withLock { sent.append(Sent(request: request, body: body)); return reply } }
    }
}

private final class StubActivityMac: TaskActivityTarget, @unchecked Sendable {
    struct Registered { let token: Data; let activity: String; let taskID: UUID; let shown: TaskActivity.State }
    private let lock = NSLock()
    private var list: [Registered] = []
    func taskActivitySupport() async throws -> Bool { true }
    func taskActivityRegister(_ token: Data, activity: String, taskID: UUID, environment: String, shown: TaskActivity.State) async throws {
        lock.withLock { list.append(Registered(token: token, activity: activity, taskID: taskID, shown: shown)) }
    }
    var registered: [Registered] { lock.withLock { list } }
}

private final class MacOverHostRPC: TaskActivityTarget, @unchecked Sendable {
    let push: TaskActivityPush, box: RecordBox
    init(push: TaskActivityPush, box: RecordBox) { self.push = push; self.box = box }
    func taskActivitySupport() async throws -> Bool { true }
    func taskActivityRegister(_ token: Data, activity: String, taskID: UUID, environment: String, shown: TaskActivity.State) async throws {
        _ = try HostRPC.taskActivity(.taskActivityRegister(token: token, activity: activity, taskID: taskID, environment: environment,
                                                           shown: shown), records: [box.record], push: push)
    }
}

extension SelfTest {
    static func taskActivityPushCheck() async throws {
        let root = URL(fileURLWithPath: "/tmp/dvlive-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("agent-push", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = P256.Signing.PrivateKey()
        let topic = "app.darvis.phone"
        try Data(#"{"keyID":"ABCDE12345","teamID":"TEAM123456","topic":"\#(topic)"}"#.utf8).write(to: folder.appendingPathComponent("apns.json"))
        try Data(key.pemRepresentation.utf8).write(to: folder.appendingPathComponent("apns.p8"))
        for file in ["apns.json", "apns.p8"] { chmod(folder.appendingPathComponent(file).path, 0o600) }
        chmod(folder.path, 0o700)

        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        let pairing = try PairingEndpoint(host: "100.64.0.9", port: 18741, name: "Mac", identity: UUID(), secret: Data(repeating: 7, count: 32))
        let apns = StubAPNs()
        let signer = AgentPush(directory: folder, send: apns.send, now: { clock }, log: { apns.note($0) })
        let push = TaskActivityPush(directory: folder, send: apns.send, now: { clock }, signer: signer, log: { apns.note($0) })
        let markers = ["MARKER-TITLE-7f3a", "MARKER-FOLDER-91bc", "MARKER-PROMPT-c2d4"]
        func plan(_ done: Int, of total: Int) -> [AgentPlanItem] {
            (0..<total).map { AgentPlanItem(text: "\(markers[2]) step \($0)", status: $0 < done ? .completed : .pending) }
        }
        var task = TaskRecord(kind: .codex, title: markers[0], prompt: markers[2], target: "Codex",
                              projectPath: "/Users/alex/\(markers[1])", status: .running, createdAt: clock)
        task.agentPlan = plan(0, of: 5)
        let tokenA = Data(repeating: 0xa1, count: 80), tokenB = Data(repeating: 0xb2, count: 80)
        let hexA = String(repeating: "a1", count: 80), hexB = String(repeating: "b2", count: 80)
        let activityA = UUID().uuidString, activityB = UUID().uuidString
        let shown = TaskActivity.state(task)
        func register(_ token: Data, _ activity: String, _ records: [TaskRecord], shown: TaskActivity.State = shown, id: UUID? = nil) throws {
            _ = try HostRPC.taskActivity(.taskActivityRegister(token: token, activity: activity, taskID: id ?? task.id,
                                                               environment: "development", shown: shown), records: records, push: push)
        }
        func refused(_ body: () throws -> Void) -> Bool { (try? body()) == nil }
        func bodies(_ sent: [StubAPNs.Sent]) -> [[String: Any]] {
            sent.compactMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
        }
        func aps(_ body: [String: Any]) -> [String: Any] { body["aps"] as? [String: Any] ?? [:] }
        func content(_ body: [String: Any]) -> [String: Any] { aps(body)["content-state"] as? [String: Any] ?? [:] }
        func step() async { push.tasksChanged([task]); await push.settle() }

        try require(refused { try register(tokenA, activityA, [task]) }, "a registration with no current pairing is refused")
        push.pairingStarted(pairing, fresh: false)

        var chat = task; chat.id = UUID(); chat.kind = .conversation
        var outside = task; outside.id = UUID()
        outside.externalAgentSession = AgentSession(kind: .codex, threadID: "t", title: markers[0], directory: markers[1], updatedAt: clock)
        var leaky = shown; leaky.word = markers[0]
        try require(refused { try register(tokenA, activityA, [task, chat], id: chat.id) }
                    && refused { try register(tokenA, activityA, [task, outside], id: outside.id) }
                    && refused { try register(tokenA, activityA, [task], id: UUID()) }
                    && refused { try register(tokenA, activityA, [task], shown: leaky) }
                    && refused { try register(tokenA, "not an id; \(markers[0])", [task]) }
                    && refused { try register(Data(repeating: 1, count: 4), activityA, [task]) }, "malformed or wrong-task registrations are refused")
        try require(!push.isWatching, "a refused registration keeps nothing")

        try register(tokenA, activityA, [task])
        try register(tokenB, activityB, [task])
        await step()
        try require(apns.take().isEmpty, "the state both phones already show is not pushed again")

        task.agentPlan = plan(3, of: 5)
        await step()
        var sent = apns.take()
        try require(sent.count == 2 && Set(sent.compactMap { $0.request.url?.lastPathComponent }) == [hexA, hexB],
                    "one update per phone; one phone's registration never replaced the other's")
        try require(sent.allSatisfy { $0.request.value(forHTTPHeaderField: "apns-push-type") == "liveactivity"
                        && $0.request.value(forHTTPHeaderField: "apns-topic") == "\(topic).push-type.liveactivity"
                        && $0.request.url?.host == "api.sandbox.push.apple.com" }, "liveactivity push type and topic")
        try require(bodies(sent).allSatisfy { content($0)["done"] as? Int == 3 && content($0)["total"] as? Int == 5
                        && content($0)["word"] as? String == StatusWord.working && content($0)["label"] as? String == TaskActivity.label
                        && content($0)["light"] as? String == "working" && aps($0)["event"] as? String == "update" },
                    "plan 3 of 5 gives 3/5, 코딩 작업 · 일하는 중")
        var all = sent

        await step()
        try require(apns.take().isEmpty, "a repeated equal state is not sent")

        task.status = .awaitingApproval
        try register(tokenB, activityB, [task], shown: TaskActivity.state(task))
        await step()
        sent = apns.take()
        try require(sent.count == 1 && sent[0].request.url?.lastPathComponent == hexA
                    && content(bodies(sent)[0])["word"] as? String == StatusWord.awaitingApproval
                    && content(bodies(sent)[0])["light"] as? String == "needsYou", "awaitingApproval gives one needs-you update")
        all += sent

        let alerts = AgentPush(directory: folder, send: apns.send, now: { clock }, log: { apns.note($0) })
        alerts.pairingStarted(pairing, fresh: false)
        try alerts.register(Data(repeating: 0xcd, count: 32), environment: "development")
        apns.answer(410, "BadDeviceToken")
        task.status = .running
        await step()
        sent = apns.take()
        try require(sent.count == 2, "a change goes to both phones")
        all += sent
        try require(alerts.tokens.all(pairing: AgentPushTokens.pairingID(pairing)).count == 1, "a 410 leaves the alert device token in place")
        await step()
        try require(apns.take().isEmpty, "a failed push is not retried")
        apns.answer(200, nil)

        task.status = .completed
        task.agentPlan = plan(5, of: 5)
        await step()
        sent = apns.take()
        try require(sent.count == 2 && bodies(sent).allSatisfy { aps($0)["event"] as? String == "end"
                        && content($0)["word"] as? String == StatusWord.done && content($0)["light"] as? String == "done"
                        && aps($0)["dismissal-date"] as? Int != nil }, "exactly one end per phone at completed")
        all += sent
        await step()
        try require(apns.take().isEmpty && !push.isWatching, "nothing more for that task after its end")

        let activityC = UUID().uuidString
        var bare = TaskRecord(kind: .claude, title: markers[0], prompt: markers[2], target: "Claude", projectPath: markers[1],
                              status: .running, createdAt: clock)
        try register(tokenA, activityC, [bare], shown: TaskActivity.state(bare), id: bare.id)
        bare.status = .awaitingInput
        push.tasksChanged([bare]); await push.settle()
        sent = apns.take()
        try require(sent.count == 1 && content(bodies(sent)[0])["done"] == nil && content(bodies(sent)[0])["total"] == nil,
                    "a task with no plan gives no count")
        all += sent

        let envelope: Set<String> = ["timestamp", "event", "content-state", "dismissal-date"]
        try require(bodies(all).count == all.count && bodies(all).allSatisfy { Set($0.keys) == ["aps"]
                        && Set(aps($0).keys).isSubset(of: envelope) && Set(content($0).keys).isSubset(of: TaskActivity.stateKeys) },
                    "the body holds only the content-state keys and the APNs envelope")
        let text = all.map { String(decoding: $0.body, as: UTF8.self) } + apns.log
        try require(!text.contains { line in markers.contains { line.contains($0) } }, "no task text in any body or log line")
        try require(!apns.log.contains { $0.contains(hexA) || $0.contains(hexB) || $0.contains("content-state") },
                    "no token or payload in the log")

        bare.status = .running
        try register(tokenA, activityC, [bare], shown: TaskActivity.state(bare), id: bare.id)
        push.pairingStopped()
        bare.status = .completed
        push.tasksChanged([bare]); await push.settle()
        try require(apns.take().isEmpty && push.isWatching, "while sharing is off nothing is sent and the token stays")
        bare.status = .running
        try require(refused { try register(tokenA, activityC, [bare], shown: TaskActivity.state(bare), id: bare.id) }, "while sharing is off a registration is refused")
        push.pairingStarted(pairing, fresh: false)
        try register(tokenA, activityC, [bare], shown: TaskActivity.state(bare), id: bare.id)
        let other = try PairingEndpoint(host: "100.64.0.9", port: 18741, name: "Mac", identity: UUID(), secret: Data(repeating: 9, count: 32))
        push.pairingStarted(other, fresh: true)
        bare.status = .awaitingApproval
        push.tasksChanged([bare]); await push.settle()
        try require(apns.take().isEmpty, "a new pairing drops the old pairing's activities")

        let watched = TaskActivityPush(directory: folder, send: apns.send, now: { clock }, signer: signer, log: { apns.note($0) })
        watched.pairingStarted(pairing, fresh: false)
        let box = RecordBox(bare)
        try watched.register(tokenA, activity: activityC, taskID: bare.id, environment: "development",
                             shown: TaskActivity.state(bare), records: [bare])
        let watch = watched.watch(every: .milliseconds(20)) { [box] in [box.record] }
        box.set { $0.status = .running }
        for _ in 0..<150 where apns.count == 0 { try await Task.sleep(for: .milliseconds(20)) }
        watch.cancel()
        await watched.settle()
        try require(apns.take().count == 1, "the poll pushes a status change the change stream never announced")

        try await phoneSide(markers: markers, clock: clock)
        try await reconnect(folder: folder, signer: signer, apns: apns, pairing: pairing, clock: clock, hex: hexA)
        try await sharingRestart(folder: folder, signer: signer, apns: apns, pairing: pairing, clock: clock)
        print("task activity push: ok")
    }

    @MainActor private static func reconnect(folder: URL, signer: AgentPush, apns: StubAPNs, pairing: PairingEndpoint,
                                             clock: Date, hex: String) async throws {
        let push = TaskActivityPush(directory: folder, send: apns.send, now: { clock }, signer: signer, log: { apns.note($0) })
        push.pairingStarted(pairing, fresh: false)
        var task = TaskRecord(kind: .codex, title: "t", prompt: "p", target: "Codex", status: .running, createdAt: clock)
        task.agentPlan = (0..<5).map { AgentPlanItem(text: "s\($0)", status: $0 < 1 ? .completed : .pending) }
        let box = RecordBox(task)
        let mac = MacOverHostRPC(push: push, box: box)
        let controller = PhoneTaskActivity()
        var updated = 0
        controller.isEnabled = { true }
        controller.start = { _ in UUID().uuidString }
        controller.update = { _, _ in updated += 1 }
        let phoneMac = UUID()
        await controller.seen([box.record], mac: phoneMac, target: mac)
        try require(controller.current != nil, "the activity starts")
        await controller.tokenChanged(Data(repeating: 0xa1, count: 80), activity: controller.current?.activity ?? "")
        try require(push.isWatching, "the Mac holds the token")

        push.pairingStopped()
        push.pairingStarted(pairing, fresh: false)
        try require(push.isWatching, "a sharing restart keeps the token")
        await controller.seen([box.record], mac: phoneMac, target: mac)
        try require(push.isWatching && updated == 0, "the next read with the same state registers the token again")
        push.tasksChanged([box.record]); await push.settle()
        try require(apns.take().isEmpty, "registering again sends nothing by itself")

        box.set { $0.agentPlan = (0..<5).map { AgentPlanItem(text: "s\($0)", status: $0 < 2 ? .completed : .pending) } }
        push.tasksChanged([box.record]); await push.settle()
        var sent = apns.take()
        let update = sent.first.flatMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }?["aps"] as? [String: Any]
        try require(sent.count == 1 && sent[0].request.url?.lastPathComponent == hex && update?["event"] as? String == "update"
                    && (update?["content-state"] as? [String: Any])?["done"] as? Int == 2, "the next plan change sends one update")
        box.set { $0.status = .completed }
        push.tasksChanged([box.record]); await push.settle()
        push.tasksChanged([box.record]); await push.settle()
        sent = apns.take()
        let end = sent.first.flatMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }?["aps"] as? [String: Any]
        try require(sent.count == 1 && end?["event"] as? String == "end", "completing the task sends exactly one end")
    }

    private static func sharingRestart(folder: URL, signer: AgentPush, apns: StubAPNs, pairing: PairingEndpoint,
                                       clock: Date) async throws {
        func make() -> TaskActivityPush {
            TaskActivityPush(directory: folder, send: apns.send, now: { clock }, signer: signer, log: { apns.note($0) })
        }
        func plan(_ done: Int) -> [AgentPlanItem] { (0..<5).map { AgentPlanItem(text: "s\($0)", status: $0 < done ? .completed : .pending) } }
        func running() -> TaskRecord {
            var task = TaskRecord(kind: .codex, title: "t", prompt: "p", target: "Codex", status: .running, createdAt: clock)
            task.agentPlan = plan(1)
            return task
        }
        func events(_ sent: [StubAPNs.Sent]) -> [String] {
            sent.compactMap { ((try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any])?["aps"] as? [String: Any])?["event"] as? String }
        }
        func register(_ push: TaskActivityPush, _ token: Data, _ activity: String, _ task: TaskRecord, records: [TaskRecord],
                      shown: TaskActivity.State? = nil) throws {
            _ = try HostRPC.taskActivity(.taskActivityRegister(token: token, activity: activity, taskID: task.id, environment: "development",
                                                               shown: shown ?? TaskActivity.state(running())), records: records, push: push)
        }
        func refused(_ body: () throws -> Void) -> Bool { (try? body()) == nil }
        let token = Data(repeating: 0xc3, count: 80), later = Data(repeating: 0xd4, count: 80)
        let hex = String(repeating: "c3", count: 80), laterHex = String(repeating: "d4", count: 80)
        _ = apns.take()

        do {
            let push = make()
            push.pairingStarted(pairing, fresh: false)
            var task = running()
            try register(push, token, UUID().uuidString, task, records: [task])
            push.pairingStopped()
            push.pairingStarted(pairing, fresh: false)
            push.tasksChanged([task]); await push.settle()
            try require(apns.take().isEmpty && push.isWatching, "(a) the restart keeps the token and sends nothing by itself")
            task.agentPlan = plan(2)
            push.tasksChanged([task]); await push.settle()
            var sent = apns.take()
            try require(events(sent) == ["update"] && sent[0].request.url?.lastPathComponent == hex, "(a) the next plan change sends one update")
            task.status = .completed
            push.tasksChanged([task]); await push.settle()
            push.tasksChanged([task]); await push.settle()
            sent = apns.take()
            try require(events(sent) == ["end"] && !push.isWatching, "(a) completing the task sends exactly one end")
        }

        do {
            let push = make()
            push.pairingStarted(pairing, fresh: false)
            let task = running()
            let activity = UUID().uuidString
            try register(push, token, activity, task, records: [task])
            push.pairingStopped()
            let box = RecordBox(task)
            box.set { $0.status = .completed; $0.agentPlan = plan(5) }
            push.tasksChanged([box.record]); await push.settle()
            try require(apns.take().isEmpty, "(b) nothing is pushed while sharing is off")
            try require(refused { try register(push, later, UUID().uuidString, running(), records: [running()]) },
                        "(b) a registration while sharing is off is refused")
            push.pairingStarted(pairing, fresh: false)
            let watch = push.watch(every: .seconds(60)) { [box] in [box.record] }
            for _ in 0..<150 where apns.count == 0 { try await Task.sleep(for: .milliseconds(20)) }
            watch.cancel()
            await push.settle()
            try register(push, token, activity, box.record, records: [box.record])
            await push.settle()
            let sent = apns.take()
            try require(events(sent) == ["end"] && sent[0].request.url?.lastPathComponent == hex && !push.isWatching,
                        "(b) turning sharing on sends exactly one end and nothing else")

            try register(push, later, activity, box.record, records: [box.record])
            await push.settle()
            let rotated = apns.take()
            try require(events(rotated) == ["end"] && rotated[0].request.url?.lastPathComponent == laterHex && !push.isWatching,
                        "(b) a new token for an activity that already ended gets its own end")

            var stale = box.record; stale.status = .running
            try register(push, token, activity, stale, records: [stale])
            push.tasksChanged([box.record]); await push.settle()
            try require(apns.take().isEmpty && !push.isWatching, "(b) a registration from a list read older than the end keeps nothing")
        }

        do {
            let push = make()
            push.pairingStarted(pairing, fresh: false)
            var task = running()
            let activity = UUID().uuidString
            try register(push, token, activity, task, records: [task])
            push.pairingStopped()
            push.pairingStarted(pairing, fresh: false)
            task.status = .completed
            try register(push, later, activity, task, records: [task])
            await push.settle()
            var sent = apns.take()
            try require(events(sent) == ["end"] && sent[0].request.url?.lastPathComponent == laterHex && !push.isWatching,
                        "(c) a registration for a task that already ended sends exactly one end and no update")
            push.tasksChanged([task]); await push.settle()
            try register(push, later, activity, task, records: [task])
            await push.settle()
            try require(apns.take().isEmpty && !push.isWatching, "(c) a repeated late registration sends nothing more")

            let gone = running(), goneActivity = UUID().uuidString
            try register(push, token, goneActivity, gone, records: [gone])
            try register(push, later, goneActivity, gone, records: [])
            await push.settle()
            sent = apns.take()
            try require(events(sent) == ["end"] && !push.isWatching, "(c) a registration for a task gone from the list ends it once")

            var chat = task; chat.id = UUID(); chat.kind = .conversation
            try require(refused { try register(push, later, UUID().uuidString, running(), records: []) }
                        && refused { try register(push, later, UUID().uuidString, chat, records: [chat]) },
                        "(c) an unknown task or a chat that ended is refused")
            var shownDone = task; shownDone.id = UUID()
            try register(push, later, UUID().uuidString, shownDone, records: [shownDone], shown: TaskActivity.state(shownDone))
            await push.settle()
            try require(apns.take().isEmpty && !push.isWatching, "(c) an ended state the phone already shows sends nothing")
        }

        do {
            let other = try PairingEndpoint(host: "100.64.0.9", port: 18741, name: "Mac", identity: UUID(), secret: Data(repeating: 5, count: 32))
            for (next, fresh) in [(pairing, true), (other, false)] {
                let push = make()
                push.pairingStarted(pairing, fresh: false)
                var task = running()
                let activity = UUID().uuidString
                try register(push, token, activity, task, records: [task])
                push.pairingStopped()
                push.pairingStarted(next, fresh: fresh)
                try require(!push.isWatching, "(d) a new pairing drops every token")
                task.agentPlan = plan(3)
                push.tasksChanged([task]); await push.settle()
                task.status = .completed
                push.tasksChanged([task]); await push.settle()
                try require(refused { try register(push, later, activity, running(), records: []) }, "(d) the old activity is unknown now")
                try require(apns.take().isEmpty, "(d) nothing is sent after a new pairing")
            }

            let push = make()
            push.pairingStarted(pairing, fresh: false)
            var task = running()
            let seen = push.currentPairing
            push.pairingStarted(other, fresh: true)
            try require(refused {
                _ = try HostRPC.taskActivity(.taskActivityRegister(token: token, activity: UUID().uuidString, taskID: task.id,
                                                                   environment: "development", shown: TaskActivity.state(task)),
                                             records: [task], pairing: seen, push: push)
            } && !push.isWatching, "(d) a registration that waited across a new pairing is refused")
            task.agentPlan = plan(3)
            push.tasksChanged([task]); await push.settle()
            try require(apns.take().isEmpty, "(d) nothing goes to a token from before the new pairing")
        }
    }

    @MainActor private static func phoneSide(markers: [String], clock: Date) async throws {
        let controller = PhoneTaskActivity()
        var started: [TaskActivity.State] = [], updated: [TaskActivity.State] = [], ended: [TaskActivity.State] = []
        var enabled = true
        controller.isEnabled = { enabled }
        controller.start = { started.append($0); return UUID().uuidString }
        controller.update = { updated.append($1) }
        controller.end = { ended.append($1) }
        let mac = UUID(), otherMac = UUID(), target = StubActivityMac()
        var older = TaskRecord(kind: .codex, title: markers[0], prompt: markers[2], target: "Codex", status: .running,
                               createdAt: clock.addingTimeInterval(-60))
        older.agentPlan = [AgentPlanItem(text: "a", status: .completed)]
        var newer = TaskRecord(kind: .acp, title: markers[0], prompt: markers[2], target: "ACP", status: .running, createdAt: clock)
        newer.agentPlan = (0..<5).map { AgentPlanItem(text: "s\($0)", status: $0 < 3 ? .completed : .pending) }
        let chat = TaskRecord(kind: .conversation, title: markers[0], prompt: markers[2], target: "Darvis", status: .running,
                              createdAt: clock.addingTimeInterval(60))

        enabled = false
        await controller.seen([older, newer], mac: mac, target: target)
        try require(started.isEmpty && controller.current == nil, "Live Activities off: nothing starts")
        enabled = true

        await controller.seen([older, newer, chat], mac: mac, target: target)
        try require(started.count == 1 && controller.current?.taskID == newer.id && started[0].done == 3 && started[0].total == 5
                    && started[0].label == TaskActivity.label, "one activity for the newest coding task, 3/5")
        await controller.tokenChanged(Data(repeating: 0xe1, count: 80), activity: controller.current?.activity ?? "")
        try require(target.registered.count == 1 && target.registered[0].taskID == newer.id && target.registered[0].shown == started[0],
                    "its token goes to the Mac with the state shown")
        await controller.seen([older, newer], mac: mac, target: target)
        try require(target.registered.count == 2 && target.registered[1].shown == started[0] && updated.isEmpty,
                    "a read with the same state registers the token again, without an update")

        var trimmed = newer; trimmed.agentPlan = nil; trimmed.status = .awaitingApproval
        await controller.seen([older, trimmed], mac: mac, target: target)
        try require(updated.last?.done == 3 && updated.last?.word == StatusWord.awaitingApproval, "a reply without a plan keeps the count")
        await controller.seen([], mac: otherMac, target: target)
        try require(ended.isEmpty, "another Mac's list does not end it")
        var finished = newer; finished.status = .completed
        await controller.seen([older, finished], mac: mac, target: target)
        try require(ended.count == 1 && ended[0].word == StatusWord.done && started.count == 2 && controller.current?.taskID == older.id,
                    "the activity ends with the final state, then the next coding task gets one")
        await controller.seen([], mac: mac, target: target)
        try require(ended.count == 2 && controller.current == nil, "a task gone from the list ends its activity")
    }
}

private final class RecordBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TaskRecord
    init(_ record: TaskRecord) { value = record }
    var record: TaskRecord { lock.withLock { value } }
    func set(_ change: (inout TaskRecord) -> Void) { lock.withLock { change(&value) } }
}
