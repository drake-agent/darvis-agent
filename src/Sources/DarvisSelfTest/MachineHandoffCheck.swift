import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func machineHandoffCheck() async throws {
        setbuf(stdout, nil)
        try checkHandoffValidationAndParsing()
        try await checkDasksHandoffBoardFlow()
        try await checkCodingHandoffApprovalFlow()
        try checkHandoffHelpers()
        print("DARVIS_MACHINE_HANDOFF_OK")
    }

    private static func checkHandoffValidationAndParsing() throws {
        let taskID = UUID()
        let sessionUUID = UUID().uuidString.lowercased()

        guard case .dasksHandoff(let dasksDraft) = try ConversationTools.parse(
            "dasks_handoff", arguments: ["card": "darvis.t-demo-card", "machine": "remote-1", "note": "나갈게요"]
        ), dasksDraft.card == "darvis.t-demo-card", dasksDraft.machine == "remote-1", dasksDraft.note == "나갈게요" else {
            throw CheckError.failed("dasks_handoff valid parse failed")
        }

        guard case .codingHandoff(let codingTask) = try ConversationTools.parse(
            "coding_handoff", arguments: ["target": taskID.uuidString, "machine": "remote-1", "note": "이어서 해줘"]
        ), codingTask.target == .task(taskID), codingTask.machine == "remote-1" else {
            throw CheckError.failed("coding_handoff task parse failed")
        }

        guard case .codingHandoff(let codingExt) = try ConversationTools.parse(
            "coding_handoff", arguments: ["target": "claude:\(sessionUUID)", "machine": "remote-2", "note": ""]
        ), codingExt.target == .externalClaude(sessionUUID), codingExt.machine == "remote-2", codingExt.note == nil else {
            throw CheckError.failed("coding_handoff external claude parse failed")
        }

        let fakeSecret = "sk" + "-ant-api03-" + String(repeating: "A", count: 40)
        let badCalls: [(String, [String: Any])] = [
            ("dasks_handoff", ["card": "bad-id", "machine": "remote-1", "note": ""]),
            ("dasks_handoff", ["card": "darvis.t-demo", "machine": "unknown-box", "note": ""]),
            ("dasks_handoff", ["card": "darvis.t-demo", "machine": "remote-1", "note": "line1\nline2"]),
            ("dasks_handoff", ["card": "darvis.t-demo", "machine": "remote-1", "note": "key=\(fakeSecret)"]),
            ("coding_handoff", ["target": "not-a-uuid", "machine": "remote-1", "note": ""]),
            ("coding_handoff", ["target": taskID.uuidString, "machine": "bad host;rm -rf /", "note": ""]),
            ("coding_handoff", ["target": taskID.uuidString, "machine": "remote-1", "note": "use \(fakeSecret)"])
        ]
        for (tool, args) in badCalls {
            do {
                _ = try ConversationTools.parse(tool, arguments: args)
                throw CheckError.failed("accepted invalid handoff call: \(tool)")
            } catch is CheckError {
                throw CheckError.failed("accepted invalid handoff call: \(tool)")
            } catch {}
        }
        print("PASS: machine handoff validation & parsing")
    }

    private static func checkDasksHandoffBoardFlow() async throws {
        let board = URL(string: "http://127.0.0.1:4747")!
        let recorder = HandoffRequestRecorder()
        let client = DasksBoardClient(board: board, passphrases: .memory("pass-123"), transport: { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"
            let body = req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            await recorder.record(method: method, path: path, body: body)
            if path == "/api/session" {
                let data = Data(#"{"csrf":"csrf-1"}"#.utf8)
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Set-Cookie": "dasks_session=sid-1; Path=/"])!
                return (data, resp)
            }
            if method == "GET" && path == "/api/tasks/darvis.t-demo" {
                let data = Data(#"{"id":"darvis.t-demo","status":"doing","version":7,"run_id":"run-99","claimed_by":"human-claude@macbook-s1"}"#.utf8)
                return (data, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let data = Data(#"{"id":"darvis.t-demo","status":"todo","hold_machine":"remote-1"}"#.utf8)
            return (data, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })

        let draft = try DasksHandoffDraft(card: "darvis.t-demo", machine: "remote-1", note: "외출 전 인계")
        let reply = try await client.handoff(draft, requestID: "req-1")
        try require(reply.contains("remote-1") && reply.contains("darvis.t-demo"), "dasks handoff reply names card & target")

        let calls = await recorder.calls
        let updateCall = calls.first { $0.method == "POST" && $0.path == "/api/tasks/darvis.t-demo" }
        try require(updateCall != nil, "board update posted")
        try require((updateCall?.body["hold_machine"] as? String) == "remote-1", "hold_machine set to remote-1")
        try require((updateCall?.body["expected_version"] as? Int) == 7, "expected_version passed")
        try require((updateCall?.body["job_end"] as? String) == "run-99", "job_end fence passed")
        let releaseCall = calls.first { $0.method == "POST" && $0.path == "/api/tasks/darvis.t-demo/release" }
        try require((releaseCall?.body["force"] as? Bool) == true, "claimed card force-released after hold_machine")
        print("PASS: Dasks board handoff write sequence & fencing")
    }

    private static func checkCodingHandoffApprovalFlow() async throws {
        let host = FakeHandoffCodingHost()
        let dispatcher = CodingDispatcher(available: true)
        dispatcher.bind(host)
        let tools = ConversationTools(dispatcher: dispatcher)
        let taskID = UUID()
        let draft = try CodingHandoffDraft(target: taskID.uuidString, machine: "remote-1", note: "노트북 덮고 나감")

        let declined = try await tools.performConfirmed(.codingHandoff(draft), confirm: { card in
            try require(card.acceptsOnlyWholeDraft && card.irreversible == "coding_handoff", "coding_handoff asks whole-draft card")
            return .declined
        })
        let countAfterDecline = await host.handoffs.count
        try require(declined == ConversationTools.declined && countAfterDecline == 0, "declined coding_handoff does not run")

        let accepted = try await tools.performConfirmed(.codingHandoff(draft), confirm: { _ in .accepted })
        let countAfterAccept = await host.handoffs.count
        try require(accepted.contains("remote-1") && countAfterAccept == 1, "accepted coding_handoff runs host controller")
        print("PASS: coding_handoff whole-draft confirmation & execution")
    }

    private static func checkHandoffHelpers() throws {
        try require(MachineHandoffHelpers.claudeProjectSlug(for: "/Users/alex/Projects/Dasks") == "-Users-alex-Projects-Dasks",
                    "claudeProjectSlug matches Claude Code layout")
        try require(MachineHandoffHelpers.isSensitivePath(".env") && MachineHandoffHelpers.isSensitivePath("sub/prod.pem")
                    && !MachineHandoffHelpers.isSensitivePath("src/App.swift"), "sensitive path filter")

        let fakeGhToken = "ghp_" + String(repeating: "A", count: 36)
        let jsonl = """
        {"type":"user","message":{"role":"user","content":"Check token \(fakeGhToken)"}}
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Fixing build error"}]}}
        """
        let turns = MachineHandoffHelpers.extractRecentTurns(from: jsonl, limit: 4)
        try require(turns.count == 2 && !turns[0].text.contains(fakeGhToken) && turns[1].text == "Fixing build error",
                    "extractRecentTurns extracts & scrubs secrets")

        let fallback = MachineHandoffHelpers.buildFallbackPrompt(
            fromMachine: "macbook", toMachine: "remote-1", targetWorktree: "/wt",
            branch: "feat/demo", headSha: "1234567890abcdef", dirtyPaths: 2, note: "finish tests", recentTurns: turns
        )
        try require(fallback.contains("macbook -> remote-1") && fallback.contains("Fixing build error"),
                    "fallback prompt embeds machine route and recent turns")
        print("PASS: machine handoff helpers")
    }
}

private actor HandoffRequestRecorder {
    struct Call: @unchecked Sendable {
        let method: String
        let path: String
        let body: [String: Any]
    }
    var calls: [Call] = []
    func record(method: String, path: String, body: [String: Any]) {
        calls.append(Call(method: method, path: path, body: body))
    }
}

private actor FakeHandoffCodingHost: CodingDispatchHost, CodingControlHost {
    var handoffs: [(CodingHandoffDraft, UUID)] = []
    func dispatchRefusal(_ dispatch: CodingDispatch, openCards: Bool) async -> String? { nil }
    func submitDispatch(_ dispatch: CodingDispatch, requestID: UUID, turn: UUID) async throws -> TaskRecord {
        TaskRecord(kind: dispatch.kind, title: dispatch.title, prompt: dispatch.brief, target: dispatch.title, projectPath: dispatch.folder)
    }
    func codingStatus(_ filter: CodingStatusFilter) async -> String { "ok" }
    func codingFollowUp(_ draft: CodingFollowUpDraft, requestID: UUID) async throws -> String { "ok" }
    func codingStop(_ draft: CodingStopDraft) async throws -> String { "ok" }
    func codingHandoff(_ draft: CodingHandoffDraft, requestID: UUID) async throws -> String {
        handoffs.append((draft, requestID))
        return "\(draft.machine)에서 이어받았어요."
    }
}
