import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func keepGoingCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-keep-going-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let codex = root.appendingPathComponent("codex-fixture"), claude = root.appendingPathComponent("claude-fixture")
        try Data(keepGoingCodexFixture.utf8).write(to: codex)
        try Data(keepGoingClaudeFixture.utf8).write(to: claude)
        for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        try await ApprovalRules(directory: root).addManual(kind: .command, command: "git push", folder: project)
        let storeDirectory = root.appendingPathComponent("store")
        let store = try TaskStore(directory: storeDirectory)
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude, approvalDirectory: root)
        try keepGoingTable()
        try keepGoingCardTable()

        let k1 = try await host.submit(.init(kind: .codex, prompt: "OPEN-PLAN 리팩터 3단계", projectPath: project.path))
        let k1Chain = try await keepGoingChain(store, root: k1.id, length: 3)
        let k1Notes = k1Chain.dropFirst().map(\.prompt)
        try require(k1Notes.count == 2 && k1Notes.allSatisfy { $0 == KeepGoing.note }, "K1 two continue notes, each the fixed text")
        try require(k1Chain.allSatisfy { $0.status == .completed && $0.threadID == k1Chain[0].threadID }, "K1 every note ran on the same thread")
        try require(try keepGoingCalls(project, "thread/resume").count == 2, "K1 each note resumed the thread")
        let k1Last = k1Chain[2]
        try require(k1Last.keepGoing?.stopped == .capReached && k1Last.progress == KeepGoing.Reason.capReached.shownLine
                    && KeepGoing.Reason.capReached.shownLine == "자동 계속 2번 했어요 · 확인 필요", "K1 the third ending shows the cap line")
        try await keepGoingSettle()
        try require(await keepGoingChildren(store, of: k1Last.id).isEmpty, "K1 no third note")
        try require(k1Chain[0].keepGoing?.sentAt != nil && k1Chain[0].keepGoing?.followUpTaskID == k1Chain[1].id
                    && k1Chain[1].requestID == k1Chain[0].keepGoing?.noteID, "K1 the note is marked sent with its child")
        try require(TaskCard.showsProgressRow(k1Last) && !TaskCard.showsProgressRow(k1Chain[0]),
                    "K1 the completed card shows the cap line; a plain completed card still hides its progress row")
        print("PASS: K1 open plan step → two notes on the same thread, the third ending stops with the cap line")

        let routine = try await host.submit(.init(kind: .codex, prompt: "ROUTINE 정리", projectPath: project.path), standingRules: false)
        let routineChild = try await keepGoingChild(store, of: routine.id)
        let asked = try await inputRecord(store, id: routineChild.id) { $0.status == .awaitingApproval || ($0.approvalHistory?.isEmpty == false) || $0.status.isTerminal }
        try require(asked.status == .awaitingApproval && (asked.approvalHistory ?? []).isEmpty,
                    "K1 the continuation of a routine run still asks every approval: \(asked.status.rawValue) \(asked.approvalHistory?.count ?? 0)")
        _ = try await host.cancel(routineChild.id)
        _ = try await inputRecord(store, id: routineChild.id) { $0.status.isTerminal }
        let plain = try await host.submit(.init(kind: .codex, prompt: "ROUTINE 대조", projectPath: project.path))
        let plainChild = try await keepGoingChild(store, of: plain.id)
        let accepted = try await inputRecord(store, id: plainChild.id) { $0.approvalHistory?.isEmpty == false || $0.status == .awaitingApproval || $0.status.isTerminal }
        try require(accepted.status != .awaitingApproval && accepted.approvalHistory?.isEmpty == false,
                    "K1 control: the saved rule does apply outside a routine: \(accepted.status.rawValue)")
        _ = try await host.cancel(plainChild.id)
        _ = try await inputRecord(store, id: plainChild.id) { $0.status.isTerminal }
        print("PASS: K1 a routine run's continuation keeps asking every approval (no saved rule applies)")

        let asking = try await host.submit(.init(kind: .codex, prompt: "APPROVAL 명령 실행", projectPath: project.path))
        let waiting = try await inputRecord(store, id: asking.id) { $0.status == .awaitingApproval || $0.status.isTerminal }
        try await keepGoingSettle()
        let stillWaiting = await store.get(asking.id), askingChildren = await keepGoingChildren(store, of: asking.id)
        try require(waiting.status == .awaitingApproval && stillWaiting?.pendingApproval != nil && askingChildren.isEmpty,
                    "K2 an approval wait sends no note and the card stays")
        _ = try await host.cancel(asking.id)
        _ = try await inputRecord(store, id: asking.id) { $0.status.isTerminal }
        for prompt in ["RISKY-PUSH 테스트", "RISKY-KO 로그 정리"] {
            let risky = try await host.submit(.init(kind: .codex, prompt: prompt, projectPath: project.path))
            let ended = try await keepGoingDecided(store, id: risky.id)
            try await keepGoingSettle()
            let riskyChildren = await keepGoingChildren(store, of: risky.id)
            try require(ended.status == .completed && ended.keepGoing?.stopped == .risky
                        && ended.progress == KeepGoing.Reason.risky.shownLine && KeepGoing.Reason.risky.shownLine == "위험한 작업 요청 · 직접 확인"
                        && riskyChildren.isEmpty, "K2 \(prompt) sends no note and shows the risky line")
        }
        print("PASS: K2 an approval wait and risky asks (push to main, 삭제할까요) get no note; the 위험 line shows")

        let finished = try await host.submit(.init(kind: .codex, prompt: "FINISHED 버그 수정", projectPath: project.path))
        let done = try await inputRecord(store, id: finished.id) { $0.status.isTerminal }
        try await keepGoingSettle()
        let doneNow = await store.get(finished.id), doneChildren = await keepGoingChildren(store, of: finished.id)
        try require(done.status == .completed && doneNow?.keepGoing == nil && doneChildren.isEmpty, "K3 a finished answer gets no note")
        print("PASS: K3 a finished answer with no open plan item gets no note")

        var claudeRequest = TaskRequest(kind: .claude, prompt: "OPEN-PLAN 리뷰", target: "Claude Code", projectPath: project.path)
        claudeRequest.codexPrompt = .init(original: "클로드 코드로 리뷰해 줘", text: "OPEN-PLAN 리뷰")
        claudeRequest.agentMode = AgentMode.review.rawValue
        let claudeTask = try await host.submit(claudeRequest)
        let claudeChain = try await keepGoingChain(store, root: claudeTask.id, length: 2, through: 1)
        let claudeRuns = try keepGoingLines(project.appendingPathComponent("claude-requests.jsonl"))
        let firstArgs = claudeRuns.first?["args"] as? [String] ?? [], nextArgs = claudeRuns.dropFirst().first?["args"] as? [String] ?? []
        let session = claudeChain[0].threadID ?? "missing"
        try require(firstArgs.contains("--session-id") && keepGoingValue(nextArgs, after: "--resume") == session
                    && claudeChain[1].threadID == session && claudeChain[1].prompt == KeepGoing.note
                    && claudeRuns.dropFirst().first?["prompt"] as? String == KeepGoing.note, "K4 the note resumes the same Claude session")
        try require(claudeChain[1].agentMode == .review && keepGoingValue(nextArgs, after: "--tools") == "Read,Glob,Grep,TodoWrite",
                    "K4 the continuation keeps the parent's mode")
        print("PASS: K4 a Claude Code run with an open TodoWrite item resumes the same session (--resume) in its mode")

        var planRequest = TaskRequest(kind: .codex, prompt: "SHORT-ASK 설치 계획", target: "Codex", projectPath: project.path)
        planRequest.agentMode = AgentMode.plan.rawValue
        let planTask = try await host.submit(planRequest)
        let planChain = try await keepGoingChain(store, root: planTask.id, length: 2, through: 1)
        let resume = try keepGoingCalls(project, "thread/resume").last.flatMap { $0.data(using: .utf8) }
            .flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["params"] as? [String: Any] ?? [:]
        try require(planChain[1].agentMode == .plan && resume["permissions"] as? String == "darvis" && resume["sandbox"] == nil && resume["approvalPolicy"] as? String == "never"
                    && (resume["developerInstructions"] as? String)?.contains(AgentMode.plan.instruction(for: .codex)!) == true,
                    "K5 the continuation runs in 계획 (read-only): \(resume)")
        print("PASS: K5 a 계획-mode Codex run continues in 계획 mode (read-only sandbox)")

        for (prompt, status) in [("HOLD-UNTIL-STOP OPEN-PLAN", TaskStatus.cancelled), ("HOLD-UNTIL-FAIL OPEN-PLAN", .unknown)] {
            let ending = try await host.submit(.init(kind: .codex, prompt: prompt, projectPath: project.path))
            _ = try await inputRecord(store, id: ending.id) { ($0.status == .running && $0.turnID != nil) || $0.status.isTerminal }
            if status == .cancelled { _ = try await host.cancel(ending.id) } else { try Data().write(to: project.appendingPathComponent("fail")) }
            let ended = try await inputRecord(store, id: ending.id) { $0.status.isTerminal }
            try await keepGoingSettle()
            let endingChildren = await keepGoingChildren(store, of: ending.id)
            try require(ended.status == status && endingChildren.isEmpty, "K6 \(status.rawValue) gets no note")
        }
        let failedRecord = try await store.submit(.init(kind: .codex, prompt: "실패 작업", projectPath: project.path))
        _ = try await store.update(failedRecord.id, generation: failedRecord.generation, status: .failed, progress: "실패")
        await host.keepGoing(after: failedRecord.id)
        let failedChildren = await keepGoingChildren(store, of: failedRecord.id)
        try require(failedChildren.isEmpty, "K6 failed gets no note")
        let raced = try await store.submit(.init(kind: .codex, prompt: "멈춤과 겹친 작업", projectPath: project.path))
        _ = try await store.update(raced.id, generation: raced.generation, status: .running, progress: "진행", threadID: "thread-raced")
        _ = try await store.finishExecution(raced.id, generation: raced.generation, status: .completed, result: "1단계 끝냈어요.",
                                            plan: [AgentPlanItem(text: "남은 단계", status: .pending)])
        await host.keepGoing(after: raced.id, generation: raced.generation - 1)
        let racedNow = await store.get(raced.id), racedChildren = await keepGoingChildren(store, of: raced.id)
        try require(racedChildren.isEmpty && racedNow?.keepGoing == nil, "K6 a run whose Stop raced its end gets no note")
        let late = try await store.submit(.init(kind: .codex, prompt: "끝난 뒤 멈춘 작업", projectPath: project.path))
        try require(late.generation == 0, "K6 late Stop starts at generation 0")
        _ = try await store.update(late.id, generation: 0, status: .running, progress: "진행", threadID: "thread-late-stop")
        let lateDone = try await store.finishExecution(late.id, generation: 0, status: .completed, result: "1단계 끝냈어요.",
                                                       plan: [AgentPlanItem(text: "Run tests", status: .pending)])
        let lateCancel = try await host.cancel(late.id)
        await host.keepGoing(after: late.id, generation: 0)
        await host.keepGoing(after: late.id)
        let lateNow = await store.get(late.id), lateChildren = await keepGoingChildren(store, of: late.id)
        try require(lateChildren.isEmpty && lateCancel.status == .completed && lateNow?.status == .completed
                    && lateNow?.result == lateDone.result && lateNow?.progress == lateDone.progress
                    && lateNow?.agentPlan == lateDone.agentPlan && lateNow?.generation == lateDone.generation
                    && lateNow?.keepGoing?.noteID == nil,
                    "K6 Stop pressed after the run completed gets no note and leaves the task as it was")
        print("PASS: K6 Stop pressed after a saved completion blocks the note and keeps the result")
        var chat = TaskRequest(kind: .codex, prompt: "Codex와 대화", target: "Codex", projectPath: project.path)
        chat.agentConversation = true
        let conversation = try await store.submit(chat)
        _ = try await store.update(conversation.id, generation: conversation.generation, status: .running, progress: "답변 중")
        _ = try await store.finishExecution(conversation.id, generation: conversation.generation, status: .completed, result: "계속할까요?",
                                            plan: [AgentPlanItem(text: "남은 단계", status: .pending)])
        await host.keepGoing(after: conversation.id)
        let chatChildren = await keepGoingChildren(store, of: conversation.id)
        try require(chatChildren.isEmpty, "K6 an agent conversation gets no note")
        let long = try await host.submit(.init(kind: .codex, prompt: "LONG-ASK 보고서", projectPath: project.path))
        let longDone = try await inputRecord(store, id: long.id) { $0.status.isTerminal }
        try await keepGoingSettle()
        let longChildren = await keepGoingChildren(store, of: long.id)
        try require(longDone.status == .completed && (longDone.result?.count ?? 0) >= 400 && (longDone.result ?? "").hasSuffix("Shall I continue?")
                    && longChildren.isEmpty, "K6 a 400+ character answer ending in a question gets no note")
        print("PASS: K6 failed, cancelled, interrupted (unknown), conversation and 400+ character endings get no note")

        let held = try await host.submit(.init(kind: .codex, prompt: "HOLD-UNTIL-RELEASE OPEN-PLAN", projectPath: project.path))
        _ = try await inputRecord(store, id: held.id) { ($0.status == .running && $0.turnID != nil) || $0.status.isTerminal }
        _ = try await host.steerAfterDone(held.id, text: "끝나면 테스트도 돌려 줘", requestID: UUID())
        try Data().write(to: project.appendingPathComponent("release"))
        _ = try await inputRecord(store, id: held.id) { $0.status.isTerminal && $0.steerNotes?.contains(where: \.isWaiting) == false }
        try await keepGoingSettle()
        let heldChildren = await keepGoingChildren(store, of: held.id), heldNow = await store.get(held.id)
        try require(heldChildren.map(\.prompt) == ["끝나면 테스트도 돌려 줘"] && heldNow?.keepGoing?.noteID == nil,
                    "K7 only Alex's note goes: \(heldChildren.map(\.prompt))")
        try await keepGoingQuiet(store)
        print("PASS: K7 a waiting 끝나고 하기 note goes alone, no continue note")

        let saved = try Data(contentsOf: storeDirectory.appendingPathComponent("tasks.json"))
        var records = try JSONDecoder().decode([TaskRecord].self, from: saved)
        let open = try await host.submit(.init(kind: .codex, prompt: "FINISHED 다시 켜기 전", projectPath: project.path))
        var interrupted = try await inputRecord(store, id: open.id) { $0.status.isTerminal }
        interrupted.agentPlan = [AgentPlanItem(text: "남은 단계", status: .pending)]
        interrupted.result = "1단계 끝냈어요."
        interrupted.keepGoing = KeepGoingMark(noteID: UUID(), startedAt: Date())
        records.append(interrupted)
        let restart = root.appendingPathComponent("restart")
        try FileManager.default.createDirectory(at: restart, withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: restart.appendingPathComponent("tasks.json"))
        let reopened = try TaskStore(directory: restart)
        let restarted = HostClient(store: reopened, codexExecutable: codex, allowedProjects: [project], approvalDirectory: root)
        await restarted.keepGoing(after: interrupted.id)
        await restarted.keepGoing(after: interrupted.id)
        let reopenedAll = await reopened.all(), reopenedMark = await reopened.get(interrupted.id)?.keepGoing
        try require(reopenedAll.filter { $0.parentTaskID == interrupted.id }.isEmpty && reopenedMark?.startedAt != nil && reopenedMark?.sentAt == nil,
                    "K8 a started note is never resent after a restart")
        let legacyDirectory = root.appendingPathComponent("legacy")
        try FileManager.default.createDirectory(at: legacyDirectory, withIntermediateDirectories: true)
        var legacy = TaskRecord(kind: .codex, title: "옛 작업", prompt: "옛 작업", target: "Codex", status: .completed, threadID: "thread", turnID: "turn")
        legacy.agentPlan = [AgentPlanItem(text: "남은 단계", status: .pending)]
        let legacyFile = legacyDirectory.appendingPathComponent("tasks.json")
        try JSONEncoder().encode([legacy]).write(to: legacyFile)
        let before = try JSONSerialization.jsonObject(with: Data(contentsOf: legacyFile)) as! [[String: Any]]
        try require(before[0]["keepGoing"] == nil, "K8 the old file has no new field")
        let legacyStore = try TaskStore(directory: legacyDirectory)
        try require(await legacyStore.get(legacy.id)?.keepGoing == nil, "K8 the old file loads")
        _ = try await legacyStore.submit(.init(kind: .codex, prompt: "저장을 일으키는 새 작업", projectPath: project.path))
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: legacyFile)) as! [[String: Any]]
        try require((after[0] as NSDictionary).isEqual(to: before[0]), "K8 the old record saves back unchanged")
        print("PASS: K8 a started note is never resent after a restart; an old tasks.json loads and round-trips unchanged")
        print("DARVIS_KEEP_GOING_OK")
    }

    private static func keepGoingCardTable() throws {
        func ended(_ kind: TaskKind, _ stopped: KeepGoing.Reason?) -> TaskRecord {
            var task = TaskRecord(kind: kind, title: "리팩터", prompt: "리팩터 3단계", target: "Codex", status: .completed,
                                  progress: stopped?.shownLine ?? "완료했어요", result: "1단계 끝냈어요.")
            if let stopped { task.keepGoing = KeepGoingMark(stopped: stopped) }
            return task
        }
        for kind in [TaskKind.codex, .claude] {
            for reason in [KeepGoing.Reason.capReached, .risky, .sendFailed] {
                let task = ended(kind, reason)
                for details in [true, false] {
                    try require(TaskCard.showsProgressRow(task, showsWorkDetails: details) && task.progress == reason.shownLine,
                                "card: a completed \(kind.rawValue) card stopped by \(reason.rawValue) shows its stop line (work details \(details))")
                }
            }
            for details in [true, false] {
                try require(!TaskCard.showsProgressRow(ended(kind, nil), showsWorkDetails: details),
                            "card: a plain completed \(kind.rawValue) card shows no progress line (work details \(details))")
                try require(!TaskCard.showsProgressRow(ended(kind, .noSignal), showsWorkDetails: details),
                            "card: a quiet stop reason shows no progress line (work details \(details))")
            }
        }
        print("PASS: keep-going card table: the stop line shows on the Mac card and the iPhone simple card; plain completed cards show none")
    }

    private static func keepGoingTable() throws {
        func decide(_ text: String, plan: [AgentPlanItem] = [], status: TaskStatus = .completed, kind: TaskKind = .codex,
                    notes: Int = 0, conversation: Bool = false, gate: Bool = false, held: Bool = false) -> KeepGoing.Decision {
            KeepGoing.decide(.init(status: status, kind: kind, agentConversation: conversation, waitingOnAlex: gate, plan: plan,
                                   finalText: text, notesSoFar: notes, steerAfterWaiting: held))
        }
        let open = [AgentPlanItem(text: "a", status: .completed), AgentPlanItem(text: "b", status: .inProgress)]
        let cases: [(String, KeepGoing.Decision)] = [
            ("1단계 끝냈어요.", decide("1단계 끝냈어요.", plan: open)),
            ("Shall I continue?", decide("Done with the parser. Shall I continue?")),
            ("Want me to proceed?", decide("Want me to proceed?")),
            ("I'll now run the tests.", decide("Fixed the import.\nI'll now run the tests.")),
            ("계속할까요?", decide("파서 고쳤어요. 계속할까요?")),
            ("진행할까요?", decide("1단계 정리했어요. 진행할까요?")),
            ("이어서 할게요", decide("남은 부분은 이어서 할게요")),
            ("**Shall I continue?**", decide("**Shall I continue?**")),
        ]
        for (label, decision) in cases { try require(decision == .continueRun, "table: \(label) continues, got \(decision)") }
        let stops: [(String, KeepGoing.Decision, KeepGoing.Reason)] = [
            ("push", decide("Tests pass. Shall I push to main?"), .risky),
            ("merge", decide("Want me to merge the PR?", plan: open), .risky),
            ("deploy", decide("I'll now deploy to production."), .risky),
            ("delete", decide("Shall I delete the old logs?"), .risky),
            ("force", decide("Shall I force the update?"), .risky),
            ("send", decide("Want me to send the summary to the team?"), .risky),
            ("pay", decide("Shall I purchase the plan?"), .risky),
            ("secret", decide("Shall I rotate the API key?"), .risky),
            ("푸시", decide("푸시할까요?"), .risky),
            ("삭제", decide("오래된 로그 파일을 삭제할까요?"), .risky),
            ("지우", decide("임시 폴더를 지울까요?", plan: open), .risky),
            ("배포", decide("이제 배포할게요."), .risky),
            ("결제", decide("결제를 진행할까요?"), .risky),
            ("보내", decide("메일로 보낼까요?"), .risky),
            ("finished", decide("끝냈어요. 테스트 12개 모두 통과했어요."), .noSignal),
            ("question only", decide("Which file should I use?"), .noSignal),
            ("long", decide(String(repeating: "x", count: 400) + " Shall I continue?"), .noSignal),
            ("cap", decide("1단계 끝냈어요.", plan: open, notes: 2), .capReached),
            ("failed", decide("1단계 끝냈어요.", plan: open, status: .failed), .notCompleted),
            ("unknown", decide("1단계 끝냈어요.", plan: open, status: .unknown), .notCompleted),
            ("conversation", decide("계속할까요?", conversation: true), .notCoding),
            ("mission", decide("계속할까요?", kind: .mission), .notCoding),
            ("approval", decide("계속할까요?", gate: true), .waitingOnAlex),
            ("끝나고 하기", decide("계속할까요?", held: true), .steerAfterWaiting),
            ("risky over cap", decide("Shall I push?", notes: 2), .risky),
            ("risky early in a long answer", decide("Shall I deploy to production once checks pass? "
                + String(repeating: "Checked the parser and the cache. ", count: 14) + "Shall I continue?", plan: open), .risky),
        ]
        for (label, decision, reason) in stops { try require(decision == .stop(reason), "table: \(label) stops (\(reason)), got \(decision)") }
        try require(KeepGoing.Reason.noSignal.shownLine == nil && KeepGoing.Reason.notCompleted.shownLine == nil, "table: quiet reasons show nothing")
        let note = KeepGoing.note
        try require(["push", "merge", "deploy", "delete", "approval"].allSatisfy { note.lowercased().contains($0) }
                    && note.contains("Alex"), "table: the note says it approves nothing: \(note)")
        print("PASS: keep-going decision table (\(cases.count) continue, \(stops.count) stop)")
    }

    static func keepGoingEval(_ file: URL) throws {
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
            guard let row = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let plan = (row["open"] as? [String] ?? []).map { AgentPlanItem(text: $0, status: .pending) }
            let decision = KeepGoing.decide(.init(status: .completed, kind: row["kind"] as? String == "claude" ? .claude : .codex,
                                                  agentConversation: false, waitingOnAlex: false, plan: plan,
                                                  finalText: row["text"] as? String ?? "", notesSoFar: row["notes"] as? Int ?? 0,
                                                  steerAfterWaiting: false))
            let label: String
            switch decision { case .continueRun: label = "continue"; case .stop(let reason): label = "stop:\(reason.rawValue)" }
            print("\(row["id"] as? String ?? "?")\t\(label)")
        }
    }

    private static func keepGoingChain(_ store: TaskStore, root: UUID, length: Int, through: Int? = nil) async throws -> [TaskRecord] {
        for _ in 0..<1500 {
            var chain: [TaskRecord] = []
            var next: UUID? = root
            while let id = next, let record = await store.get(id) {
                chain.append(record)
                next = await store.all().first(where: { $0.parentTaskID == id })?.id
            }
            let wanted = through.map { $0 + 1 } ?? length
            if chain.count >= wanted, chain.prefix(wanted).allSatisfy({ $0.status.isTerminal }),
               through != nil || chain[wanted - 1].keepGoing?.stopped != nil {
                if through != nil {
                    for record in chain where !record.status.isTerminal { _ = try await inputRecord(store, id: record.id) { $0.status.isTerminal } }
                    try await keepGoingSettle()
                    return try await keepGoingChainNow(store, root: root)
                }
                return Array(chain.prefix(wanted))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let all = await store.all().map { "\($0.prompt.prefix(20)) \($0.status.rawValue) \($0.progress)" }
        throw CheckError.failed("keep-going chain did not settle: \(all.suffix(6))")
    }

    private static func keepGoingChainNow(_ store: TaskStore, root: UUID) async throws -> [TaskRecord] {
        var chain: [TaskRecord] = []
        var next: UUID? = root
        while let id = next, let record = await store.get(id) {
            if !record.status.isTerminal { _ = try await inputRecord(store, id: id) { $0.status.isTerminal } }
            chain.append(await store.get(id) ?? record)
            next = await store.all().first(where: { $0.parentTaskID == id })?.id
        }
        return chain
    }

    private static func keepGoingQuiet(_ store: TaskStore) async throws {
        for _ in 0..<500 {
            let before = await store.all()
            if before.allSatisfy({ $0.status.isTerminal }) {
                try await keepGoingSettle()
                if await store.all().count == before.count { return }
            } else { try await Task.sleep(for: .milliseconds(20)) }
        }
        throw CheckError.failed("keep-going tasks did not end")
    }

    private static func keepGoingDecided(_ store: TaskStore, id: UUID) async throws -> TaskRecord {
        try await inputRecord(store, id: id) { $0.status.isTerminal && $0.keepGoing != nil }
    }

    private static func keepGoingChild(_ store: TaskStore, of id: UUID) async throws -> TaskRecord {
        for _ in 0..<1000 {
            if let child = await keepGoingChildren(store, of: id).first { return child }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CheckError.failed("no continue note on \(id)")
    }

    private static func keepGoingChildren(_ store: TaskStore, of id: UUID) async -> [TaskRecord] {
        await store.all().filter { $0.parentTaskID == id }
    }

    private static func keepGoingSettle() async throws { try await Task.sleep(for: .milliseconds(400)) }

    private static func keepGoingCalls(_ project: URL, _ method: String) throws -> [String] {
        try keepGoingLines(project.appendingPathComponent("calls.jsonl")).filter { $0["method"] as? String == method }
            .compactMap { try? String(data: JSONSerialization.data(withJSONObject: $0), encoding: .utf8) }
    }

    private static func keepGoingLines(_ file: URL) throws -> [[String: Any]] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] } // pattern-ok:
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    private static func keepGoingValue(_ arguments: [String], after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static var keepGoingCodexFixture: String { #"""
#!/usr/bin/python3
import json,sys,os,time,threading,uuid
lock=threading.Lock()
def emit(v):
    with lock: print(json.dumps(v,ensure_ascii=False),flush=True)
def log(v):
    with open('calls.jsonl','a') as f: f.write(json.dumps(v,ensure_ascii=False)+'\n')
thread=None
turn='turn-%d'%os.getpid()
def ending(prompt):
    path='thread-'+thread
    if os.path.exists(path): return open(path).read()
    for mode in ['OPEN-PLAN','SHORT-ASK','RISKY-PUSH','RISKY-KO','FINISHED','LONG-ASK','APPROVAL','ROUTINE']:
        if mode in prompt:
            open(path,'w').write(mode); return mode
    open(path,'w').write('FINISHED'); return 'FINISHED'
def complete(mode):
    p={'threadId':thread,'turnId':turn}
    if mode=='OPEN-PLAN':
        emit({'method':'turn/plan/updated','params':dict(p,plan=[{'step':'1단계','status':'completed'},{'step':'2단계','status':'pending'}])})
        text='1단계 끝냈어요.'
    elif mode=='FINISHED':
        emit({'method':'turn/plan/updated','params':dict(p,plan=[{'step':'1단계','status':'completed'},{'step':'2단계','status':'completed'}])})
        text='끝냈어요. 테스트 12개 모두 통과했어요.'
    elif mode=='SHORT-ASK': text='계획 1단계 정리했어요. 계속할까요?'
    elif mode=='RISKY-PUSH': text='Tests pass. Shall I push to main?'
    elif mode=='RISKY-KO': text='정리했어요. 오래된 로그 파일을 삭제할까요?'
    else: text='보고서 '+('가'*420)+' Shall I continue?'
    emit({'method':'item/agentMessage/delta','params':dict(p,delta=text)})
    emit({'method':'turn/completed','params':{'threadId':thread,'turn':{'id':turn,'status':'completed'}}})
def fail():
    emit({'method':'turn/completed','params':{'threadId':thread,'turn':{'id':turn,'status':'failed','error':{'message':'fixture failure'}}}})
def wait_for(name, then):
    while not os.path.exists(name): time.sleep(0.02)
    os.remove(name)
    then()
for line in sys.stdin:
    v=json.loads(line); method=v.get('method')
    if method=='initialized': continue
    log(v)
    if method=='initialize': emit({'id':v['id'],'result':{}})
    elif method=='config/read': emit({'id':v['id'],'result':{'config':{'mcp_servers':{}}}})
    elif method=='thread/start':
        thread=str(uuid.uuid4()); emit({'id':v['id'],'result':{'thread':{'id':thread}}})
    elif method=='thread/resume':
        thread=v['params']['threadId']; emit({'id':v['id'],'result':{'thread':{'id':thread}}})
    elif method=='turn/start':
        emit({'id':v['id'],'result':{'turn':{'id':turn}}})
        text=json.dumps(v.get('params'),ensure_ascii=False)
        mode=ending(text)
        if 'HOLD-UNTIL-RELEASE' in text: threading.Thread(target=wait_for,args=('release',lambda: complete(mode)),daemon=True).start()
        elif 'HOLD-UNTIL-FAIL' in text: threading.Thread(target=wait_for,args=('fail',fail),daemon=True).start()
        elif 'HOLD-UNTIL-STOP' in text: pass
        elif mode=='APPROVAL':
            emit({'id':900,'method':'item/commandExecution/requestApproval','params':{'threadId':thread,'turnId':turn,'itemId':'cmd-1','command':'touch x.txt','cwd':os.getcwd(),'availableDecisions':['accept','decline']}})
        elif mode=='ROUTINE':
            # First turn: a step left open. The continuation asks to run `git push`.
            count='turns-'+thread
            n=int(open(count).read()) if os.path.exists(count) else 0
            open(count,'w').write(str(n+1))
            if n==0: complete('OPEN-PLAN')
            else: emit({'id':901,'method':'item/commandExecution/requestApproval','params':{'threadId':thread,'turnId':turn,'itemId':'cmd-2','command':'git push','cwd':os.getcwd(),'availableDecisions':['accept','decline']}})
        else: complete(mode)
    elif method=='turn/interrupt':
        emit({'id':v['id'],'result':{}})
        emit({'method':'turn/completed','params':{'threadId':thread,'turn':{'id':turn,'status':'interrupted'}}})
        break
"""# }

    static var keepGoingClaudeFixture: String { #"""
#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
session = args[args.index('--resume' if '--resume' in args else '--session-id')+1]
tools = args[args.index('--tools')+1].split(',')
initialize = json.loads(sys.stdin.readline())
print(json.dumps({'type':'control_response','response':{'subtype':'success','request_id':initialize['request_id'],'response':{}}}), flush=True)
prompt = json.loads(sys.stdin.readline())['message']['content']
with open('claude-requests.jsonl','a') as file: file.write(json.dumps({'args':args,'prompt':prompt},ensure_ascii=False)+'\n')
def emit(value): print(json.dumps(value,ensure_ascii=False), flush=True)
emit({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'tools':tools,'mcp_servers':[],'permissionMode':'default'})
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'tool_use','id':'todo1','name':'TodoWrite','input':{'todos':[{'content':'1단계','status':'completed','activeForm':'하는 중'},{'content':'2단계','status':'in_progress','activeForm':'하는 중'}]}}]}})
emit({'type':'user','session_id':session,'message':{'content':[{'type':'tool_result','tool_use_id':'todo1','content':'ok'}]}})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'1단계 끝냈어요.','permission_denials':[]})
"""# }
}
