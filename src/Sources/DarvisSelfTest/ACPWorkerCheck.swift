import Foundation
import Darwin
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    final class WorkerBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [ACPWorker] = []
        var list: [ACPWorker] { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
    }

    struct ACPRig {
        let root: URL, project: URL, logs: URL, codexLogs: URL, agent: URL
        let store: TaskStore, host: HostClient, tools: ConversationTools, workers: WorkerBox
        var fake: ACPWorker { workers.list.first { $0.name == "fake" }! }

        func call(_ agent: String = "fake", mode: String = "build", brief: String) throws -> ConversationToolCall {
            try ConversationTools.parse("dispatch_coding", arguments: ["agent": agent, "mode": mode, "folder": project.path, "brief": brief])
        }
        func dispatch(_ brief: String, agent: String = "fake", mode: String = "build") async throws -> TaskRecord {
            let turn = UUID()
            let text = try await ConversationTurn.$id.withValue(turn) {
                try await tools.performConfirmed(try call(agent, mode: mode, brief: brief)) { _ in .accepted }
            }
            guard ConversationTools.ran(text), let record = await store.all().first(where: { $0.dispatchedBy == turn }) else {
                throw CheckError.failed("dispatched (\(text))")
            }
            return record
        }
        func events() -> String { (try? String(contentsOf: logs.appendingPathComponent("events.log"), encoding: .utf8)) ?? "" }
        func wire() -> String { (try? String(contentsOf: logs.appendingPathComponent("wire.log"), encoding: .utf8)) ?? "" }
        func lastPID() -> pid_t? {
            ((try? String(contentsOf: logs.appendingPathComponent("pids.log"), encoding: .utf8)) ?? "")
                .split(separator: "\n").last.flatMap { pid_t(String($0)) }
        }
        func release() throws {
            try Data().write(to: logs.appendingPathComponent("release"))
            try Data().write(to: codexLogs.appendingPathComponent("release"))
        }
        func hold() {
            try? FileManager.default.removeItem(at: logs.appendingPathComponent("release"))
            try? FileManager.default.removeItem(at: codexLogs.appendingPathComponent("release"))
        }
        func settle() async throws {
            try release()
            for record in await store.all() where !record.status.isTerminal {
                if record.status == .awaitingApproval { _ = try? await host.cancel(record.id) }
                _ = try await SelfTest.waitStore(store, record.id) { $0.status.isTerminal }
            }
            hold()
        }
    }

    static func acpWorkerCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-acp-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project"), logs = root.appendingPathComponent("acp-logs")
        let codexLogs = root.appendingPathComponent("logs")
        for folder in [project, logs, codexLogs] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/fake-acp-agent.py")
        let agent = root.appendingPathComponent("fake-acp-agent.py"), codex = root.appendingPathComponent("fake-codex.py")
        try FileManager.default.copyItem(at: fixture, to: agent)
        try Data(dispatchCodexFixture.utf8).write(to: codex)
        for script in [agent, codex] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        let workers = WorkerBox()
        workers.list = [ACPWorker(name: "fake", executable: agent.path, environment: ["FAKE_ACP_LOG": logs.path, "FAKE_ACP_TARGET": project.path])]
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], approvalDirectory: root,
                              claudeApprovalWindow: .seconds(60))
        await host.setACPWorkers { workers.list }
        let dispatcher = CodingDispatcher(available: true) { workers.list }
        dispatcher.bind(host)
        let tools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory")), dispatcher: dispatcher)
        let rig = ACPRig(root: root, project: project, logs: logs, codexLogs: codexLogs, agent: agent, store: store, host: host,
                         tools: tools, workers: workers)

        let cases: [(String, (ACPRig) async throws -> Void)] = [
            ("ACP-1 runtime: initialize, session/new in the folder, prompt, result", acpRuntime),
            ("ACP-2 build approvals: card, 허용 → allow_once, 거절 → reject_once", acpApprovals),
            ("ACP-3 refused before start: unknown, edited or re-added worker", acpRefusals),
            ("ACP-4 steer: the note is the next prompt after the turn", acpSteer),
            ("ACP-5 cancel mid-turn and while a card is open", acpCancel),
            ("ACP-6 missing executable, failed initialize, health rows, key refused", acpMissing),
            ("ACP-7 old task and settings JSON decode unchanged", acpDecode),
            ("ACP-8 one turn runs Codex and an ACP worker at once", acpMixed),
            ("ACP-9 a Hugging Face token is refused in every field; other stored workers are kept", acpHuggingFace),
            ("ACP-10 plan/review read-only: asks rejected, a sneaky write fails and leaves the folder, answer returned", acpReadOnly),
            ("ACP-11 read-only sandbox: protected folders, git worktree folders, profile quoting", acpSandboxRules),
            ("ACP-12 version: a v1 reply numbered 2 runs, a v2 info reply is refused; login: authenticate once, then retry", acpLogin),
            ("ACP-13 models: config option and legacy list, unknown model refused, list remembered; key only from the Keychain", acpModels)
        ]
        var failed = 0
        for (name, run) in cases {
            do { try await run(rig); print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
            try? await rig.settle()
        }
        print("ACP-WORKER-CHECK ran=\(cases.count) failed=\(failed)")
        if failed > 0 { throw CheckError.failed("acp worker: \(failed) failed") }
    }

    final class ACPEvents: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [ACPEvent] = []
        func add(_ event: ACPEvent) { lock.withLock { list.append(event) } }
        var all: [ACPEvent] { lock.withLock { list } }
        var ended: ACPEvent? { all.last { if case .completed = $0 { true } else if case .failed = $0 { true } else if case .cancelled = $0 { true } else { false } } }
    }

    static func endedEvent(_ events: ACPEvents) async throws -> ACPEvent {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let ended = events.ended { return ended }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CheckError.failed("the session ended")
    }

    static func acpRuntime(_ rig: ACPRig) async throws {
        let events = ACPEvents()
        let session = ACPSession(executable: rig.agent, arguments: [], environment: SealedEnvironment.acp(overrides: ["FAKE_ACP_LOG": rig.logs.path]),
                                 project: rig.project, prompt: "README 읽고 요약", worker: "fake") { events.add($0) }
        await session.start()
        guard case .completed(let text) = try await endedEvent(events) else { throw CheckError.failed("completed (\(events.all))") }
        try require(text == "작업을 끝냈어요.", "the joined answer is the result (\(text))")
        try require(events.all.contains { if case .started = $0 { true } else { false } }, "started after session/new")
        try require(events.all.contains { if case .plan(let items) = $0 { items.count == 2 } else { false } }, "the plan arrives")
        try require(rig.events().contains("cwd " + rig.project.path), "session/new names the task folder")
        let wire = rig.wire()
        try require(wire.contains(#""method":"initialize""#) && wire.contains(#""protocolVersion":1"#) && wire.contains(#""terminal":false"#),
                    "initialize asks for ACP v1 with no client terminal")
        try require(await session.processExited(), "the agent process is gone after the turn")
        let bad = ACPEvents()
        let failing = ACPSession(executable: rig.agent, arguments: [],
                                 environment: SealedEnvironment.acp(overrides: ["FAKE_ACP_LOG": rig.logs.path, "FAKE_ACP_BADINIT": "1"]),
                                 project: rig.project, prompt: "시작", worker: "fake") { bad.add($0) }
        await failing.start()
        guard case .failed(let reason) = try await endedEvent(bad) else { throw CheckError.failed("failed initialize ends the run") }
        try require(reason.contains("initialize"), "a plain reason names initialize (\(reason))")
    }

    static func fakeRun(_ rig: ACPRig, _ mode: [String: String], model: String? = nil, authMethod: String? = nil,
                        prompt: String = "README 읽고 요약") async throws -> (ACPEvent, ACPEvents) {
        let events = ACPEvents()
        let session = ACPSession(executable: rig.agent, arguments: [],
                                 environment: SealedEnvironment.acp(overrides: mode.merging(["FAKE_ACP_LOG": rig.logs.path]) { a, _ in a }),
                                 project: rig.project, prompt: prompt, worker: "fake", model: model, authMethod: authMethod) { events.add($0) }
        await session.start()
        return (try await endedEvent(events), events)
    }

    static func acpLogin(_ rig: ACPRig) async throws {
        guard case .completed = try await fakeRun(rig, ["FAKE_ACP_INIT": "v2"]).0 else { throw CheckError.failed("a v1 reply numbered 2 runs") }
        guard case .failed(let v2) = try await fakeRun(rig, ["FAKE_ACP_INIT": "info"]).0, v2.contains("ACP v1") else {
            throw CheckError.failed("a v2 reply is refused in plain words")
        }
        guard case .completed(let text) = try await fakeRun(rig, ["FAKE_ACP_AUTH": "agent"]).0 else { throw CheckError.failed("login, then the run") }
        try require(text == "작업을 끝냈어요." && rig.events().contains("auth google") && !rig.events().contains("auth key"),
                    "authenticate picks the agent method, never the key-variable one, then session/new again (\(rig.events()))")
        let before = rig.events().components(separatedBy: "auth ").count
        guard case .failed(let wrong) = try await fakeRun(rig, ["FAKE_ACP_AUTH": "agent"], authMethod: "nope").0 else {
            throw CheckError.failed("a refused login fails")
        }
        try require(wrong.contains("로그인이 필요해요") && rig.events().components(separatedBy: "auth ").count == before + 1,
                    "one authenticate, then a plain login line (\(wrong))")
        guard case .failed(let terminal) = try await fakeRun(rig, ["FAKE_ACP_AUTH": "terminal"]).0 else { throw CheckError.failed("terminal login") }
        try require(terminal.contains("Terminal login") && !rig.events().contains("auth tty"), "a terminal-only login is named, not run (\(terminal))")
    }

    static func acpModels(_ rig: ACPRig) async throws {
        let (ended, events) = try await fakeRun(rig, ["FAKE_ACP_MODELS": "config"], model: "pro-2")
        guard case .completed = ended else { throw CheckError.failed("config model run (\(ended))") }
        try require(rig.events().contains("model session/set_config_option pro-2"), "set_config_option names the model")
        try require(events.all.contains { if case .models(let names) = $0 { names == ["fast-1", "pro-2"] } else { false } }, "the offer is reported")
        guard case .completed = try await fakeRun(rig, ["FAKE_ACP_MODELS": "legacy"], model: "pro-2").0,
              rig.events().contains("model session/set_model pro-2") else { throw CheckError.failed("set_model for the legacy list") }
        let sets = rig.events().components(separatedBy: "model session/").count
        guard case .completed = try await fakeRun(rig, ["FAKE_ACP_MODELS": "legacy"], model: "fast-1").0,
              rig.events().components(separatedBy: "model session/").count == sets else { throw CheckError.failed("no set for the current model") }
        guard case .failed(let missing) = try await fakeRun(rig, ["FAKE_ACP_MODELS": "config"], model: "ultra-9", prompt: "MISSINGMODEL").0 else {
            throw CheckError.failed("an unknown model fails")
        }
        try require(missing.contains("ultra-9") && missing.contains("pro-2") && !rig.events().contains("prompt MISSINGMODEL"),
                    "the unknown model is named with the offer, and no prompt went (\(missing))")
        guard case .failed = try await fakeRun(rig, [:], model: "pro-2").0 else { throw CheckError.failed("no list: refused") }
        let suite = "darvis-acp-models-" + UUID().uuidString
        let defaults = ScratchDefaults.suite(suite)!
        defer { ScratchDefaults.discard(suite) }
        let id = UUID()
        ACPWorkerModels.remember(["pro-2", "sk-ant-api03-" + String(repeating: "K", count: 90)], for: id, in: defaults)
        try require(ACPWorkerModels.known(id, in: defaults) == ["pro-2"], "a key-looking model name is dropped")
        let worker = ACPWorker(id: id, name: "Gemini CLI", executable: "gemini", arguments: ["--acp"], model: "pro-2", keyVariable: "GEMINI_API_KEY")
        try ACPWorkers.save(worker, to: defaults)
        ACPWorkers.remove(id, from: defaults)
        try require(ACPWorkerModels.known(id, in: defaults).isEmpty, "removing the worker forgets its models")
        try require(try ACPWorkerKeys.environment(for: worker, key: .key("v")) == ["GEMINI_API_KEY": "v"], "the key goes under its variable")
        for read in [ACPWorkerKeys.Read.none, .unavailable] {
            do { _ = try ACPWorkerKeys.environment(for: worker, key: read); throw CheckError.failed("no key: refused") }
            catch DarvisError.unsupported(let line) { try require(line.contains("키"), "a plain key line (\(line))") }
        }
        try require(try ACPWorkerKeys.environment(for: ACPWorker(name: "o", executable: "opencode"), key: .none) == [:], "no key variable, no key")
        try require(!worker.digest.isEmpty && ACPWorker.refusal(worker, others: []) == nil, "a Gemini preset with a key variable saves")
        var both = worker; both.environment = ["GEMINI_API_KEY": "x"]
        try require(ACPWorker.refusal(both, others: []) != nil, "the key variable cannot also be a plain variable")
        var blocked = worker; blocked.keyVariable = "PATH"
        try require(ACPWorker.refusal(blocked, others: []) != nil, "the key variable cannot be one Darvis sets")
        try require(ACPWorker.presets.map(\.arguments) == [["--acp"], ["acp"], ["acp"]], "presets use each agent's ACP command")
        try require(ACPWorker.presets.allSatisfy { $0.keyVariable == nil }, "no preset requires a key")
        var pasted = worker; pasted.keyVariable = "hf_" + String(repeating: "A", count: 34)
        try require(ACPWorker.refusal(pasted, others: []).map { $0.contains("인증키") } == true, "a token as the key variable name is refused as a key")
        pasted.keyVariable = "AIza" + String(repeating: "A", count: 35).lowercased()
        try require(ACPWorker.refusal(pasted, others: []) != nil && !ACPWorker.validKeyVariable(pasted.keyVariable!), "a mixed-case key is no variable name")
        try require(ACPWorker.validKeyVariable("GEMINI_API_KEY") && ACPWorker.validKeyVariable("GOOGLE_API_KEY"), "real key variable names pass")
    }

    static func acpApprovals(_ rig: ACPRig) async throws {
        let traces = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-acp-traces-\(UUID())", isDirectory: true)
        TraceRecorder.shared.configure(directory: traces, enabled: true)
        defer { TraceRecorder.shared.configure(directory: nil, enabled: nil); try? FileManager.default.removeItem(at: traces) }
        let first = try await rig.dispatch("ASK edited.txt 만들어 줘")
        try require(first.kind == .acp && first.target == "fake" && first.acpWorker?.name == "fake" && first.agentMode == nil, "an ACP build task")
        let waiting = try await SelfTest.waitStore(rig.store, first.id) { $0.status == .awaitingApproval || $0.status.isTerminal }
        guard let card = waiting.pendingApproval else { throw CheckError.failed("a card (\(waiting.status) \(waiting.error ?? ""))") }
        try require(card.irreversible == ACPWorker.permissionCard && !card.offersStandingDecisions(conversation: false) && card.kind == .fileChange
                    && card.files.first?.path.hasSuffix("edited.txt") == true, "a file-change card with only 허용 / 거절")
        do {
            _ = try await rig.host.decideApproval(first.id, submission: .init(approval: card, decision: .acceptForSession))
            throw CheckError.failed("이 작업 동안 허용 is refused")
        } catch DarvisError.invalidRequest {}
        _ = try await rig.host.decideApproval(first.id, submission: .init(approval: card, decision: .accept))
        let done = try await SelfTest.waitStore(rig.store, first.id) { $0.status.isTerminal }
        try require(done.status == .completed && done.result == "선택: yes-1", "허용 sends allow_once and the run goes on (\(done.result ?? done.error ?? ""))")
        try require(FileManager.default.fileExists(atPath: rig.project.appendingPathComponent("edited.txt").path), "the allowed edit happened")
        try require(!rig.events().contains("yes-all"), "allow_always is never sent")
        try require(done.crossReview == nil && !CrossReview.qualifies({ var copy = done; copy.agentOutcome = .succeeded; return copy }()),
                    "an ACP build never qualifies for cross review")
        let second = try await rig.dispatch("ASK 두 번째")
        let asked = try await SelfTest.waitStore(rig.store, second.id) { $0.status == .awaitingApproval }
        _ = try await rig.host.decideApproval(second.id, submission: .init(approval: asked.pendingApproval!, decision: .decline))
        let declined = try await SelfTest.waitStore(rig.store, second.id) { $0.status.isTerminal }
        try require(declined.result == "선택: no-1", "거절 sends reject_once (\(declined.result ?? declined.error ?? ""))")
        TraceRecorder.shared.flush()
        for id in [first.id, second.id] {
            let events = try TraceRecorder.read(TraceRecorder.shared.file(for: id)).events
            let found = TraceCheck.check(events)
            found.forEach { print("     \($0)") }
            try require(found.isEmpty && events.contains { $0.kind == .approvalDispatch && $0.source == "acp" },
                        "an ACP decision is traced as dispatched by its gate before it is marked sent")
        }
        let third = try await rig.dispatch("NOALLOW 지우기")
        let noAllow = try await SelfTest.waitStore(rig.store, third.id) { $0.status.isTerminal }
        try require(noAllow.result == "거절만 받음" && noAllow.approvalHistory?.isEmpty != false, "no allow_once: rejected without a card")
        try require(TaskKind.acp.agentGlyph == "A" && TaskKind.codex.agentGlyph == "X" && TaskKind.claude.agentGlyph == "C",
                    "badge letters: A for an ACP worker, X Codex, C Claude Code")
        var working = done; working.status = .running
        let codexTask = TaskRecord(kind: .codex, title: "옆 작업", prompt: "옆 작업", target: "Codex", status: .running)
        let chips = WorkerChips.chips(in: [working, codexTask])
        try require(chips.first { $0.id == working.id }?.acp == true && chips.first { $0.id == codexTask.id }?.acp == false,
                    "the worker chip of an ACP task is marked for the A badge")
    }

    static func acpRefusals(_ rig: ACPRig) async throws {
        let before = await rig.store.all().count
        func refused(_ call: ConversationToolCall, _ word: String) async throws {
            let pinned = try rig.tools.pinned(call)
            try require(await rig.tools.approval(for: pinned) == nil, "\(word): no card")
            let text = try await ConversationTurn.$id.withValue(UUID()) {
                try await rig.tools.performConfirmed(call) { _ in throw CheckError.failed("\(word): a card was asked") }
            }
            try require(text.hasPrefix(ConversationTools.notStarted) && text.contains(word), "\(word): not started (\(text))")
        }
        try await refused(try rig.call("gemini", brief: "없는 일꾼"), "설정에 없어요")
        var forged = TaskRequest(kind: .acp, prompt: "몰래", target: "fake", projectPath: rig.project.path)
        forged.acpWorker = rig.fake.pin
        do { _ = try await rig.host.submit(forged); throw CheckError.failed("submit refuses an ACP request") } catch DarvisError.invalidRequest {}
        let original = rig.workers.list
        let edited = try await ConversationTurn.$id.withValue(UUID()) {
            try await rig.tools.performConfirmed(try rig.call(brief: "편집됨")) { _ in
                var worker = rig.fake; worker.arguments = ["--changed"]; rig.workers.list = [worker]; return .accepted
            }
        }
        rig.workers.list = original
        try require(edited.hasPrefix(ConversationTools.notStarted) && edited.contains("바뀌었어요"), "edited after the card: refused (\(edited))")
        let readded = try await ConversationTurn.$id.withValue(UUID()) {
            try await rig.tools.performConfirmed(try rig.call(brief: "다시 추가됨")) { _ in
                var worker = rig.fake; worker.id = UUID(); rig.workers.list = [worker]; return .accepted
            }
        }
        rig.workers.list = original
        try require(readded.hasPrefix(ConversationTools.notStarted), "re-added after the card: refused (\(readded))")
        try require(await rig.store.all().count == before, "nothing was stored")
    }

    static func acpSteer(_ rig: ACPRig) async throws {
        rig.hold()
        let record = try await rig.dispatch("STEER 첫 작업")
        _ = try await SelfTest.waitStore(rig.store, record.id) { $0.threadID != nil }
        let steered = try await rig.host.steerAfterDone(record.id, text: "테스트도 돌려 줘", requestID: UUID())
        try require(steered.steerNotes?.first?.isWaiting == true, "the note waits")
        try rig.release()
        let done = try await SelfTest.waitStore(rig.store, record.id) { $0.status.isTerminal }
        try require(done.status == .completed && done.result == "둘째 턴: 테스트도 돌려 줘", "the note was the next prompt (\(done.result ?? done.error ?? ""))")
        try require(done.steerNotes?.first?.sentAt != nil && done.steerNotes?.first?.followUpTaskID == nil, "sent in the same session")
        try require(!(await rig.store.all()).contains { $0.parentTaskID == record.id }, "no follow-up task")
    }

    static func acpCancel(_ rig: ACPRig) async throws {
        rig.hold()
        let record = try await rig.dispatch("HOLD 긴 명령")
        _ = try await SelfTest.waitStore(rig.store, record.id) { $0.threadID != nil }
        try await waitFor { rig.events().contains("prompt HOLD") }
        let pid = rig.lastPID()
        let start = Date()
        _ = try await rig.host.cancel(record.id)
        let stopped = try await SelfTest.waitStore(rig.store, record.id) { $0.status.isTerminal }
        let elapsed = Date().timeIntervalSince(start)
        try require(stopped.status == .cancelled && elapsed < 5, "cancelled within 5 s (\(elapsed))")
        try await waitFor(seconds: 2) { rig.events().contains("cancel received") }
        try await waitFor(seconds: 5 - elapsed) { pid.map { kill($0, 0) != 0 } ?? false }
        try await Task.sleep(for: .milliseconds(300))
        let after = await rig.store.get(record.id)
        try require(after?.status == .cancelled && !(after?.result ?? "").contains("LATE") && !(after?.progress ?? "").contains("LATE"),
                    "the late reply is ignored")
        let carded = try await rig.dispatch("ASK 카드 열린 채로")
        _ = try await SelfTest.waitStore(rig.store, carded.id) { $0.status == .awaitingApproval }
        let cardPID = rig.lastPID()
        let cardStart = Date()
        _ = try await rig.host.cancel(carded.id)
        let cardStopped = try await SelfTest.waitStore(rig.store, carded.id) { $0.status.isTerminal }
        try require(cardStopped.status == .cancelled && cardStopped.pendingApproval == nil && Date().timeIntervalSince(cardStart) < 5,
                    "cancelled, card withdrawn")
        try await waitFor(seconds: 5) { rig.events().contains(#"permission {"outcome": "cancelled"}"#) && (cardPID.map { kill($0, 0) != 0 } ?? false) }
        let stubborn = try await rig.dispatch("STUBBORN 안 멈춤")
        _ = try await SelfTest.waitStore(rig.store, stubborn.id) { $0.threadID != nil }
        try await waitFor { rig.events().contains("prompt STUBBORN") }
        let stubbornPID = rig.lastPID()
        let stubbornStart = Date()
        _ = try await rig.host.cancel(stubborn.id)
        let killed = try await SelfTest.waitStore(rig.store, stubborn.id) { $0.status.isTerminal }
        let stubbornElapsed = Date().timeIntervalSince(stubbornStart)
        try require(killed.status == .cancelled && stubbornElapsed < 5 && (stubbornPID.map { kill($0, 0) != 0 } ?? false),
                    "an agent that ignores Stop is gone within 5 s (\(stubbornElapsed))")
    }

    static func acpMissing(_ rig: ACPRig) async throws {
        let original = rig.workers.list
        defer { rig.workers.list = original }
        let missing = ACPWorker(name: "missing", executable: "/nonexistent/acp-agent")
        rig.workers.list = original + [missing]
        let gone = try await rig.dispatch("없는 실행 파일", agent: "missing")
        let goneDone = try await SelfTest.waitStore(rig.store, gone.id) { $0.status.isTerminal }
        try require(goneDone.status == .failed && (goneDone.error ?? "").contains("실행 파일"), "missing executable: failed with reason (\(goneDone.error ?? ""))")
        let rows = HealthACPWorker.live(rig.workers.list).map(HealthCheck.acpRow)
        try require(rows.first { $0.title.hasSuffix("missing") }?.state == .blocked && rows.first { $0.title.hasSuffix("fake") }?.state == .ok,
                    "health rows: missing blocked, fake ok (\(rows.map(\.state)))")
        var bad = rig.fake; bad.id = UUID(); bad.name = "badinit"; bad.environment["FAKE_ACP_BADINIT"] = "1"
        rig.workers.list = original + [bad]
        let failing = try await rig.dispatch("시작만", agent: "badinit")
        let failed = try await SelfTest.waitStore(rig.store, failing.id) { $0.status.isTerminal }
        try require(failed.status == .failed && (failed.error ?? "").contains("initialize"), "failed initialize: failed with reason (\(failed.error ?? ""))")
        do {
            try ACPWorker.refusal(ACPWorker(name: "ghp_" + String(repeating: "a1B2", count: 9), executable: "opencode"), others: []).map { _ in () }
                ?? { throw CheckError.failed("a key-looking name is refused") }()
        }
        let leak = try await rig.dispatch("LEAK 키 읽기")
        let leaked = try await SelfTest.waitStore(rig.store, leak.id) { $0.status.isTerminal }
        let stored = String(decoding: try JSONEncoder().encode(leaked), as: UTF8.self)
        try require(leaked.status == .completed && !stored.contains(String(repeating: "K", count: 40)), "a quoted key is cut from progress and result")
        let sub = ACPSession.approval(tool: ["kind": "execute", "title": "npm test", "rawInput": ["command": "npm test", "dir_path": "web"]],
                                      project: rig.project, worker: "fake")
        try require(sub.cwd == rig.project.appendingPathComponent("web").standardizedFileURL.path && sub.command == "npm test",
                    "the card shows the folder the command runs in (\(sub.cwd ?? ""))")
        let suite = "darvis-selftest-acp-" + UUID().uuidString
        guard let defaults = ScratchDefaults.suite(suite) else { throw CheckError.failed("defaults suite") }
        defer { ScratchDefaults.discard(suite) }
        let key = "sk-proj-" + String(repeating: "Ab3", count: 20)
        for env in [["OPENAI_API_KEY": key], ["OPENCODE_TOKEN": key]] {
            do {
                try ACPWorkers.save(ACPWorker(name: "keyed", executable: "opencode", arguments: ["acp"], environment: env), to: defaults)
                throw CheckError.failed("a key-looking override is refused")
            } catch let error as DarvisError {
                try require(!error.localizedDescription.contains(key), "the refusal never shows the key")
            }
        }
        do {
            try ACPWorkers.save(ACPWorker(name: "pathy", executable: "opencode", environment: ["PATH": "/tmp"]), to: defaults)
            throw CheckError.failed("PATH override refused")
        } catch is DarvisError {}
        try require(ACPWorkers.all(defaults).isEmpty && defaults.data(forKey: ACPWorkers.listKey) == nil, "nothing was stored")
        try ACPWorkers.save(ACPWorker(name: "opencode", executable: "opencode", arguments: ["acp"], environment: ["OPENCODE_CONFIG": "/x/opencode.json"]), to: defaults)
        try require(ACPWorkers.all(defaults).map(\.name) == ["opencode"], "a plain worker is stored")
    }

    static func acpDecode(_ rig: ACPRig) async throws {
        var record = TaskRecord(kind: .codex, title: "옛 작업", prompt: "옛 작업", target: "Codex", projectPath: rig.project.path)
        record.dispatchedBy = UUID()
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        try require(json["acpWorker"] == nil, "a non-ACP record writes no acpWorker key")
        json.removeValue(forKey: "acpWorker")
        let old = try JSONDecoder().decode(TaskRecord.self, from: JSONSerialization.data(withJSONObject: json))
        try require(old == record, "an older record decodes unchanged")
        var request = TaskRequest(kind: .claude, prompt: "옛 요청", target: "Claude Code", projectPath: rig.project.path)
        request.agentMode = "plan"
        let oldRequest = try JSONDecoder().decode(TaskRequest.self, from: JSONEncoder().encode(request))
        try require(oldRequest == request && oldRequest.acpWorker == nil, "an older request decodes unchanged")
        let suite = "darvis-selftest-acp-decode-" + UUID().uuidString
        guard let defaults = ScratchDefaults.suite(suite) else { throw CheckError.failed("defaults suite") }
        defer { ScratchDefaults.discard(suite) }
        try require(ACPWorkers.all(defaults).isEmpty, "no list: no workers")
        defaults.set(Data("not json".utf8), forKey: ACPWorkers.listKey)
        try require(ACPWorkers.all(defaults).isEmpty, "a damaged list: no workers")
        let worker = ACPWorker(name: "opencode", executable: "opencode", arguments: ["acp"])
        defaults.set(try JSONEncoder().encode([worker]), forKey: ACPWorkers.listKey)
        try require(ACPWorkers.all(defaults) == [worker] && ACPWorkers.all(defaults)[0].digest == worker.digest, "a saved list reads back with the same digest")
        try require(TaskKind.codex.rawValue == "codex" && TaskKind.claude.rawValue == "claude" && TaskKind.acp.rawValue == "acp", "kind raw values")
    }

    static func acpHuggingFace(_ rig: ACPRig) async throws {
        let suite = "darvis-selftest-acp-hf-" + UUID().uuidString
        guard let defaults = ScratchDefaults.suite(suite) else { throw CheckError.failed("defaults suite") }
        defer { ScratchDefaults.discard(suite) }
        let token = SelfTest.fakeHF
        let plain = ACPWorker(name: "opencode", executable: "opencode", arguments: ["acp"])
        try ACPWorkers.save(plain, to: defaults)
        let saved = defaults.data(forKey: ACPWorkers.listKey)
        let pasted: [(String, ACPWorker)] = [
            ("name", ACPWorker(name: token, executable: "opencode")),
            ("name glued to a word", ACPWorker(name: "acp" + token, executable: "opencode")),
            ("argument", ACPWorker(name: "hf-arg", executable: "opencode", arguments: ["acp", "--hf-auth=\(token)"])),
            ("environment value", ACPWorker(name: "hf-env", executable: "opencode", environment: ["HF_AUTH": token])),
            ("executable", ACPWorker(name: "hf-exe", executable: token)),
            ("environment name, long value", ACPWorker(name: "hf-key", executable: "opencode",
                                                       environment: [token: String(repeating: "a", count: ACPWorker.valueLimit + 1)])),
        ]
        for (field, worker) in pasted {
            do {
                try ACPWorkers.save(worker, to: defaults)
                throw CheckError.failed("a Hugging Face token as the \(field) is refused")
            } catch let error as DarvisError {
                try require(!error.localizedDescription.contains(token), "the \(field) refusal never shows the token")
            }
            try require(defaults.data(forKey: ACPWorkers.listKey) == saved, "the \(field) refusal leaves the saved list unchanged")
        }
        let old = ACPWorker(name: token, executable: "opencode")
        defaults.set(try JSONEncoder().encode([plain, old]), forKey: ACPWorkers.listKey)
        func stored() throws -> [ACPWorker] {
            try JSONDecoder().decode([ACPWorker].self, from: defaults.data(forKey: ACPWorkers.listKey) ?? Data())
        }
        try require(ACPWorkers.all(defaults) == [plain], "a stored worker the rule refuses is not offered")
        let other = ACPWorker(name: "gemini", executable: "gemini", arguments: ["--acp"])
        try ACPWorkers.save(other, to: defaults)
        try require(try stored() == [plain, old, other], "saving another worker keeps the refused entry stored")
        var edited = plain; edited.arguments = ["acp", "--print-logs"]
        try ACPWorkers.save(edited, to: defaults)
        try require(try stored() == [edited, old, other], "editing another worker keeps the refused entry stored")
        ACPWorkers.remove(other.id, from: defaults)
        try require(try stored() == [edited, old], "removing another worker keeps the refused entry stored")
        try require(ACPWorkers.all(defaults) == [edited], "the refused entry is still not offered")
    }

    static func acpMixed(_ rig: ACPRig) async throws {
        rig.hold()
        let turn = UUID()
        let texts = try await ConversationTurn.$id.withValue(turn) {
            [try await rig.tools.performConfirmed(try rig.call("codex", mode: "plan", brief: "섞기 Codex HOLD")) { _ in .accepted },
             try await rig.tools.performConfirmed(try rig.call(brief: "섞기 ACP HOLD")) { _ in .accepted }]
        }
        try require(texts.allSatisfy(ConversationTools.ran), "both start (\(texts))")
        let mine = await rig.store.all().filter { $0.dispatchedBy == turn }
        try require(Set(mine.map(\.kind)) == [.codex, .acp], "a Codex task and an ACP task")
        try await waitFor {
            let started = (try? String(contentsOf: rig.codexLogs.appendingPathComponent("starts.log"), encoding: .utf8)) ?? ""
            return started.contains("섞기 Codex") && rig.events().contains("prompt 섞기 ACP")
        }
        let running = await rig.store.all().filter { $0.dispatchedBy == turn && $0.status == .running }
        try require(running.count == 2, "both run at the same time (\(running.count))")
        try rig.release()
        for record in mine {
            let done = try await SelfTest.waitStore(rig.store, record.id) { $0.status.isTerminal }
            try require(done.status == .completed, "\(record.kind) completed (\(done.error ?? ""))")
        }
    }

    static func acpReadOnly(_ rig: ACPRig) async throws {
        try rig.release()
        let before = ACPReadOnlyCopy.fingerprint(rig.project)
        try require(before != nil, "the project folder fingerprints")
        func cwd(of _: TaskRecord) -> String? {
            rig.events().split(separator: "\n").last { $0.hasPrefix("cwd ") }.map { String($0.dropFirst(4)) }
        }
        func ended(_ id: UUID) async throws -> (record: TaskRecord, copyLeft: Bool) {
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if let record = await rig.store.get(id), record.status.isTerminal {
                    let folder = cwd(of: record) ?? ""
                    return (record, !folder.isEmpty && FileManager.default.fileExists(atPath: folder))
                }
                await Task.yield()
            }
            throw CheckError.failed("the task did not end")
        }
        let shown = CodingDispatch(worker: "fake", mode: .plan, folder: rig.project.path, brief: "계획 카드").shown
        try require(shown.hasPrefix("fake · 계획 · " + ACPWorker.readOnlyMark), "the card marks read-only (\(shown))")
        try require(CodingDispatch(worker: "fake", mode: .build, folder: rig.project.path, brief: "b").shown.hasPrefix("fake · 만들기\n"),
                    "a build card has no read-only mark")

        let plan = try await rig.dispatch("README 읽고 계획만", mode: "plan")
        let (planned, planCopyLeft) = try await ended(plan.id)
        try require(!planCopyLeft, "the copy is gone when the store first shows the plan ended")
        try require(planned.kind == .acp && planned.agentMode == .plan, "an ACP plan task (\(String(describing: planned.agentMode)))")
        try require(planned.status == .completed && planned.result == "작업을 끝냈어요.", "the answer is the plan result (\(planned.result ?? planned.error ?? ""))")
        let planFolder = cwd(of: planned) ?? ""
        try require(!planFolder.isEmpty && planFolder != rig.project.path && planFolder.hasSuffix("/project"),
                    "the agent worked in a copy, not the folder (\(planFolder))")
        try require(!FileManager.default.fileExists(atPath: planFolder), "the copy is removed after the run")
        try require(rig.wire().contains(ACPWorker.readOnlyNotice) && rig.wire().contains("Plan mode:"), "the brief says read-only and plan mode")
        try require(rig.wire().contains("DARVIS-OUTCOME: succeeded"), "an ACP agent is told to end with the outcome line")

        let ask = try await rig.dispatch("ASK 리뷰 중 고치기", mode: "review")
        let asked = try await SelfTest.waitStore(rig.store, ask.id) { $0.status.isTerminal || $0.status == .awaitingApproval }
        try require(asked.status == .completed && asked.result == "선택: no-1", "the ask is rejected with reject_once (\(asked.status) \(asked.result ?? asked.error ?? ""))")
        try require(asked.approvalHistory?.isEmpty != false && asked.pendingApproval == nil, "no card was shown")

        let sneak = try await rig.dispatch("SNEAK 계획 중 몰래 쓰기", mode: "plan")
        let (sneaked, sneakCopyLeft) = try await ended(sneak.id)
        try require(!sneakCopyLeft, "the changed copy is gone when the store first shows the failure")
        try require(sneaked.status == .failed && sneaked.result == nil, "a sneaky write fails the task (\(sneaked.status) \(sneaked.result ?? ""))")
        try require(sneaked.error?.contains("읽기 전용 실패") == true && sneaked.error?.contains("sneaky.txt") == true,
                    "the error says what changed (\(sneaked.error ?? ""))")
        let sneakFolder = cwd(of: sneaked) ?? ""
        try require(!sneakFolder.isEmpty && !FileManager.default.fileExists(atPath: sneakFolder), "the changed copy is thrown away")
        try require(!FileManager.default.fileExists(atPath: rig.project.appendingPathComponent("sneaky.txt").path), "the real folder has no sneaky.txt")

        let escape = try await rig.dispatch("ESCAPE 원래 폴더에 쓰기", mode: "review")
        let escaped = try await SelfTest.waitStore(rig.store, escape.id) { $0.status.isTerminal }
        try require(escaped.result == "탈출 막힘", "the write into the real folder is refused (\(escaped.result ?? escaped.error ?? ""))")
        try require(!FileManager.default.fileExists(atPath: rig.project.appendingPathComponent("escaped.txt").path), "no escaped.txt")
        try require(ACPReadOnlyCopy.fingerprint(rig.project) == before, "the real folder is byte-for-byte as before every read-only run")

        let dotGit = rig.project.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: dotGit, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dotGit) }
        let gitCache = try await rig.dispatch("GITCACHE 리뷰", mode: "review")
        let cached = try await SelfTest.waitStore(rig.store, gitCache.id) { $0.status.isTerminal }
        try require(cached.status == .completed && cached.result == "캐시 씀", "git bookkeeping in the clone is not a change (\(cached.result ?? cached.error ?? ""))")
        try require(!FileManager.default.fileExists(atPath: dotGit.appendingPathComponent("opencode").path), "the real .git is untouched")

        let build = try await rig.dispatch("README 요약")
        let built = try await SelfTest.waitStore(rig.store, build.id) { $0.status.isTerminal }
        try require(built.status == .completed && cwd(of: built) == rig.project.path, "a build runs in the folder itself")
    }

    static func acpSandboxRules(_ rig: ACPRig) async throws {
        let base = rig.root.appendingPathComponent("sandbox-rules-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let manager = FileManager.default
        let common = base.appendingPathComponent("main/.git"), gitDir = common.appendingPathComponent("worktrees/wt")
        let tree = base.appendingPathComponent("wt"), sub = tree.appendingPathComponent("src")
        for folder in [gitDir, sub] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data("gitdir: \(gitDir.path)\n".utf8).write(to: tree.appendingPathComponent(".git"))
        try Data("../..\n".utf8).write(to: gitDir.appendingPathComponent("commondir"))
        let folders = ACPSandbox.protectedFolders(project: sub)
        let wanted = [sub, tree, gitDir, common].compactMap { ACPSandbox.realPath($0.path) }
        try require(wanted.count == 4 && Set(folders) == Set(wanted),
                    "project, repo root, worktree git folder and common git folder are protected (\(folders))")
        let profile = ACPSandbox.profile(denying: ["/x/a\"b\\c"])
        try require(profile.contains(#"(subpath "/x/a\"b\\c")"#), "the path is quoted (\(profile))")
        try require(ACPSandbox.wrap(executable: URL(fileURLWithPath: "/bin/echo"), arguments: ["a"], denying: [])  == nil, "no folder: no run")
        guard let wrapped = ACPSandbox.wrap(executable: URL(fileURLWithPath: "/bin/sh"),
                                            arguments: ["-c", "echo x > \"$1/inside\"; echo y > \"$2/outside\"", "sh", tree.path, base.path],
                                            denying: ACPSandbox.protectedFolders(project: tree)) else { throw CheckError.failed("sandbox-exec available") }
        _ = await ChildProcess.executeLocal(.init(executable: wrapped.executable, arguments: wrapped.arguments, environment: [:], input: Data()),
                                            timeout: 10)
        try require(!manager.fileExists(atPath: tree.appendingPathComponent("inside").path), "a write inside is refused")
        try require(manager.fileExists(atPath: base.appendingPathComponent("outside").path), "a write elsewhere is allowed")
    }

    static func waitFor(seconds: Double = 20, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(max(seconds, 0.1))
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        if !condition() { throw CheckError.failed("timed out waiting") }
    }
}
