import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func agentHookAskDoneCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-hook-ask-done-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)

        let binary = URL(fileURLWithPath: CommandLine.arguments[0])
        @Sendable func runHookCLI(_ sub: String, _ args: [String]) async -> (status: Int32, stdout: String) {
            let result = await ChildProcess.executeLocal(
                .init(executable: binary, arguments: ["--as-agent-hook", sub] + args, environment: [:], input: Data()),
                timeout: 10
            )
            return (result.status, result.output)
        }

        let missingEndpoint = root.appendingPathComponent("missing.json").path
        let offlineDone = await runHookCLI("done", ["--outcome", "succeeded", "--summary", "finished", "--endpoint", missingEndpoint])
        try require(offlineDone.status == AgentInbox.DoneExit.offline.rawValue, "done exits 2 when Darvis is offline")
        let offlineAsk = await runHookCLI("ask", ["--id", "auth-mode", "--question", "Which mode?", "--options", "A,B", "--endpoint", missingEndpoint])
        try require(offlineAsk.status == AgentInbox.AskExit.noAnswer.rawValue, "ask exits 2 when Darvis is offline")

        let badDone = await runHookCLI("done", ["--outcome", "bogus", "--summary", "x", "--endpoint", missingEndpoint])
        try require(badDone.status == AgentInbox.DoneExit.invalidOrRefused.rawValue, "done rejects unknown outcome")
        let singleOptionAsk = await runHookCLI("ask", ["--id", "one-opt", "--question", "Only one?", "--options", "OnlyOne", "--endpoint", missingEndpoint])
        try require(singleOptionAsk.status == AgentInbox.AskExit.noAnswer.rawValue, "ask rejects single option without --allow-freeform")

        let decisionFile = support.appendingPathComponent("agent-decisions.json")
        let desk = AgentPermissionDesk()
        desk.persist(to: decisionFile)
        let store = AgentInboxStore(file: AgentInboxStore.defaultFile(support: support), saveDelay: .milliseconds(50))
        let server = AgentInboxServer(support: support, store: store, desk: desk, askWait: 5, decisionWait: 10) { _ in }
        try server.start()
        defer { server.stop() }
        let endpointPath = AgentInbox.endpointURL(support: support).path

        let canary = "api_key=demo_canary_" + "1234567890abcdef"
        let doneRes = await runHookCLI("done", [
            "--outcome", "succeeded",
            "--summary", "Mockup ready \(canary)",
            "--files", "src/A.swift,src/B.swift",
            "--task", "task-1",
            "--run", "run-9",
            "--agent", "agy",
            "--session", "sess-done-1",
            "--cwd", root.path,
            "--endpoint", endpointPath,
            "--json"
        ])
        try require(doneRes.status == 0 && doneRes.stdout.contains("\"succeeded\"") && !doneRes.stdout.contains("demo_canary_1234567890abcdef"),
                    "done succeeds, prints JSON report, and scrubs secrets")
        let snap = await store.snapshot
        let session = snap.sessions.first { $0.sessionID == "sess-done-1" && $0.agent == .agy }
        try require(session?.state == .done && session?.report?.files == ["src/A.swift", "src/B.swift"]
                    && session?.report?.taskID == "task-1" && session?.report?.runID == "run-9",
                    "AgentInboxStore keeps structured CompletionReport on session")

        let blockedRes = await runHookCLI("done", [
            "--outcome", "blocked", "--summary", "Need token", "--agent", "codex",
            "--session", "sess-done-2", "--cwd", root.path, "--endpoint", endpointPath
        ])
        let blockedSnap = await store.snapshot
        try require(blockedRes.status == 0 && blockedSnap.sessions.first { $0.sessionID == "sess-done-2" }?.state == .blocked,
                    "done --outcome blocked marks session blocked")

        let askTask = Task.detached {
            await runHookCLI("ask", [
                "--id", "auth-choice",
                "--question", "Which Slack transport?",
                "--options", "Socket Mode,Webhook,Both",
                "--why", "Need outbound or inbound",
                "--agent", "claude",
                "--session", "sess-ask-1",
                "--cwd", root.path,
                "--wait", "5",
                "--endpoint", endpointPath
            ])
        }
        var openedAsk: AgentInbox.Ask?
        for _ in 0..<60 {
            if let found = desk.asks.first(where: { $0.tool == "auth-choice" }) { openedAsk = found; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let askCard = openedAsk else { throw CheckError.failed("ask card did not appear on desk") }
        try require(askCard.isQuestion && askCard.options == ["Socket Mode", "Webhook", "Both"] && askCard.allowFreeform == nil,
                    "ask card carries validated options")
        try require(!desk.decide(askCard.id, digest: askCard.digest, decision: .allow, answer: "InvalidOption"),
                    "desk refuses answer outside options when allowFreeform is off")
        try require(!desk.decide(askCard.id, digest: askCard.digest, decision: .allow, answer: nil),
                    "desk refuses empty answer for question allow")
        try require(desk.decide(askCard.id, digest: askCard.digest, decision: .allow, answer: "Socket Mode"),
                    "desk accepts valid option")
        let askRes = await askTask.value
        try require(askRes.status == 0 && askRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "Socket Mode",
                    "ask exits 0 and prints chosen option")
        try require(desk.asks.isEmpty, "ack removes answered question from desk")

        let pendingRes = await runHookCLI("ask", [
            "--id", "naming-q",
            "--question", "Branch name?",
            "--wait", "1",
            "--agent", "codex",
            "--session", "sess-ask-2",
            "--cwd", root.path,
            "--endpoint", endpointPath
        ])
        try require(pendingRes.status == AgentInbox.AskExit.pending.rawValue
                    && pendingRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "pending",
                    "unanswered ask exits 3 (pending) and stays on desk")
        guard let freeCard = desk.asks.first(where: { $0.tool == "naming-q" }) else {
            throw CheckError.failed("pending freeform ask missing from desk")
        }
        try require(freeCard.isQuestion && freeCard.allowFreeform == true && freeCard.options == nil,
                    "optionless ask defaults to allowFreeform")
        try require(desk.decide(freeCard.id, digest: freeCard.digest, decision: .allow, answer: "feat/instant-run"),
                    "freeform answer accepted while no agent waits")
        let pickupRes = await runHookCLI("ask", [
            "--id", "naming-q",
            "--question", "Branch name?",
            "--wait", "2",
            "--json",
            "--agent", "codex",
            "--session", "sess-ask-2",
            "--cwd", root.path,
            "--endpoint", endpointPath
        ])
        try require(pickupRes.status == 0 && pickupRes.stdout.contains("feat/instant-run") && pickupRes.stdout.contains("\"allow\""),
                    "retry picks up persisted freeform answer in JSON format")

        _ = await runHookCLI("ask", [
            "--id", "withdraw-me", "--question", "Still needed?", "--options", "Yes,No",
            "--wait", "1", "--cwd", root.path, "--endpoint", endpointPath
        ])
        try require(desk.asks.contains { $0.tool == "withdraw-me" }, "card opened before withdraw")
        let withdrawRes = await runHookCLI("ask", ["--id", "withdraw-me", "--withdraw", "--cwd", root.path, "--endpoint", endpointPath])
        try require(withdrawRes.status == 0 && !desk.asks.contains { $0.tool == "withdraw-me" }, "withdraw removes pending ask card")

        let fakeToken = "ghp_" + String(repeating: "a", count: 36)
        let secretReq = AgentInbox.AskRequest(agent: .claude, sessionID: "s-sec", cwd: root.path, tool: "sec-q",
                                              detail: "Pick key", title: "Which key?",
                                              options: ["safe", fakeToken]).validated()!
        let secretAsk = AgentInbox.Ask(id: UUID().uuidString, request: secretReq, createdAt: Date(), expiresAt: .distantFuture)
        try require(secretAsk.macOnly == true, "option containing secret marks ask macOnly")
        let phoneReply = PhoneTaskFilter.reply(.agentInbox(.init(total: 0, waiting: [], asks: [secretAsk])))
        if case .agentInbox(let view) = phoneReply, let filtered = view.asks.first {
            try require(filtered.options == nil && filtered.title == nil && filtered.detail == SecretText.Strict.hiddenLine,
                        "PhoneTaskFilter redacts macOnly question options and title")
        } else {
            throw CheckError.failed("unexpected PhoneTaskFilter reply")
        }

        _ = await runHookCLI("ask", [
            "--id", "emoji-q", "--question", "Emoji reply?", "--wait", "1",
            "--agent", "claude", "--session", "sess-emoji", "--cwd", root.path, "--endpoint", endpointPath
        ])
        guard let emojiCard = desk.asks.first(where: { $0.tool == "emoji-q" }) else {
            throw CheckError.failed("emoji ask missing from desk")
        }
        let thousandEmojis = String(repeating: "😀", count: 1_000)
        try require(thousandEmojis.utf8.count == 4_000, "1000 emojis are 4000 UTF-8 bytes")
        let oversizedAnswer = String(repeating: "👨‍👩‍👧‍👦", count: 200)
        try require(oversizedAnswer.count <= AgentInbox.maxAnswerCharacters && oversizedAnswer.utf8.count > AgentInbox.maxAnswerUTF8Bytes,
                    "oversized emoji cluster stays under char cap but exceeds UTF-8 byte cap")
        try require(!desk.decide(emojiCard.id, digest: emojiCard.digest, decision: .allow, answer: oversizedAnswer),
                    "desk refuses answer exceeding maxAnswerUTF8Bytes")
        try require(desk.decide(emojiCard.id, digest: emojiCard.digest, decision: .allow, answer: thousandEmojis),
                    "desk accepts 1000-emoji (4000-byte) answer")
        let reloadedDesk = AgentPermissionDesk()
        reloadedDesk.persist(to: decisionFile)
        let server2 = AgentInboxServer(support: support, store: store, desk: reloadedDesk, askWait: 5, decisionWait: 10) { _ in }
        server.stop()
        try server2.start()
        defer { server2.stop() }
        let emojiPickup = await runHookCLI("ask", [
            "--id", "emoji-q", "--question", "Emoji reply?", "--wait", "2", "--json",
            "--agent", "claude", "--session", "sess-emoji", "--cwd", root.path, "--endpoint", endpointPath
        ])
        try require(emojiPickup.status == 0 && emojiPickup.stdout.contains(thousandEmojis),
                    "ask reads >4KB HTTP response intact and exits 0")
        try require(!reloadedDesk.asks.contains { $0.tool == "emoji-q" },
                    "ACK clears >4KB emoji answer after delivery")

        let longKoreanSegment = String(repeating: "가", count: 180)
        let bigFiles = (0..<32).map { "/tmp/\(longKoreanSegment)-\($0).swift" }.joined(separator: ",")
        let bigDone = await runHookCLI("done", [
            "--outcome", "succeeded", "--summary", "done", "--files", bigFiles,
            "--cwd", root.path, "--endpoint", endpointPath
        ])
        try require(bigDone.status == AgentInbox.DoneExit.invalidOrRefused.rawValue,
                    "oversized done payload exits 1 before POST")

        _ = await runHookCLI("decide", [
            "--id", "shared-id", "--title", "Ship build?", "--wait", "1",
            "--agent", "claude", "--cwd", root.path, "--endpoint", endpointPath
        ])
        _ = await runHookCLI("ask", [
            "--id", "shared-id", "--question", "Which lane?", "--options", "Fast,Full", "--wait", "1",
            "--agent", "claude", "--cwd", root.path, "--endpoint", endpointPath
        ])
        try require(reloadedDesk.asks.filter { $0.tool == "shared-id" }.count == 2,
                    "binary decision and question coexist under same --id")
        let withdrawBinary = await runHookCLI("decide", [
            "--id", "shared-id", "--withdraw", "--agent", "claude", "--cwd", root.path, "--endpoint", endpointPath
        ])
        try require(withdrawBinary.status == 0
                    && reloadedDesk.asks.contains { $0.tool == "shared-id" && $0.isQuestion }
                    && !reloadedDesk.asks.contains { $0.tool == "shared-id" && !$0.isQuestion },
                    "decide --withdraw removes only binary decision, preserving question with same --id")
        let withdrawQuestion = await runHookCLI("ask", [
            "--id", "shared-id", "--withdraw", "--agent", "claude", "--cwd", root.path, "--endpoint", endpointPath
        ])
        try require(withdrawQuestion.status == 0 && !reloadedDesk.asks.contains { $0.tool == "shared-id" },
                    "ask --withdraw removes only question with same --id")

        struct LegacyAgentDecodable: Decodable {
            enum LegacyAgent: String, Decodable { case claude, codex }
            struct Ask: Decodable { var agent: LegacyAgent }
            var ask: Ask
        }
        struct LegacySnapshotDecodable: Decodable {
            enum LegacyAgent: String, Decodable { case claude, codex }
            struct Session: Decodable { var agent: LegacyAgent }
            var sessions: [Session]
        }
        let binaryReq = AgentInbox.AskRequest(agent: .claude, sessionID: "s-leg", cwd: root.path, tool: "leg-bin",
                                              detail: "ok", title: "Legacy binary").validated()!
        let agyReq = AgentInbox.AskRequest(agent: .agy, sessionID: "s-agy", cwd: root.path, tool: "agy-q",
                                           detail: "ok", title: "Agy question", allowFreeform: true).validated()!
        _ = reloadedDesk.openDecision(binaryReq, now: Date())
        _ = reloadedDesk.openDecision(agyReq, now: Date())
        let legacyDecisionsData = try Data(contentsOf: decisionFile)
        let decodedLegacyDecisions = try JSONDecoder().decode([LegacyAgentDecodable].self, from: legacyDecisionsData)
        try require(decodedLegacyDecisions.count == 1 && decodedLegacyDecisions[0].ask.agent == .claude,
                    "legacy agent-decisions.json stays decodable without agy or questions")
        let extDecisionFile = AgentPermissionDesk.extendedDecisionFile(for: decisionFile)
        try require(FileManager.default.fileExists(atPath: extDecisionFile.path),
                    "extended v2 decision file stores agy/question entries")

        await store.flush()
        let legacySessionsData = try Data(contentsOf: AgentInboxStore.defaultFile(support: support))
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        let decodedLegacySessions = try isoDecoder.decode(LegacySnapshotDecodable.self, from: legacySessionsData)
        let allLegacy = decodedLegacySessions.sessions.allSatisfy { $0.agent == .claude || $0.agent == .codex }
        try require(allLegacy, "legacy sessions.json stays decodable without agy sessions")

        let agySession = AgentInbox.Session(agent: .agy, sessionID: "agy-1", cwd: root.path, state: .waiting,
                                            message: "hi", lastSeen: Date(), stateSince: Date())
        let claudeSession = AgentInbox.Session(agent: .claude, sessionID: "cl-1", cwd: root.path, state: .waiting,
                                               message: "hi", lastSeen: Date(), stateSince: Date())
        let agyAsk = AgentInbox.Ask(id: UUID().uuidString, request: agyReq, createdAt: Date(), expiresAt: .distantFuture)
        let binaryAsk = AgentInbox.Ask(id: UUID().uuidString, request: binaryReq, createdAt: Date(), expiresAt: .distantFuture)
        let compatReply = PhoneTaskFilter.reply(.agentInbox(.init(total: 2, waiting: [agySession, claudeSession], asks: [agyAsk, binaryAsk])))
        if case .agentInbox(let view) = compatReply {
            try require(view.waiting.count == 1 && view.waiting[0].agent == .claude
                        && view.asks.count == 1 && view.asks[0].agent == .claude && view.total == 1,
                        "PhoneTaskFilter omits .agy entries for older iPhone decoders")
        } else {
            throw CheckError.failed("unexpected PhoneTaskFilter reply")
        }

        let questionAsk = AgentInbox.Ask(id: UUID().uuidString, request: secretReq, createdAt: Date(), expiresAt: .distantFuture)
        let plainQuestionReq = AgentInbox.AskRequest(agent: .claude, sessionID: "s-q", cwd: root.path, tool: "q1",
                                                     detail: "why", title: "Pick one", options: ["A", "B"]).validated()!
        let plainQuestionAsk = AgentInbox.Ask(id: UUID().uuidString, request: plainQuestionReq, createdAt: Date(), expiresAt: .distantFuture)
        try require(BubbleBar.bar(for: plainQuestionAsk) == nil && BubbleBar.bar(for: questionAsk) == nil,
                    "BubbleBar never wraps question asks in binary allow/deny bar")
        try require(BubbleBar.bar(for: binaryAsk) != nil,
                    "BubbleBar still wraps short binary decisions")

        let uiModel = await MainActor.run { () -> AgentInboxModel in
            let m = AgentInboxModel()
            m.updateAsks([plainQuestionAsk])
            m.answerQuestion = { _, _, _ in false }
            return m
        }
        let tooLongTaken = await uiModel.answer(plainQuestionAsk, .allow, text: oversizedAnswer)
        let stillVisibleAfterTooLong = await MainActor.run { uiModel.asks.contains { $0.id == plainQuestionAsk.id } }
        try require(!tooLongTaken && stillVisibleAfterTooLong,
                    "AgentInboxModel keeps question card visible when oversized answer is refused")

        print("AGENT_HOOK_ASK_DONE_OK")
    }
}
