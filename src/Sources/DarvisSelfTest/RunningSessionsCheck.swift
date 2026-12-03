import Foundation
import DarvisCore
import DarvisUI

extension SelfTest {
    @MainActor static func runningSessionsCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-running-sessions-\(UUID())")
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let ms = { (date: Date) in Int(date.timeIntervalSince1970 * 1000) }
        func write(_ name: String, _ row: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: row).write(to: sessions.appendingPathComponent(name))
        }
        let busyID = "aaaaaaaa-1111-4111-8111-111111111111", idleRecentID = "bbbbbbbb-2222-4222-8222-222222222222"
        let idleOldID = "cccccccc-3333-4333-8333-333333333333", deadID = "dddddddd-4444-4444-8444-444444444444"
        let ownID = "eeeeeeee-5555-4555-8555-555555555555"
        try write("101.json", ["pid": 101, "sessionId": busyID, "cwd": "/Users/x/Projects/Darvis", "status": "busy",
                               "name": "Build: sidebar", "entrypoint": "claude-desktop", "procStart": "Thu Nov 26 00:06:05 2026",
                               "statusUpdatedAt": ms(now.addingTimeInterval(-3600))])
        try write("102.json", ["pid": 102, "sessionId": idleRecentID, "cwd": "/Users/x/Projects/Everest", "status": "idle",
                               "name": "", "entrypoint": "cli", "statusUpdatedAt": ms(now.addingTimeInterval(-120))])
        try write("103.json", ["pid": 103, "sessionId": idleOldID, "cwd": "/Users/x/Projects/Dash", "status": "idle",
                               "name": "Old", "statusUpdatedAt": ms(now.addingTimeInterval(-3 * 3600))])
        try write("104.json", ["pid": 104, "sessionId": deadID, "cwd": "/Users/x/Projects/Dash", "status": "busy",
                               "name": "Gone", "statusUpdatedAt": ms(now)])
        try write("105.json", ["pid": 105, "sessionId": ownID, "cwd": "/Users/x/Projects/Darvis", "status": "busy",
                               "name": "Darvis own task", "statusUpdatedAt": ms(now)])
        try Data("not json".utf8).write(to: sessions.appendingPathComponent("106.json"))
        try write("107.json", ["pid": 107, "sessionId": "../../etc", "cwd": "/x", "status": "busy"])
        var askedStart: [Int32: String?] = [:]
        let live = LiveClaudeSessions.read(directory: sessions, now: now) { pid, start in
            askedStart[pid] = start
            return pid != 104
        }
        try require(live.map(\.sessionID) == [busyID, ownID, idleRecentID] || live.map(\.sessionID) == [ownID, busyID, idleRecentID],
                    "live sessions: working first, then the one that just finished; old idle, dead and bad files left out (\(live.map(\.name)))")
        try require(askedStart[101] == .some("Thu Nov 26 00:06:05 2026"), "the written start time reaches the liveness check")
        try require(live.first { $0.sessionID == idleRecentID }?.name == "Everest", "a session without a name shows its folder")
        print("PASS RS-1 live Claude Code sessions: alive, working or just finished, no bad files")

        let padded = LiveClaudeSessions.parseProcStart("Wed Nov  5 07:29:15 2026"), plain = LiveClaudeSessions.parseProcStart("Wed Nov 5 07:29:15 2026")
        try require(padded != nil && padded == plain, "procStart parses with or without the padding space")
        try require(LiveClaudeSessions.processAlive(getpid(), procStart: nil), "this process is alive")
        try require(!LiveClaudeSessions.processAlive(getpid(), procStart: "Mon Jan 1 00:00:00 2001"), "a different start time is another process")
        print("PASS RS-2 a reused pid with another start time does not count")

        let home = root.appendingPathComponent("home")
        let project = home.appendingPathComponent(".claude/projects/-Users-x-Projects-Darvis")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let lines: [[String: Any]] = [
            ["type": "user", "message": ["role": "user", "content": "사이드바 만들어줘"]],
            ["type": "assistant", "message": ["role": "assistant", "content": [["type": "thinking", "thinking": "hidden"],
                                                                               ["type": "text", "text": "패널부터 만들게요. key sk-ant-api03-ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdef"]]]],
            ["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "content": "ok"]]]],
            ["type": "user", "isMeta": true, "message": ["role": "user", "content": "meta line"]],
            ["type": "permission-mode", "mode": "default"],
            ["type": "assistant", "message": ["role": "assistant", "model": "claude-opus-5-5", "content": [["type": "text", "text": "빌드 통과했어요."]]]],
            ["type": "assistant", "message": ["role": "assistant", "model": "<synthetic>", "content": [["type": "text", "text": ""]]]],
        ]
        let encoded = try lines.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
        let body = encoded.joined(separator: "\n")
        let tailOfTwo = encoded.suffix(2).reduce(0) { $0 + $1.utf8.count + 1 } + 10
        try Data(body.utf8).write(to: project.appendingPathComponent("\(busyID).jsonl"))
        guard let file = LiveClaudeSessions.transcript(sessionID: busyID, home: home),
              let excerpt = LiveClaudeSessions.excerpt(of: file) else { throw CheckError.failed("transcript excerpt missing") }
        try require(excerpt.contains("사용자: 사이드바 만들어줘") && excerpt.hasSuffix("Claude: 빌드 통과했어요."), "excerpt keeps said words in order")
        try require(!excerpt.contains("hidden") && !excerpt.contains("tool_result") && !excerpt.contains("meta line") && !excerpt.contains("ok\n"),
                    "excerpt skips thinking, tool results and meta lines")
        try require(!excerpt.contains("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdef"), "excerpt cuts a key")
        let tailOnly = LiveClaudeSessions.excerpt(of: file, tailBytes: tailOfTwo)
        try require(tailOnly?.contains("빌드 통과") == true && tailOnly?.contains("사이드바") == false, "a small tail reads only whole lines at the end")
        try require(LiveClaudeSessions.transcript(sessionID: "../x", home: home) == nil, "a session id that is not a UUID finds nothing")
        try require(LiveClaudeSessions.lastModel(of: file) == "claude-opus-5-5", "the latest real reply names the model; <synthetic> is skipped")
        let named = LiveClaudeSessions.read(directory: sessions, now: now, isAlive: { pid, _ in pid != 104 }) { $0.sessionID == busyID ? "claude-opus-5-5" : nil }
        try require(named.first { $0.sessionID == busyID }?.model == "claude-opus-5-5", "read() fills each session's model")
        print("PASS RS-3 excerpt: said words only, secrets cut, tail read from a whole line; the model of the latest reply")

        func task(_ kind: TaskKind, _ title: String, _ status: TaskStatus, thread: String? = nil, minutesAgo: Double = 1) -> TaskRecord {
            var record = TaskRecord(kind: kind, title: title, prompt: title, target: kind == .codex ? "Codex" : "Claude Code", status: status)
            record.createdAt = now.addingTimeInterval(-minutesAgo * 60); record.updatedAt = now.addingTimeInterval(-minutesAgo * 60)
            record.threadID = thread
            return record
        }
        let codexRunning = task(.codex, "빌드 · Dash", .running)
        let claudeOwn = task(.claude, "리뷰 · PR #212", .running, thread: ownID)
        let asking = task(.codex, "릴리스 노트", .awaitingInput)
        let oldDone = task(.codex, "어제 일", .completed, minutesAgo: 60)
        let chat = task(.conversation, "대화", .running)
        let inbox = [
            AgentInbox.Session(agent: .claude, sessionID: busyID, cwd: "/Users/x/Projects/Darvis", state: .blocked, message: nil,
                               lastSeen: now, stateSince: now),
            AgentInbox.Session(agent: .codex, sessionID: "codex-1", cwd: "/Users/x/Projects/one", state: .working, message: nil,
                               lastSeen: now, stateSince: now.addingTimeInterval(-300)),
            AgentInbox.Session(agent: .codex, sessionID: "codex-old", cwd: "/Users/x/Projects/two", state: .working, message: nil,
                               lastSeen: now.addingTimeInterval(-3600), stateSince: now.addingTimeInterval(-3600)),
            AgentInbox.Session(agent: .claude, sessionID: deadID, cwd: "/Users/x/Projects/Dash", state: .working, message: nil,
                               lastSeen: now, stateSince: now),
        ]
        let rows = RunningSessions.rows(tasks: [codexRunning, claudeOwn, asking, oldDone, chat], claude: live, inbox: inbox, now: now)
        let titles = rows.map(\.title)
        try require(titles.filter { $0 == "리뷰 · PR #212" }.count == 1 && !titles.contains("Darvis own task"),
                    "Darvis's own Claude task shows once, as the task (\(titles))")
        try require(!titles.contains("어제 일") && !titles.contains("대화"), "old finished tasks and chats are not sessions")
        try require(!titles.contains("two") && !titles.contains("Dash"), "a stale inbox session and a Claude session whose process is gone stay out")
        try require(rows.first?.state == .question || rows.first?.state == .approval, "a session that needs Alex comes first")
        try require(rows.first { $0.title == "Build: sidebar" }?.state == .approval, "the inbox's blocked state lights the Claude Code row")
        try require(rows.contains { $0.title == "one" && $0.agent == .codex && $0.isOutside }, "a Codex session outside Darvis is listed")
        try require(rows.last?.state == .finished, "the Claude Code session that just went idle comes last")
        let finishedNow = task(.codex, "방금 끝남", .completed, minutesAgo: 1)
        try require(RunningSessions.rows(tasks: [finishedNow], claude: [], inbox: [], now: now).isEmpty, "a finished Darvis task is not running")
        let doneInbox = AgentInbox.Session(agent: .codex, sessionID: "codex-done", cwd: "/x/three", state: .done, message: nil, lastSeen: now, stateSince: now)
        try require(RunningSessions.rows(tasks: [], claude: [], inbox: [doneInbox], now: now).isEmpty, "a done inbox session is not running")
        let oldOwn = task(.claude, "예전 이어하기", .completed, thread: busyID, minutesAgo: 30)
        try require(RunningSessions.rows(tasks: [oldOwn], claude: live, inbox: [], now: now).contains { $0.title == "Build: sidebar" },
                    "a finished Darvis task does not hide the live session it once used")
        try require(RunningSessions.modelName("claude-opus-5-5") == "Opus 5.5" && RunningSessions.modelName("claude-sonnet-5-5-20261001") == "Sonnet 5.5"
                    && RunningSessions.modelName("gpt-6.1-sol") == "gpt-6.1-sol", "model ids read as names")
        var withModel = codexRunning
        withModel.provider = ProviderRun(model: "gpt-6.1-sol")
        let modelRows = RunningSessions.rows(tasks: [withModel], claude: named, inbox: [], now: now)
        try require(modelRows.first { $0.title == "빌드 · Dash" }?.modelName == "gpt-6.1-sol", "a Darvis task shows the model its provider reported")
        try require(modelRows.first { $0.title == "Build: sidebar" }?.modelName == "Opus 5.5", "a Claude Code session shows its model")
        try require(modelRows.first { $0.title == "Everest" }?.modelName == "Claude Code", "an unknown model shows the agent's name")
        print("PASS RS-4 one list: needs-you first, no doubles, nothing stale; each row names its model")

        let codexRow = rows.first { $0.title == "빌드 · Dash" }!, claudeRow = rows.first { $0.title == "리뷰 · PR #212" }!
        let askingRow = rows.first { $0.title == "릴리스 노트" }!, outsideRow = rows.first { $0.title == "Build: sidebar" }!
        let all = [codexRunning, claudeOwn, asking]
        try require(RunningSessions.steer(for: codexRow, in: all) == .now, "a running Codex task takes a 한마디 now")
        try require(RunningSessions.steer(for: askingRow, in: all) == .afterDone, "a Codex task waiting on a question takes 끝나고 하기")
        try require(RunningSessions.steer(for: claudeRow, in: all) == .now, "a running Darvis Claude Code task takes a 한마디 now")
        try require(RunningSessions.steer(for: outsideRow, in: all) == .none, "nothing is typed into a session outside Darvis")
        try require(RunningSessions.clearsField(sentRowID: "a", sentWords: "테스트도 돌려줘", selectedRowID: "a", field: "테스트도 돌려줘"),
                    "the words that went are cleared from the same row")
        try require(!RunningSessions.clearsField(sentRowID: "a", sentWords: "테스트도 돌려줘", selectedRowID: "b", field: "테스트도 돌려줘"),
                    "the same words typed for another row stay")
        try require(!RunningSessions.clearsField(sentRowID: "a", sentWords: "테스트도 돌려줘", selectedRowID: "a", field: "다른 말"),
                    "new words typed on the same row stay")
        print("PASS RS-5 한마디 only where Darvis can deliver it")

        guard let prompt = RunningSessions.askPrompt(question: "지금 어디까지 했어?", row: outsideRow, excerpt: excerpt) else {
            throw CheckError.failed("ask prompt missing")
        }
        try require(prompt.contains("Build: sidebar") && prompt.contains("최근 기록:") && prompt.hasSuffix("질문: 지금 어디까지 했어?"),
                    "the ask names the session, carries its words and ends with the question")
        try require(!prompt.contains("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdef"), "the ask carries no key")
        let korean = (1...3).map { "Claude: " + String(repeating: "한글로 길게 설명한 답", count: 36) + " \($0)" }.joined(separator: "\n")
        guard let long = RunningSessions.askPrompt(question: "지금 어디까지 했어?", row: outsideRow, excerpt: korean) else {
            throw CheckError.failed("a short question with a long excerpt was refused")
        }
        try require(long.utf8.count <= RunningSessions.askBudget && long.hasSuffix("질문: 지금 어디까지 했어?") && long.contains(" 3"),
                    "a long excerpt loses its oldest lines and the question fits (\(long.utf8.count) bytes)")
        try require(RunningSessions.askPrompt(question: String(repeating: "가", count: 1_000), row: outsideRow, excerpt: nil) == nil,
                    "a question over the limit is not sent (the words stay)")
        let pasted = [["type": "user", "message": ["role": "user", "content": "kubectl get pods --token eyJhbGciOiJSUzI1NiJ9.realtokenvalue123 -n prod"]]]
        let pastedFile = project.appendingPathComponent("\(idleRecentID).jsonl")
        try JSONSerialization.data(withJSONObject: pasted[0]).write(to: pastedFile)
        try require(LiveClaudeSessions.excerpt(of: pastedFile)?.contains("realtokenvalue123") == false, "a token after --token is cut")
        let continued = ["type": "user", "message": ["role": "user", "content": "kubectl get pods --token\\\n   opaqueTokenValue987xyz -n prod"]] as [String: Any]
        try JSONSerialization.data(withJSONObject: continued).write(to: pastedFile)
        try require(LiveClaudeSessions.excerpt(of: pastedFile)?.contains("opaqueTokenValue987xyz") == false,
                    "a token on the line after `--token \\` is cut")
        var withPlan = codexRunning
        withPlan.agentPlan = [AgentPlanItem(text: "테스트", status: .inProgress)]
        withPlan.narration = "테스트 돌리는 중"
        let own = RunningSessions.excerpt(of: withPlan) ?? ""
        try require(own.contains("계획: 테스트") && own.contains("최근 말: 테스트 돌리는 중"), "a Darvis task's excerpt is its plan and latest words")
        let model = DarvisViewModel()
        model.isConnected = false
        try require(!model.askAboutSession("지금 어디까지?", row: outsideRow, excerpt: nil) && model.draft.isEmpty,
                    "with the Mac out of reach the ask does not start and the composer is left as it was")
        guard let codingSounding = RunningSessions.askPrompt(question: "테스트 실패 원인 정리해 줘", row: outsideRow, excerpt: nil) else {
            throw CheckError.failed("ask prompt missing")
        }
        try require(!model.routesAsCoding(codingSounding, sessionAsk: true), "a sidebar question is never routed as coding work")
        try require(model.routesAsCoding("테스트 실패 고쳐줘", sessionAsk: false) == CodingCommand.matches("테스트 실패 고쳐줘"),
                    "the composer's own routing is unchanged")
        let (pass1, pass2, pass3) = (["Sample", "Only42"].joined(), ["Other", "99Pass"].joined(), ["Joined", "77Pass"].joined())
        let commands = "curl --user qa:\(pass1) https://example.invalid/status && curl -u ops:\(pass2) https://example.invalid && curl -uqa:\(pass3) https://example.invalid"
        let curl = ["type": "user", "message": ["role": "user", "content": commands]] as [String: Any]
        try JSONSerialization.data(withJSONObject: curl).write(to: pastedFile)
        let curlExcerpt = LiveClaudeSessions.excerpt(of: pastedFile) ?? ""
        try require(!curlExcerpt.contains("SampleOnly42") && !curlExcerpt.contains("Other99Pass") && !curlExcerpt.contains("Joined77Pass"), "a --user / -u password is cut (\(curlExcerpt))")
        let (quoted1, quoted2, quoted3, quoted4) = (["Sample", "Pass42"].joined(), ["Sample", " Pass42"].joined(),
                                                    ["Joined", " 77Pass"].joined(), ["Equals", " 88Pass"].joined())
        let tool = ["cu", "rl"].joined()
        let quoted = "Check \(tool) -u 'alice: \(quoted1)' https://example.invalid && \(tool) --user \"bob:\(quoted2)\" https://example.invalid"
            + " && \(tool) -u'carol: \(quoted3)' https://example.invalid && \(tool) --user=\"dave:\(quoted4)\" https://example.invalid"
        let quotedCurl = ["type": "user", "message": ["role": "user", "content": quoted]] as [String: Any]
        try JSONSerialization.data(withJSONObject: quotedCurl).write(to: pastedFile)
        let quotedExcerpt = LiveClaudeSessions.excerpt(of: pastedFile) ?? ""
        let cut = SecretText.mark
        try require(quotedExcerpt.contains("-u 'alice:\(cut) https://") && quotedExcerpt.contains("--user \"bob:\(cut) https://")
                    && quotedExcerpt.contains("-u'carol:\(cut) https://") && quotedExcerpt.contains("--user=\"dave:\(cut) https://")
                    && !quotedExcerpt.contains("Pass42") && !quotedExcerpt.contains("Sample") && !quotedExcerpt.contains("77Pass")
                    && !quotedExcerpt.contains("88Pass") && !quotedExcerpt.contains("Joined") && !quotedExcerpt.contains("Equals"),
                    "a quoted --user / -u password with spaces is cut whole, the name stays (\(quotedExcerpt))")
        let continuedLogin = "\(tool) -u \"erin: \(["Cont", "inued"].joined()) \\\n\(["66", "Pass"].joined())\" https://example.invalid"
        let continuedCurl = ["type": "user", "message": ["role": "user", "content": continuedLogin]] as [String: Any]
        try JSONSerialization.data(withJSONObject: continuedCurl).write(to: pastedFile)
        let continuedExcerpt = LiveClaudeSessions.excerpt(of: pastedFile) ?? ""
        try require(continuedExcerpt.contains("-u \"erin:\(cut) https://") && !continuedExcerpt.contains("Continued")
                    && !continuedExcerpt.contains("66Pass"), "a quoted password with a line continuation is cut whole (\(continuedExcerpt))")
        print("PASS RS-6 물어보기 carries the session and the question, nothing else")

        func ask(_ client: AskClient, typedMeanwhile: String? = nil) async throws -> (field: String, notice: String?) {
            let askModel = DarvisViewModel(client: client)
            askModel.isConnected = true
            let words = "지금 어디까지 했어?"
            var field = words, notice: String?, answers: [Bool] = []
            let started = askModel.askAboutSession(words, row: outsideRow, excerpt: nil) { answers.append($0) }
            try require(started, "the ask starts")
            notice = "보내는 중"
            if let typedMeanwhile { field = typedMeanwhile }
            try await settle(askModel)
            for _ in 0..<100 where answers.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            try require(answers.count == 1, "the Mac's answer reaches the sidebar once (\(answers))")
            try require(askModel.draft.isEmpty && askModel.pendingAttachments.isEmpty, "the composer is left as it was")
            if let ended = RunningSessions.askEnded(taken: answers[0], sentRowID: outsideRow.id, sentWords: words,
                                                    selectedRowID: outsideRow.id, field: field) {
                field = ended.field; notice = ended.notice
            }
            return (field, notice)
        }
        let refusing = AskClient()
        refusing.submitError = DarvisError.unsupported("디스크 공간 부족")
        let refused = try await ask(refusing)
        try require(refusing.submits.count == 1, "the refused ask reached the Mac once")
        try require(refused.field == "지금 어디까지 했어?" && refused.notice == "보내기 실패",
                    "a turn the Mac refused keeps the question with 보내기 실패 (\(refused))")
        let accepted = try await ask(AskClient())
        try require(accepted.field.isEmpty && accepted.notice == "보냄 · 노치에 답", "a turn the Mac took clears the field (\(accepted))")
        let refusedEdited = try await ask(refusing, typedMeanwhile: "그리고 테스트는?")
        try require(refusedEdited.field == "그리고 테스트는?" && refusedEdited.notice == "보내기 실패", "a line typed meanwhile stays on refusal")
        let acceptedEdited = try await ask(AskClient(), typedMeanwhile: "그리고 테스트는?")
        try require(acceptedEdited.field == "그리고 테스트는?" && acceptedEdited.notice == "보냄 · 노치에 답", "a line typed meanwhile stays on accept")
        try require(RunningSessions.askEnded(taken: true, sentRowID: "a", sentWords: "x", selectedRowID: "b", field: "x") == nil,
                    "an answer for another row leaves this row's field and notice alone")
        let stopping = AskClient()
        let stopModel = DarvisViewModel(client: stopping)
        stopModel.isConnected = true
        var stopAnswers: [Bool] = []
        stopping.onSubmit = { stopModel.stopShortcut() }
        try require(stopModel.askAboutSession("지금 어디까지 했어?", row: outsideRow, excerpt: nil) { stopAnswers.append($0) }, "the ask starts")
        try await settle(stopModel)
        for _ in 0..<100 where stopAnswers.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try require(stopAnswers == [false], "a stopped ask ends as not taken (\(stopAnswers))")
        let offline = DarvisViewModel(client: AskClient())
        var offlineAnswers: [Bool] = []
        try require(!offline.askAboutSession("지금 어디까지?", row: outsideRow, excerpt: nil) { offlineAnswers.append($0) }, "no start while offline")
        try await Task.sleep(for: .milliseconds(50))
        try require(offlineAnswers.isEmpty, "an ask that did not start has no answer to wait for")
        print("PASS RS-7 대화하기 waits for the Mac: refused keeps the question with 보내기 실패")

        func ask(_ kind: TaskKind, _ title: String, _ status: TaskStatus, minutesAgo: Double) -> TaskRecord {
            var record = TaskRecord(kind: kind, title: title, prompt: title, target: "Codex", status: status)
            record.createdAt = now.addingTimeInterval(-minutesAgo * 60)
            return record
        }
        let first = ask(.codex, "빌드 고치기", .completed, minutesAgo: 60)
        var followUp = ask(.codex, "빌드 고치기 2", .running, minutesAgo: 30); followUp.parentTaskID = first.id
        let turn = ask(.conversation, "둘 다 만들어 줘", .completed, minutesAgo: 50)
        var jobA = ask(.claude, "만들기 A", .running, minutesAgo: 49); jobA.dispatchedBy = turn.id
        var jobB = ask(.codex, "만들기 B", .awaitingApproval, minutesAgo: 48); jobB.dispatchedBy = turn.id
        var review = ask(.codex, "리뷰", .running, minutesAgo: 20); review.reviewOf = jobA.id
        var trace = ask(.codex, "추적", .running, minutesAgo: 20); trace.traceOf = jobA.id
        let mission = ask(.mission, "항공권 찾기", .awaitingInput, minutesAgo: 40)
        let plan = ask(.workPlan, "앱 정리 계획", .running, minutesAgo: 10)
        var step = ask(.codex, "1단계", .running, minutesAgo: 9); step.workPlanStep = WorkPlanLink(plan: plan.id, step: 1)
        var pendingTurn = ask(.conversation, "앱 하나 더 만들어 줘", .awaitingApproval, minutesAgo: 8); pendingTurn.parentTaskID = turn.id
        let research = ask(.research, "키보드 비교", .running, minutesAgo: 6)
        var allowed = ask(.codex, "앱 만들기", .queued, minutesAgo: 7); allowed.dispatchedBy = pendingTurn.id
        let ended = [ask(.codex, "끝", .completed, minutesAgo: 5), ask(.claude, "실패", .failed, minutesAgo: 5),
                     ask(.codex, "멈춤", .cancelled, minutesAgo: 5), ask(.codex, "멈추는 중", .cancelling, minutesAgo: 5),
                     ask(.codex, "확인 필요", .unknown, minutesAgo: 5), ask(.conversation, "날씨", .completed, minutesAgo: 1)]
        let open = RunningSessions.openAsks(tasks: [step, plan, mission, trace, review, jobB, jobA, turn, followUp, first,
                                                    research, pendingTurn, allowed] + ended)
        try require(open == ["빌드 고치기", "만들기 A", "항공권 찾기", "앱 정리 계획", "앱 하나 더 만들어 줘", "키보드 비교"],
                    "open asks: one per chain, dispatch turn and plan, oldest first; Darvis's own runs and ended ones left out (\(open))")
        try require(RunningSessions.openAsks(tasks: [first] + ended).isEmpty, "nothing open: no count (the header hides it)")
        print("PASS RS-8 남은 일: Alex's open asks, each chain once")
        print("RUNNING_SESSIONS_CHECK_OK")
    }

    @MainActor private static func settle(_ model: DarvisViewModel) async throws {
        for _ in 0..<300 {
            if !model.isBusy { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CheckError.failed("the ask did not settle")
    }
}

@MainActor
private final class AskClient: DarvisClient {
    var submits: [TaskRequest] = []
    var submitError: Error?
    var onSubmit: (() -> Void)?
    func listTasks() async throws -> [TaskRecord] { [] }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        submits.append(request)
        onSubmit?()
        if let submitError { throw submitError }
        return TaskRecord(requestID: request.requestID, kind: request.kind, title: "test", prompt: request.prompt, target: request.target)
    }
    func cancel(_ id: UUID) async throws -> TaskRecord { throw DarvisError.invalidRequest }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord { throw DarvisError.missingTask }
}
