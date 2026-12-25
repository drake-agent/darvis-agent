import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func lunaConfirmLockCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-luna-lock-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = CodexConversationServer(executable: try lunaClockFake(root, mode: "lock"),
                                             tools: ConversationTools(memory: ConversationMemory(directory: root)), logDirectory: root)
        await server.setTurnClockForTesting(3)
        await server.warmUp() // the turn clock measures the turn, not the app-server launch
        let screen = LunaCardScreen()
        do {
            let turnA = Task { await lunaClockTurn(server, screen, "A: 두 개 기억해") }
            try require(await lunaWait(20) { await screen.isShown(1) }, "turn A shows its first card")
            try await Task.sleep(for: .milliseconds(500))
            turnA.cancel()
            _ = await turnA.value
            let ended = LunaTurnEnded()
            let turnB = Task { let r = await lunaClockTurn(server, screen, "B: 하나 기억해"); await ended.set(); return r }
            try await Task.sleep(for: .seconds(1))
            let onScreen = await screen.count(), bShown = await screen.isShown(2)
            try require(onScreen == 1 && !bShown,
                        "a cancelled turn's woken waiter does not free the lock: turn B's card waits behind turn A's open card")
            await screen.answer(1, with: .declined)
            try require(await lunaWait(10) { await screen.isShown(2) }, "turn B's card shows once turn A's card closed")
            try require(await screen.maxOnScreen == 1, "one card on screen at a time")
            try await Task.sleep(for: .seconds(4))
            try require(!(await ended.done), "an old card's settle does not resume the new turn's clock: B is not cut off under its card")
            await screen.answer(2, with: .declined)
            let resultB = await turnB.value
            guard case .success(let answer) = resultB else { throw CheckError.failed("turn B ends normally after its card: \(resultB)") }
            try require(answer.contains("답변"), "turn B answers after its card")
            await server.stop()
            print("LUNA_CONFIRM_LOCK_OK")
        } catch {
            await screen.closeAll()
            await server.stop()
            throw error
        }
    }

    static func lunaTimeoutCardCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-luna-timeout-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let replies = root.appendingPathComponent("replies.log")
        let ran = LunaRanTools(), driver = LeaseRecordingDriver()
        let tools = ConversationTools(memory: ConversationMemory(directory: root),
                                      computer: ComputerControl(driver: driver, typingPause: .zero, lookSettle: .zero),
                                      perform: { call in await ran.add("\(call)"); return "열었어요." })
        let server = CodexConversationServer(executable: try lunaClockFake(root, mode: "late", replies: replies),
                                             tools: tools, logDirectory: root)
        await server.setTurnClockForTesting(1)
        await server.warmUp() // the turn clock measures the turn, not the app-server launch
        let screen = LunaCardScreen()
        do {
            let started = Date()
            let result = await lunaClockTurn(server, screen, "C: 천천히 기억해")
            let seconds = Date().timeIntervalSince(started)
            try require(await screen.asked == 0, "no card is shown after the time-out")
            guard case .failure(let error) = result, error.localizedDescription.contains("시간 지남") else {
                throw CheckError.failed("the turn ends as timed out: \(result)")
            }
            try require(seconds >= 5.5, "the grace period is not cut short (ended after \(String(format: "%.1f", seconds)) s, clock 1 s + grace 5 s)")
            let lines = ((try? String(contentsOf: replies, encoding: .utf8)) ?? "").split(separator: "\n")
            try require(lines.count == 3 && lines.allSatisfy { $0.contains("\"success\": false") },
                        "each late tool call gets a failure reply: \(lines)")
            try require(await ran.calls.isEmpty, "a late tool that needs no approval does not run: \(await ran.calls)")
            try require(await driver.events.isEmpty, "a late computer tool does not run: \(await driver.events.map(\.kind))")
            await server.stop()
            print("LUNA_TIMEOUT_CARD_OK")
        } catch {
            await screen.closeAll()
            await server.stop()
            throw error
        }
        try await lunaStaleTimeoutCheck()
    }

    static func lunaStaleTimeoutCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-luna-stale-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let server = CodexConversationServer(executable: try lunaClockFake(root, mode: "stale"),
                                             tools: ConversationTools(memory: ConversationMemory(directory: root)), logDirectory: root)
        await server.setTurnClockForTesting(1)
        let screen = LunaCardScreen()
        do {
            let started = Date()
            let turnA = Task { await lunaClockTurn(server, screen, "A: 늦게 시작해") }
            try await Task.sleep(for: .milliseconds(500))
            await server.setTurnClockForTesting(30)
            try await Task.sleep(for: .milliseconds(600))
            let turnB = Task { await lunaClockTurn(server, screen, "B: 이어서 해") }
            try await Task.sleep(for: .milliseconds(100))
            turnA.cancel()
            let resultA = await turnA.value
            guard case .failure = resultA else { throw CheckError.failed("turn A ends as stopped: \(resultA)") }
            let resultB = await turnB.value
            let seconds = Date().timeIntervalSince(started)
            guard case .success(let answer) = resultB, answer.contains("답변") else {
                throw CheckError.failed("a stale time-out never finishes the next turn: turn B ended after \(String(format: "%.1f", seconds)) s with \(resultB)")
            }
            try require(seconds >= 6.5, "turn B outlived turn A's grace (ended after \(String(format: "%.1f", seconds)) s)")
            await server.stop()
            print("LUNA_STALE_TIMEOUT_OK")
        } catch {
            await screen.closeAll()
            await server.stop()
            throw error
        }
    }

    static func lunaStaleAcceptCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-luna-accept-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let scheduler = RoutineScheduler(store: RoutineStore(directory: root.appendingPathComponent("routines", isDirectory: true)),
                                         run: { _, _ in RoutineRunResult(outcome: .ok, text: "") }, deliver: { _, _ in })
        let routine = try await scheduler.create(title: "아침 정리", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "정리해요"), delivery: .notch) // copy:fixture
        let trigger = MacTrigger(source: .card(match: "darvis.", status: "review"), routineID: routine.id, routineTitle: routine.title, createdAt: Date())
        try await scheduler.applyTriggers { state, _ in state = MacTriggers.add(trigger, to: state) }
        let sources = TriggerSources(folder: { _ in [] }, entry: { _ in nil }, calendarAccess: { false }, calendars: { [] },
                                     calendarEvents: { _, _, _ in [] }, darvisSavedEvent: { _ in false },
                                     readPR: { _, _ in .failed }, readBoard: { nil })
        let triggers = EventTriggers(scheduler: scheduler, sources: sources)
        let replies = root.appendingPathComponent("replies.log")
        let tools = ConversationTools(memory: ConversationMemory(directory: root), routines: scheduler, triggers: triggers)
        let fake = try lunaClockFake(root, mode: "delete", replies: replies,
                                     targets: (routine.id.uuidString, trigger.id.uuidString))
        let server = CodexConversationServer(executable: fake, tools: tools, logDirectory: root)
        await server.setTurnClockForTesting(30)
        let screen = LunaCardScreen(), results = LunaToolResults()
        let work = ConversationWorkReporter(plan: { _, _ in }, started: { _ in }, finished: { _, text, success, _ in await results.add(text, success) })
        do {
            for (card, name) in [(1, "delete_routine"), (2, "delete_trigger")] {
                let turn = Task {
                    await ConversationTools.$work.withValue(work) { await lunaClockTurn(server, screen, "\(name) 해 줘") }
                }
                try require(await lunaWait(20) { await screen.isShown(card) }, "\(name): the turn shows its card")
                try await Task.sleep(for: .milliseconds(500))
                turn.cancel()
                guard case .failure = await turn.value else { throw CheckError.failed("\(name): the stopped turn ends as stopped") }
                await screen.answer(card, with: .accepted)
                try require(await lunaWait(10) { await results.all.count == card }, "\(name): the tool finishes after the late yes")
                let result = await results.all[card - 1]
                try require(!result.success, "\(name): a yes to a stopped turn's card is a failure, not a delete (\(result.text))")
            }
            try require(await scheduler.routines().contains { $0.id == routine.id }, "delete_routine: the routine is kept after a stale yes")
            try require(await triggers.triggers().contains { $0.id == trigger.id }, "delete_trigger: the trigger is kept after a stale yes")
            let lines = ((try? String(contentsOf: replies, encoding: .utf8)) ?? "").split(separator: "\n")
            try require(!lines.contains { $0.contains("\"success\": true") }, "no success reply reaches the app server: \(lines)")
            await server.stop()
            print("LUNA_STALE_ACCEPT_OK")
        } catch {
            await screen.closeAll()
            await server.stop()
            throw error
        }
    }

    private static func lunaClockTurn(_ server: CodexConversationServer, _ screen: LunaCardScreen, _ prompt: String) async -> Result<String, Error> {
        do {
            let answer = try await ConversationTools.$confirmation.withValue({ approval in await screen.ask(approval) }) {
                try await server.turn(chain: UUID(), prompt: prompt, history: [], effort: "low", onDelta: { _ in })
            }
            return .success(answer)
        } catch { return .failure(error) }
    }

    private static func lunaWait(_ seconds: Double, _ condition: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if await condition() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
        return await condition()
    }

    private static func lunaClockFake(_ root: URL, mode: String, replies: URL? = nil,
                                      targets: (routine: String, trigger: String) = ("", "")) throws -> URL {
        let script = root.appendingPathComponent("fake-luna-\(mode)")
        let source = #"""
        #!/usr/bin/python3
        import json, sys, time
        MODE, REPLIES, ROUTINE, TRIGGER = "MODEVALUE", "REPLIESPATH", "ROUTINEID", "TRIGGERID"
        def out(message): print(json.dumps(message, ensure_ascii=False), flush=True)
        def read():
            line = sys.stdin.readline()
            if not line: sys.exit(0)
            return json.loads(line)
        thread, turns, waiting = "fake-thread", 0, {}
        def tool(request_id, turn, text, name="remember", arguments=None):
            waiting[request_id] = turn
            out({"id": request_id, "method": "item/tool/call", "params": {"threadId": thread, "turnId": turn,
                 "callId": "call-%d" % request_id, "namespace": None, "tool": name, "arguments": arguments or {"text": text}}})
        threads = 0
        def complete(turn, status, text=None):
            if text:
                body = {"type": "agentMessage", "id": "item-%s" % turn, "text": text}
                for method in ("item/started", "item/completed"):
                    out({"method": method, "params": {"threadId": thread, "turnId": turn, "item": body}})
            out({"method": "turn/completed", "params": {"threadId": thread, "turn": {"id": turn, "status": status}}})
        while True:
            value = read()
            method = value.get("method")
            if method == "initialized": continue
            if "id" in value and "method" not in value:
                turn = waiting.pop(value["id"], None)
                if turn and MODE == "lock" and turns == 2: complete(turn, "completed", "답변")
                if turn and MODE in ("late", "delete"):
                    with open(REPLIES, "a") as f: f.write(json.dumps(value, ensure_ascii=False) + "\n")
                continue
            if method == "initialize": result = {}
            elif method == "config/read": result = {"config": {"mcp_servers": {}}}
            elif method == "model/list": result = {"data": [{"id": "gpt-6-luna", "supportedReasoningEfforts": [{"reasoningEffort": "low"}, {"reasoningEffort": "max"}]}]}
            elif method == "thread/start":
                threads += 1
                if MODE == "stale" and threads == 1: time.sleep(1.5)
                result = {"model": value["params"]["model"], "modelProvider": "openai", "runtimeWorkspaceRoots": [], "thread": {"id": thread}}
            elif method == "mcpServerStatus/list": result = {"data": []}
            elif method == "turn/start":
                turns += 1
                if MODE == "stale": time.sleep(6)
                result = {"turn": {"id": "fake-turn-%d" % turns}}
            elif method == "turn/interrupt":
                out({"id": value["id"], "result": {}})
                if MODE in ("lock", "delete"): complete(value["params"].get("turnId", "fake-turn-%d" % turns), "interrupted")
                continue
            else:
                out({"id": value["id"], "result": {}})
                continue
            out({"id": value["id"], "result": result})
            if method == "turn/start":
                turn = "fake-turn-%d" % turns
                if MODE == "lock" and turns == 1: tool(901, turn, "사과"); tool(902, turn, "배")
                elif MODE == "lock": tool(903, turn, "포도")
                elif MODE == "stale": complete(turn, "completed", "답변")
                elif MODE == "delete" and turns == 1: tool(907, turn, "", "delete_routine", {"routine": ROUTINE})
                elif MODE == "delete": tool(908, turn, "", "delete_trigger", {"trigger": TRIGGER})
                else:
                    time.sleep(2); tool(904, turn, "사과")
                    tool(905, turn, "", "open_app", {"app": "Notes"}); tool(906, turn, "", "open_any_app", {"name": "Notes"})
        """#.replacingOccurrences(of: "MODEVALUE", with: mode).replacingOccurrences(of: "REPLIESPATH", with: replies?.path ?? "")
            .replacingOccurrences(of: "ROUTINEID", with: targets.routine).replacingOccurrences(of: "TRIGGERID", with: targets.trigger)
        try Data(source.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }
}

private actor LunaCardScreen {
    private var shown: [Int: CheckedContinuation<ConversationConfirmation, Never>] = [:]
    private(set) var asked = 0
    private(set) var maxOnScreen = 0

    func ask(_ approval: CodexApprovalRequest) async -> ConversationConfirmation {
        asked += 1
        let n = asked
        return await withCheckedContinuation { continuation in
            shown[n] = continuation
            maxOnScreen = max(maxOnScreen, shown.count)
        }
    }

    func answer(_ n: Int, with decision: ConversationConfirmation) { shown.removeValue(forKey: n)?.resume(returning: decision) }
    func closeAll() { for n in shown.keys.sorted() { answer(n, with: .declined) } }
    func isShown(_ n: Int) -> Bool { shown[n] != nil }
    func count() -> Int { shown.count }
}

private actor LunaToolResults {
    private(set) var all: [(text: String, success: Bool)] = []
    func add(_ text: String, _ success: Bool) { all.append((text, success)) }
}

private actor LunaRanTools { private(set) var calls: [String] = []; func add(_ call: String) { calls.append(call) } }

private actor LunaTurnEnded { private(set) var done = false; func set() { done = true } }
