import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func agentControlPlaneCheck() async throws {
        setbuf(stdout, nil)
        try await checkControlToolExposure()
        try await checkCodingControlParsingAndFlow()
        try checkCodingStatusReportFormatting()
        try await checkT3CodeWebhookClient()
        try await checkExternalAgentControlFlow()
        print("DARVIS_AGENT_CONTROL_PLANE_OK")
    }

    private static func checkControlToolExposure() async throws {
        let plainNames = Set(ConversationTools().lunaDefinitions.compactMap { $0["name"] as? String })
        let codingNames: Set<String> = ["coding_status", "coding_followup", "coding_stop"]
        let externalNames: Set<String> = ["t3_status", "t3_dispatch", "grokbot_status", "grokbot_send"]
        try require(plainNames.isDisjoint(with: codingNames), "coding control tools absent without dispatcher")
        try require(plainNames.isDisjoint(with: externalNames), "external agent tools absent without controller")

        let dispatcher = CodingDispatcher(available: true)
        let withCoding = Set(ConversationTools(dispatcher: dispatcher).lunaDefinitions.compactMap { $0["name"] as? String })
        try require(withCoding.isSuperset(of: codingNames), "coding control tools offered with available dispatcher")

        let unavailable = CodingDispatcher(available: false)
        let noCoding = Set(ConversationTools(dispatcher: unavailable).lunaDefinitions.compactMap { $0["name"] as? String })
        try require(noCoding.isDisjoint(with: codingNames), "coding control tools absent when dispatcher unavailable")

        let fakeExternal = FakeExternalAgentController()
        let withExternal = Set(ConversationTools(externalAgents: fakeExternal).lunaDefinitions.compactMap { $0["name"] as? String })
        try require(withExternal.isSuperset(of: externalNames), "external agent tools offered with externalAgents controller")
        print("PASS: agent control-plane tool exposure")
    }

    private static func checkCodingControlParsingAndFlow() async throws {
        let taskID = UUID()
        let sessionUUID = UUID().uuidString.lowercased()

        guard case .codingStatus(let filter) = try ConversationTools.parse("coding_status", arguments: ["agent": "claude", "include_recent": true]),
              filter.agent == "claude", filter.includeRecent else {
            throw CheckError.failed("coding_status parse failed")
        }
        guard case .codingFollowUp(let follow) = try ConversationTools.parse("coding_followup", arguments: ["target": taskID.uuidString, "text": "테스트 돌려줘"]),
              follow.target == .task(taskID), follow.text == "테스트 돌려줘" else {
            throw CheckError.failed("coding_followup task parse failed")
        }
        guard case .codingFollowUp(let externalFollow) = try ConversationTools.parse("coding_followup", arguments: ["target": "claude:\(sessionUUID)", "text": "PR 올려줘"]),
              externalFollow.target == .externalClaude(sessionUUID) else {
            throw CheckError.failed("coding_followup external claude parse failed")
        }
        guard case .codingStop(let stopDraft) = try ConversationTools.parse("coding_stop", arguments: ["target": taskID.uuidString, "reason": "방향 변경"]),
              stopDraft.taskID == taskID, stopDraft.reason == "방향 변경" else {
            throw CheckError.failed("coding_stop parse failed")
        }

        let fakeAnthropicKey = "sk" + "-ant-api03-" + String(repeating: "A", count: 40)
        let fakeOpenAIKey = "sk" + "-proj-" + String(repeating: "A", count: 44)
        let badCalls: [(String, [String: Any])] = [
            ("coding_status", ["agent": "unknown", "include_recent": false]),
            ("coding_followup", ["target": "not-a-uuid", "text": "hello"]),
            ("coding_followup", ["target": "claude:not-a-uuid", "text": "hello"]),
            ("coding_followup", ["target": taskID.uuidString, "text": "   "]),
            ("coding_followup", ["target": taskID.uuidString, "text": "use \(fakeAnthropicKey)"]),
            ("coding_stop", ["target": "not-a-uuid", "reason": ""]),
            ("coding_stop", ["target": taskID.uuidString, "reason": "line1\nline2"]),
            ("t3_dispatch", ["prompt": fakeOpenAIKey, "project": "", "mode": "default"]),
            ("t3_dispatch", ["prompt": "fix bug", "project": "", "mode": "invalid"]),
            ("grokbot_send", ["action": "prompt", "text": "line1\nline2"]),
            ("grokbot_send", ["action": "prompt", "text": ""]),
            ("grokbot_send", ["action": "invalid", "text": ""])
        ]
        for (name, args) in badCalls {
            do {
                _ = try ConversationTools.parse(name, arguments: args)
                throw CheckError.failed("accepted invalid call \(name)")
            } catch is CheckError {
                throw CheckError.failed("accepted invalid call \(name)")
            } catch {}
        }

        let host = FakeCodingControlHost()
        let dispatcher = CodingDispatcher(available: true)
        dispatcher.bind(host)
        let tools = ConversationTools(dispatcher: dispatcher)

        let status = try await tools.performConfirmed(.codingStatus(filter), confirm: { _ in
            throw CheckError.failed("coding_status must not ask confirmation")
        })
        try require(status.contains("fake-coding-status"), "coding_status returns host status")

        let declined = try await tools.performConfirmed(.codingFollowUp(follow), confirm: { card in
            try require(card.acceptsOnlyWholeDraft && card.irreversible == "coding_followup", "coding_followup card is whole-draft irreversible")
            try require(card.command == follow.shown, "coding_followup card shows full draft")
            return .declined
        })
        let followCountAfterDecline = await host.followUps.count
        try require(declined == ConversationTools.declined && followCountAfterDecline == 0, "declined coding_followup does not run")

        let acceptedFollow = try await tools.performConfirmed(.codingFollowUp(follow), confirm: { _ in .accepted })
        let followCountAfterAccept = await host.followUps.count
        try require(acceptedFollow.contains("followed-up") && followCountAfterAccept == 1, "accepted coding_followup runs")

        let acceptedStop = try await tools.performConfirmed(.codingStop(stopDraft), confirm: { card in
            try require(card.acceptsOnlyWholeDraft && card.irreversible == "coding_stop", "coding_stop card is whole-draft irreversible")
            return .accepted
        })
        let stopCountAfterAccept = await host.stops.count
        try require(acceptedStop.contains("stopped") && stopCountAfterAccept == 1, "accepted coding_stop runs")

        do {
            _ = try await tools.performApproved(.codingStop(stopDraft), pin: nil, approved: nil)
            throw CheckError.failed("unconfirmed coding_stop ran")
        } catch DarvisError.unsupported {}

        print("PASS: coding control parsing, confirmation, and execution")
    }

    private static func checkCodingStatusReportFormatting() throws {
        let now = Date()
        var running = TaskRecord(kind: .claude, title: "Fix auth", prompt: "Fix auth", target: "Claude Code", projectPath: "/tmp/demo")
        running.status = .awaitingApproval
        running.pendingApproval = CodexApprovalRequest(kind: .command, command: "swift test", cwd: "/tmp/demo", reason: "Run tests")

        var finished = TaskRecord(kind: .codex, title: "Refactor router", prompt: "Refactor router", target: "Codex", projectPath: "/tmp/demo")
        finished.status = .completed
        finished.result = "All tests passed"

        let askReq = AgentInbox.AskRequest(agent: .claude, sessionID: UUID().uuidString.lowercased(), cwd: "/tmp/demo",
                                           tool: "Bash", detail: "git status")
        let ask = AgentInbox.Ask(id: "ask-1", request: askReq, createdAt: now, expiresAt: now.addingTimeInterval(55))
        let external = AgentInbox.Session(agent: .claude, sessionID: askReq.sessionID, cwd: "/tmp/demo",
                                          state: .blocked, message: "Waiting for permission", lastSeen: now, stateSince: now)

        let report = CodingStatusReport.format(
            records: [running, finished],
            asks: [ask],
            externalSessions: [external],
            filter: try CodingStatusFilter(agent: "", includeRecent: true),
            now: now
        )
        try require(report.contains(running.id.uuidString) && report.contains("승인 대기(결재함): swift test"), "report includes active task approval")
        try require(report.contains("권한 승인 대기") && report.contains("git status"), "report includes permission desk ask")
        try require(report.contains("claude:\(askReq.sessionID)"), "report includes adoptable external claude handle")
        try require(report.contains(finished.id.uuidString) && report.contains("All tests passed"), "report includes recent terminal task")
        print("PASS: coding status report formatting")
    }

    private static func checkT3CodeWebhookClient() async throws {
        _ = try T3CodeConfig.validateWebhookURL("https://connect.t3.codes/webhooks/abc")
        _ = try T3CodeConfig.validateWebhookURL("http://127.0.0.1:8787/hook")
        _ = try T3CodeConfig.validateWebhookURL("http://localhost:3000/hook")
        let credURL = "https://" + "demoUser" + ":" + "demoValue" + "@example.com/hook"
        let badURLs = [
            "",
            "file:///etc/passwd",
            "http://example.com/hook",
            credURL,
            "https://169.254.169.254/latest/meta-data",
            "https://example.com/hook#frag"
        ]
        for bad in badURLs {
            do {
                _ = try T3CodeConfig.validateWebhookURL(bad)
                throw CheckError.failed("accepted bad webhook url: \(bad)")
            } catch is T3CodeError {}
        }

        actor Capture {
            var last: URLRequest?
            func set(_ req: URLRequest) { last = req }
        }
        let capture = Capture()
        let webhookURL = URL(string: "https://connect.t3.codes/webhooks/test")!
        let secret = "test-webhook-signing-secret"
        let client = T3CodeWebhookClient(
            webhookURL: { webhookURL },
            webhookSecret: { secret },
            transport: { request in
                await capture.set(request)
                let response = HTTPURLResponse(url: webhookURL, statusCode: 202, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"ok":true}"#.utf8), response)
            }
        )
        let draft = try T3CodeDispatchDraft(prompt: "Implement feature X", project: "darvis", mode: "auto")
        let line = try await client.send(draft, requestID: "req-12345678")
        try require(line.contains("T3 Code") && line.contains("darvis"), "T3 webhook success line")

        guard let sent = await capture.last, let body = sent.httpBody else {
            throw CheckError.failed("T3 webhook did not send request")
        }
        try require(sent.httpMethod == "POST", "T3 webhook uses POST")
        try require(sent.value(forHTTPHeaderField: T3CodeConfig.requestIDHeader) == "req-12345678", "T3 webhook sets request id header")
        let expectedSig = T3CodeWebhookClient.signature(for: body, secret: secret)
        try require(sent.value(forHTTPHeaderField: T3CodeConfig.signatureHeader) == expectedSig && expectedSig.hasPrefix("sha256="),
                    "T3 webhook signs payload with HMAC-SHA256")

        let unconfigured = T3CodeWebhookClient(webhookURL: { nil }, webhookSecret: { nil })
        do {
            _ = try await unconfigured.send(draft)
            throw CheckError.failed("unconfigured T3 webhook should fail")
        } catch T3CodeError.notConfigured {}

        let failing = T3CodeWebhookClient(webhookURL: { webhookURL }, webhookSecret: { nil }, transport: { _ in
            let response = HTTPURLResponse(url: webhookURL, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (Data("unauthorized".utf8), response)
        })
        do {
            _ = try await failing.send(draft)
            throw CheckError.failed("401 T3 webhook should fail")
        } catch T3CodeError.failed(let msg) where msg.contains("401") {}

        print("PASS: T3 Code webhook URL validation, HMAC signing, and transport")
    }

    private static func checkExternalAgentControlFlow() async throws {
        let elements = LiveExternalAgentController.parseElements("""
        Grok Bot 맨 앞 창의 요소 4개예요(역할 · 이름).
        TextArea · Message Grok Bot
        Button · Allow once
        Button · Deny
        Button · Allow · 꺼짐
        """)
        try require(elements.count == 3, "parseElements extracts active role and title only")
        try require(LiveExternalAgentController.pickButtonTitle(in: elements, candidates: GrokBotConstants.approveTitles) == "Allow once",
                    "approve button matcher finds Allow once")
        try require(LiveExternalAgentController.pickButtonTitle(in: elements, candidates: GrokBotConstants.rejectTitles) == "Deny",
                    "reject button matcher finds Deny")

        let fake = FakeExternalAgentController()
        let tools = ConversationTools(externalAgents: fake)

        let t3Stat = try await tools.performConfirmed(.t3Status(focus: true), confirm: { _ in
            throw CheckError.failed("t3_status must not ask confirmation")
        })
        try require(t3Stat.contains("fake-t3-status:focus=true"), "t3_status runs read-only")

        let grokStat = try await tools.performConfirmed(.grokBotStatus(focus: false), confirm: { _ in
            throw CheckError.failed("grokbot_status must not ask confirmation")
        })
        try require(grokStat.contains("fake-grok-status:focus=false"), "grokbot_status runs read-only")

        let t3Draft = try T3CodeDispatchDraft(prompt: "Run checks", project: "darvis", mode: "default")
        let t3Result = try await tools.performConfirmed(.t3Dispatch(t3Draft), confirm: { card in
            try require(card.acceptsOnlyWholeDraft && card.irreversible == "t3_dispatch", "t3_dispatch asks whole-draft card")
            return .accepted
        })
        try require(t3Result.contains("fake-t3-dispatched"), "t3_dispatch runs after approval")

        let grokPrompt = try GrokBotSendDraft(action: "prompt", text: "Summarize today's commits")
        let grokDeclined = try await tools.performConfirmed(.grokBotSend(grokPrompt), confirm: { card in
            try require(card.acceptsOnlyWholeDraft && card.irreversible == "grokbot_send", "grokbot_send asks whole-draft card")
            return .declined
        })
        let grokCountAfterDecline = await fake.grokSends.count
        try require(grokDeclined == ConversationTools.declined && grokCountAfterDecline == 0, "declined grokbot_send does not run")

        let grokApprove = try GrokBotSendDraft(action: "approve", text: "")
        let grokResult = try await tools.performConfirmed(.grokBotSend(grokApprove), confirm: { _ in .accepted })
        let grokCountAfterAccept = await fake.grokSends.count
        try require(grokResult.contains("fake-grok-sent:approve") && grokCountAfterAccept == 1, "accepted grokbot_send runs")

        print("PASS: T3 Code and Grok Bot control-plane flow")
    }
}

private actor FakeCodingControlHost: CodingDispatchHost, CodingControlHost {
    var followUps: [(CodingFollowUpDraft, UUID)] = []
    var stops: [CodingStopDraft] = []
    var handoffs: [(CodingHandoffDraft, UUID)] = []

    func dispatchRefusal(_ dispatch: CodingDispatch, openCards: Bool) async -> String? { nil }
    func submitDispatch(_ dispatch: CodingDispatch, requestID: UUID, turn: UUID) async throws -> TaskRecord {
        TaskRecord(kind: dispatch.kind, title: dispatch.title, prompt: dispatch.brief, target: dispatch.title, projectPath: dispatch.folder)
    }
    func codingStatus(_ filter: CodingStatusFilter) async -> String { "fake-coding-status:\(filter.agent ?? "all")" }
    func codingFollowUp(_ draft: CodingFollowUpDraft, requestID: UUID) async throws -> String {
        followUps.append((draft, requestID))
        return "followed-up:\(draft.target.rawValue)"
    }
    func codingStop(_ draft: CodingStopDraft) async throws -> String {
        stops.append(draft)
        return "stopped:\(draft.taskID.uuidString)"
    }
    func codingHandoff(_ draft: CodingHandoffDraft, requestID: UUID) async throws -> String {
        handoffs.append((draft, requestID))
        return "handed-off:\(draft.target.rawValue)->\(draft.machine)"
    }
}

private actor FakeExternalAgentController: ExternalAgentControlling {
    var t3Dispatches: [T3CodeDispatchDraft] = []
    var grokSends: [GrokBotSendDraft] = []

    func t3Status(focus: Bool) async throws -> String { "fake-t3-status:focus=\(focus)" }
    func t3Dispatch(_ draft: T3CodeDispatchDraft, requestID: String) async throws -> String {
        t3Dispatches.append(draft)
        return "fake-t3-dispatched:\(draft.mode.rawValue)"
    }
    func grokBotStatus(focus: Bool) async throws -> String { "fake-grok-status:focus=\(focus)" }
    func grokBotSend(_ draft: GrokBotSendDraft) async throws -> String {
        grokSends.append(draft)
        return "fake-grok-sent:\(draft.action.rawValue)"
    }
}
