import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

private actor ContinueLine {
    var dropped = false
    func dropsReply(_ bytes: Data) -> Bool {
        guard !dropped, String(decoding: bytes, as: UTF8.self).contains("continueRun") else { return false }
        dropped = true
        return true
    }
}

extension SelfTest {
    @MainActor static func continueRunCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-continue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await continueCodexCheck(root: root.appendingPathComponent("codex"))
        try await continueClaudeCheck(root: root.appendingPathComponent("claude"))
        print("DARVIS_CONTINUE_RUN_OK")
    }

    static func fixtureRequests(_ directory: URL) throws -> [[String: Any]] {
        let log = (try? String(contentsOf: directory.appendingPathComponent("requests.jsonl"), encoding: .utf8)) ?? ""
        return try log.split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
    }

    static func turnStarts(_ directory: URL) throws -> [String] {
        try fixtureRequests(directory).filter { $0["method"] as? String == "turn/start" }.compactMap {
            (($0["params"] as? [String: Any])?["input"] as? [[String: Any]])?.first?["text"] as? String
        }
    }

    static func fallenCodex(_ directory: URL, status: TaskStatus = .unknown, question: String? = nil,
                            prompt: String = "ORIGINAL_MUST_NOT_REPLAY", limitReset: Date? = nil) async throws -> (TaskStore, UUID) {
        let initial = try TaskStore(directory: directory)
        let task = try await initial.submit(.init(kind: .codex, prompt: prompt, projectPath: directory.path))
        _ = try await initial.update(task.id, generation: 0, status: .running, result: "Partial text", threadID: recoveryThread, turnID: "saved-turn")
        if let question {
            try await initial.awaitInput(task.id, generation: 0, input: .init(questions: [.init(id: "q", header: "기기", question: question, options: [], allowsFreeText: true)], isBlocking: true))
        }
        if let limitReset {
            _ = try await initial.finishExecution(task.id, generation: 0, status: .unknown, error: UsageLimitStop.line(.codex, resetsAt: limitReset),
                                                  usageLimitResetAt: limitReset)
        } else if status != .unknown { _ = try await initial.update(task.id, generation: 0, status: status, error: "끊김") }
        try Data().write(to: directory.appendingPathComponent("live"))
        return (try TaskStore(directory: directory), task.id)
    }

    private static func continueCodexCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("codex-recovery-fixture")
        try Data(recoveryFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

        let asked = root.appendingPathComponent("interrupted+question")
        let (store, id) = try await fallenCodex(asked, question: "기기는?")
        let restarted = await store.get(id)
        try require(restarted?.status == .unknown && restarted?.canContinue == true && restarted?.canFollowUp == false
                    && ContinueRun.restartQuestion(in: restarted?.progress ?? "") == "기기는?",
                    "after a restart the run can be continued, its question in sight, and a plain follow-up still waits on the check")
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [asked], approvalDirectory: asked, keepGoing: false)
        let requestID = UUID()
        async let first = host.continueRun(id, answer: "Mac", requestID: requestID)
        async let second = host.continueRun(id, answer: "Mac", requestID: requestID)
        let (a, b) = try await (first, second)
        try require(a.id == b.id && a.id != id && a.parentTaskID == id, "a double tap gives one follow-up on the fallen run")
        let child = try await inputRecord(store, id: a.id) { $0.status.isTerminal }
        let parent = await store.get(id)
        try require(child.status == .completed && child.threadID == recoveryThread, "the continuation ran on the same thread: \(child.status) \(child.error ?? "")")
        try require(parent?.status == .cancelled && parent?.recoveryCheckedAt != nil, "the saved record was checked before anything was sent")
        let replay = try await (host as any DarvisClient).continueRun(id, answer: "Mac", requestID: requestID)
        try require(replay.id == a.id, "a retry after the answer was lost gives the same follow-up")
        let starts = try turnStarts(asked)
        try require(starts.count == 1 && starts[0].contains("기기는?") && starts[0].contains("내 답: Mac") && starts[0].contains(ContinueRun.note),
                    "one turn carries the question, the answer and the note: \(starts)")
        let methods = try fixtureRequests(asked).compactMap { $0["method"] as? String }
        let checked = try fixtureRequests(asked).firstIndex { ($0["params"] as? [String: Any])?["limit"] as? Int == 20 } ?? .max
        let idle = try fixtureRequests(asked).firstIndex { ($0["params"] as? [String: Any])?["limit"] as? Int == 1 } ?? .max
        let resumed = methods.firstIndex(of: "thread/resume") ?? -1
        try require(checked < idle && idle < resumed, "order: saved-record check, idle check of the thread, then resume: \(methods)")
        try require(!(try String(contentsOf: asked.appendingPathComponent("requests.jsonl"), encoding: .utf8)).contains("ORIGINAL_MUST_NOT_REPLAY"),
                    "the original instruction is never sent again")
        print("PASS: Codex restart with an open question → check, then the answer once on the same thread")

        let running = root.appendingPathComponent("inProgress+restart")
        let (runningStore, runningID) = try await fallenCodex(running, question: "폴더는?")
        let runningHost = HostClient(store: runningStore, codexExecutable: script, allowedProjects: [running], approvalDirectory: running, keepGoing: false)
        try await expectInputRejection { _ = try await runningHost.continueRun(runningID, answer: nil, requestID: UUID()) }
        try await expectInputRejection { _ = try await runningHost.continueRun(runningID, answer: nil, requestID: UUID()) }
        let stillUnknown = await runningStore.get(runningID)
        try require(stillUnknown?.status == .unknown && (try turnStarts(running)).isEmpty
                    && !(try fixtureRequests(running)).contains { $0["method"] as? String == "thread/resume" },
                    "a turn that may still run never gets another")
        try require(ContinueRun.restartQuestion(in: stillUnknown?.progress ?? "") == "폴더는?",
                    "two checks that both leave the run unknown keep the open question: \(stillUnknown?.progress ?? "")")
        print("PASS: Codex run whose end cannot be read → refused, no resume")

        let failed = root.appendingPathComponent("failed+live")
        let (failedStore, failedID) = try await fallenCodex(failed, status: .failed)
        try require(await failedStore.get(failedID)?.canContinue == true, "a live failure can be continued without a restart")
        let failedHost = HostClient(store: failedStore, codexExecutable: script, allowedProjects: [failed], approvalDirectory: failed, keepGoing: false)
        let stopped = await failedStore.get(failedID)
        try require(stopped?.canFollowUp == false, "a run that fell unchecked takes no automatic follow-up")
        try await expectInputRejection { _ = try await failedHost.followUp(failedID, text: "AUTOMATIC_FOLLOW_UP", requestID: UUID()) }
        let automatic = await failedStore.all().filter { $0.parentTaskID == failedID }
        try require(automatic.isEmpty && (try turnStarts(failed)).isEmpty, "the refused automatic follow-up stored and sent nothing")
        let next = try await failedHost.continueRun(failedID, answer: nil, requestID: UUID())
        let done = try await inputRecord(failedStore, id: next.id) { $0.status.isTerminal }
        try require(done.status == .completed && (try turnStarts(failed)) == [ContinueRun.note], "the failed run went on once with the note")

        let busy = root.appendingPathComponent("inProgress+live")
        let (busyStore, busyID) = try await fallenCodex(busy, status: .failed)
        let busyHost = HostClient(store: busyStore, codexExecutable: script, allowedProjects: [busy], approvalDirectory: busy, keepGoing: false)
        try await expectInputRejection { _ = try await busyHost.continueRun(busyID, answer: nil, requestID: UUID()) }
        let kept = await busyStore.get(busyID), busyChildren = await busyStore.all().filter { $0.parentTaskID == busyID }
        try require(kept?.canContinue == true && busyChildren.isEmpty
                    && (try turnStarts(busy)).isEmpty && !(try fixtureRequests(busy)).contains { $0["method"] as? String == "thread/resume" },
                    "a thread still busy takes no second turn and the fallen card stays continuable")
        print("PASS: Codex live failure → continues once; a still-busy thread is never joined")

        let routine = root.appendingPathComponent("failed+routine")
        let (routineStore, routineID) = try await fallenCodex(routine, status: .failed,
                                                              prompt: RoutineExecutor.promptPrefix + "점검] ORIGINAL_MUST_NOT_REPLAY")
        let routineHost = HostClient(store: routineStore, codexExecutable: script, allowedProjects: [routine], approvalDirectory: routine, keepGoing: false)
        let routineNext = try await routineHost.continueRun(routineID, answer: nil, requestID: UUID())
        try require(await routineHost.asksEveryApproval(routineNext.id), "a routine's continuation asks every approval live")
        _ = try await inputRecord(routineStore, id: routineNext.id) { $0.status.isTerminal }
        try require(!(await failedHost.asksEveryApproval(next.id)), "a plain run's continuation keeps the standing rules")
        print("PASS: a routine's continuation keeps its approval restriction")
    }

    @MainActor private static func continueClaudeCheck(root: URL) async throws {
        let project = root.appendingPathComponent("project"), home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("fixture.py")
        try Data(claudeFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let storeDirectory = root.appendingPathComponent("store")
        let lost = UUID().uuidString.lowercased(), broken = UUID().uuidString.lowercased()
        let initial = try TaskStore(directory: storeDirectory)
        let unknown = try await initial.submit(claudeRequest("fell at restart", project: project))
        _ = try await initial.update(unknown.id, generation: 0, status: .running, threadID: lost)
        let failed = try await initial.submit(claudeRequest("fell live", project: project))
        _ = try await initial.update(failed.id, generation: 0, status: .failed, error: "끊김", threadID: broken)
        let store = try TaskStore(directory: storeDirectory)
        let reopened = await store.get(unknown.id)
        try require(reopened?.status == .unknown && reopened?.canContinue == true && reopened?.canFollowUp == false,
                    "a Claude run the restart left unknown can be continued by 이어 하기 only, never by an automatic follow-up")
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [project], claudeExecutable: script,
                              approvalDirectory: storeDirectory, keepGoing: false)
        await host.setClaudeHome(home)
        func claudeLines() throws -> [[String: Any]] {
            let text = (try? String(contentsOf: project.appendingPathComponent("requests.jsonl"), encoding: .utf8)) ?? ""
            return try text.split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        }

        try await expectInputRejection { _ = try await host.continueRun(unknown.id, answer: nil, requestID: UUID()) }
        try require(try claudeLines().isEmpty, "a missing Claude session starts nothing")
        for session in [lost, broken] {
            let folder = home.appendingPathComponent(".claude/projects/-fixture", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}\n".utf8).write(to: folder.appendingPathComponent("\(session).jsonl"))
        }

        let handoff = storeDirectory.appendingPathComponent("terminal-handoff", isDirectory: true)
        try FileManager.default.createDirectory(at: handoff, withIntermediateDirectories: true)
        let hold = handoff.appendingPathComponent("\(lost).run.selftest")
        try Data("\(getpid())\n".utf8).write(to: hold)
        try await expectInputRejection { _ = try await host.continueRun(unknown.id, answer: nil, requestID: UUID()) }
        let heldChildren = await store.all().filter { $0.parentTaskID == unknown.id }
        let heldParent = await store.get(unknown.id)
        try require(heldChildren.isEmpty && heldParent?.canContinue == true && (try claudeLines()).isEmpty,
                    "a session held in Terminal stores and starts nothing; the card stays continuable")
        try FileManager.default.removeItem(at: hold)

        let line = ContinueLine()
        let endpoint = try PairingEndpoint(host: "localhost", port: 1, name: "test", identity: UUID(), secret: Data(repeating: 0, count: 32))
        let phone = RemoteClient(endpoint: endpoint, transport: { bytes, _ in
            let reply = try await HostRPC.handle(bytes, client: host)
            if await line.dropsReply(bytes) { throw DarvisError.transport("Mac과의 연결을 확인하지 못했어요.") }
            return reply
        })
        let model = DarvisViewModel()
        model.configure(client: phone, label: "test")
        for _ in 0..<300 where !(model.supportsContinueRun && model.tasks.contains { $0.id == unknown.id }) {
            try await Task.sleep(for: .milliseconds(10)); model.refresh()
        }
        guard let shown = model.tasks.first(where: { $0.id == unknown.id }), model.offersContinue(shown) else {
            throw CheckError.failed("the card offers 이어 하기 on the fallen Claude run")
        }
        try require(model.followUpUnavailableReason(unknown.id) == "작업 카드에서 이어 하기", "the composer points at the card, no ‘새 대화’ advice")
        model.continueRun(task: shown)
        model.continueRun(task: shown)
        for _ in 0..<300 where model.continuingTaskID != nil { try await Task.sleep(for: .milliseconds(10)) }
        try require(model.errorMessage != nil, "the lost reply shows as an error")
        model.continueRun(task: shown)
        for _ in 0..<300 where model.continuingTaskID != nil { try await Task.sleep(for: .milliseconds(10)) }
        let children = await store.all().filter { $0.parentTaskID == unknown.id }
        try require(children.count == 1, "one follow-up for two taps and a retry: \(children.count)")
        let resumed = try await inputRecord(store, id: children[0].id) { $0.status.isTerminal }
        try require(resumed.status == .completed && resumed.threadID == lost, "the continuation resumed the same Claude session: \(resumed.status) \(resumed.error ?? "")")
        let sent = try claudeLines()
        let args = sent.first?["args"] as? [String] ?? []
        try require(sent.count == 1 && sent[0]["prompt"] as? String == ContinueRun.note
                    && args.firstIndex(of: "--resume").map { args[$0 + 1] == lost } == true && !args.contains("--session-id"),
                    "one Claude process, `--resume <same session>`, the note as its prompt")

        let next = try await host.continueRun(failed.id, answer: nil, requestID: UUID())
        let done = try await inputRecord(store, id: next.id) { $0.status.isTerminal }
        let second = try claudeLines().last?["args"] as? [String] ?? []
        try require(done.status == .completed && done.threadID == broken && second.firstIndex(of: "--resume").map { second[$0 + 1] == broken } == true,
                    "a failed Claude run resumes its own session")
        try await expectInputRejection { _ = try await host.continueRun(unknown.id, answer: nil, requestID: UUID()) }
        print("PASS: Claude unknown/failed → resumes the same session once; missing session refused; a continued run is not continued again")
        try await unsentContinueCheck(root: root, script: script, home: home, project: project)
    }

    private static func unsentContinueCheck(root: URL, script: URL, home: URL, project: URL) async throws {
        let directory = root.appendingPathComponent("killed-store")
        let session = UUID().uuidString.lowercased()
        let folder = home.appendingPathComponent(".claude/projects/-fixture", isDirectory: true)
        try Data("{}\n".utf8).write(to: folder.appendingPathComponent("\(session).jsonl"))
        let first = try TaskStore(directory: directory)
        let fell = try await first.submit(claudeRequest("fell before kill", project: project))
        _ = try await first.update(fell.id, generation: 0, status: .failed, error: "끊김", threadID: session)
        var request = TaskRequest(kind: .claude, prompt: ContinueRun.note, target: CodingAgent.claude.title, projectPath: project.path, parentTaskID: fell.id)
        request.requestID = UUID()
        let stored = try await first.submit(request, continuingFall: true)
        try require(stored.status == .queued && stored.threadID == session, "the continue is stored with its session in the same write")
        let reopened = try TaskStore(directory: directory)
        let after = await reopened.get(stored.id)
        try require(after?.status == .cancelled && after?.threadID == session && after?.canContinue == true,
                    "after the kill the unsent continue ends stopped with its session and can be continued: \(after?.status.rawValue ?? "missing")")
        let host = HostClient(store: reopened, codexExecutable: nil, allowedProjects: [project], claudeExecutable: script,
                              approvalDirectory: directory, keepGoing: false)
        await host.setClaudeHome(home)
        let before = (try? String(contentsOf: project.appendingPathComponent("requests.jsonl"), encoding: .utf8))?.components(separatedBy: session).count ?? 1
        let retried = try await host.continueRun(stored.id, answer: nil, requestID: UUID())
        let done = try await inputRecord(reopened, id: retried.id) { $0.status.isTerminal }
        let sends = ((try? String(contentsOf: project.appendingPathComponent("requests.jsonl"), encoding: .utf8))?.components(separatedBy: session).count ?? 1) - before
        try require(done.status == .completed && done.threadID == session && sends == 1,
                    "one continue on the same session after the restart: \(done.status) sends \(sends)")
        print("PASS: killed between store and start → one continue on the same session after restart")
    }
}
