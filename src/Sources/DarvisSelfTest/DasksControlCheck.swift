import Foundation
import DarvisCore
import DarvisHost

private func expect(_ ok: Bool, _ label: String) throws {
    if !ok { throw CheckError.failed("dasks control: \(label)") }
}

private let controlBoardURL = URL(string: "http://board.test:4747")!

private final class ControlBoard: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    private var live: String?
    private var logins = 0
    var expireNextWrite = false
    var pushConflictOnCard: String? = nil
    var conflictRule = "push"
    var failUpdateOnCard: String? = nil
    var ignoreStatusChangeOnCard: String? = nil
    var cardMeta: [String: [String: Any]] = [
        "darvis.t-voice-fix": ["id": "darvis.t-voice-fix", "status": "doing", "version": 4, "run_id": "run-voice-1", "claimed_by": "claude-1"],
        "everest.t-sync": ["id": "everest.t-sync", "status": "doing", "version": 2, "run_id": "run-sync-2", "claimed_by": "codex-2"],
        "darvis.t-queued": ["id": "darvis.t-queued", "status": "todo", "version": 1]
    ]
    var doingJSON = #"""
    {"tasks":[
      {"id":"darvis.t-voice-fix","title":"음성 지연 개선","status":"doing","claimed_by":"claude-1","now":"테스트 실행 중"},
      {"id":"everest.t-sync","title":"동기화 점검","status":"doing","claimed_by":"codex-2","now":"diff 확인 중"},
      {"id":"darvis.t-queued","title":"대기 카드","status":"todo"}
    ]}
    """#
    var liveJSON = #"""
    {"card":"darvis.t-voice-fix","seq":3,"updated_at":"2026-12-06T00:10:00Z","run_id":"r1","actor":"claude-1","phase":"testing",
     "steps":[{"seq":1,"at":"2026-12-06T00:09:10Z","kind":"tool","text":"swift test 실행"},{"seq":2,"at":"2026-12-06T00:09:40Z","kind":"test","text":"케이스 2개 남음"}],
     "files":[],"diff":"","diff_truncated":false}
    """#

    func handle(_ r: URLRequest) -> (Data, HTTPURLResponse) {
        lock.withLock {
            log.append(r)
            func answer(_ code: Int, _ obj: Any, _ headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
                (try! JSONSerialization.data(withJSONObject: obj),
                 HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: headers)!)
            }
            let path = r.url?.path ?? ""
            if r.httpMethod == "GET" && path == "/api/tasks" {
                return (Data(doingJSON.utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if r.httpMethod == "GET" && path == "/api/tasks/darvis.t-voice-fix/live" {
                return (Data(liveJSON.utf8), HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if r.httpMethod == "GET" && path.hasPrefix("/api/tasks/") {
                let card = String(path.dropFirst("/api/tasks/".count))
                if let meta = cardMeta[card] { return answer(200, meta) }
                return answer(404, ["error": "task not found"])
            }
            let body = (try? JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any]) ?? [:]
            if r.httpMethod == "POST" && path == "/api/session" {
                guard body["passphrase"] as? String == "right" else { return answer(401, ["error": "wrong passphrase"]) }
                logins += 1
                let sid = "ctrl-\(logins)"
                live = sid
                return answer(200, ["ok": true, "csrf": "csrf-\(sid)"], ["Set-Cookie": "dasks_session=\(sid); Path=/; HttpOnly"])
            }
            guard let live, r.value(forHTTPHeaderField: "Cookie") == "dasks_session=\(live)",
                  r.value(forHTTPHeaderField: "x-dasks-csrf") == "csrf-\(live)",
                  r.value(forHTTPHeaderField: "X-Goalboard-Actor") == "user" else {
                return answer(401, ["error": "login required"])
            }
            if expireNextWrite {
                expireNextWrite = false
                self.live = nil
                return answer(401, ["error": "login required"])
            }
            if r.httpMethod == "POST" && path == "/api/captain-chat" {
                return answer(201, ["ok": true, "id": "chat-1"])
            }
            if r.httpMethod == "POST" && path.hasPrefix("/api/tasks/") && path.hasSuffix("/messages") {
                return answer(201, ["ok": true])
            }
            if r.httpMethod == "POST" && path.hasPrefix("/api/tasks/") && path.hasSuffix("/release") {
                return answer(200, ["ok": true])
            }
            if r.httpMethod == "POST" && path.hasPrefix("/api/tasks/") {
                let card = String(path.dropFirst("/api/tasks/".count))
                if failUpdateOnCard == card {
                    return answer(500, ["error": "simulated update failure"])
                }
                if body["push"] as? Bool == true && pushConflictOnCard == card {
                    return answer(409, ["error": "push conflict", "rule": conflictRule])
                }
                let prevStatus = (cardMeta[card]?["status"] as? String) ?? "todo"
                let newStatus = (ignoreStatusChangeOnCard == card) ? prevStatus : ((body["status"] as? String) ?? prevStatus)
                return answer(200, ["ok": true, "id": card, "status": newStatus])
            }
            return answer(404, ["error": "not found"])
        }
    }

    var requests: [URLRequest] { lock.withLock { log } }
    var count: Int { lock.withLock { log.count } }
    func bodies(at path: String) -> [[String: Any]] {
        lock.withLock {
            log.filter { $0.url?.path == path }
               .compactMap { try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any] }
        }
    }
    func client(_ passphrase: String? = "right") -> @Sendable () -> DasksBoardClient {
        let store = DasksPassphraseStore.memory(passphrase)
        return { DasksBoardClient(board: controlBoardURL, passphrases: store, transport: { r in self.handle(r) }) }
    }
}

private actor ControlCards {
    private(set) var shown: [CodexApprovalRequest] = []
    func ask(_ card: CodexApprovalRequest, _ answer: ConversationConfirmation) -> ConversationConfirmation {
        shown.append(card)
        return answer
    }
}

private func controlRefused(_ label: String, _ run: () async throws -> String) async throws -> String {
    let text: String
    do { text = try await run() } catch { return error.localizedDescription }
    throw CheckError.failed("dasks control: \(label) must be refused, got \(text)")
}

@MainActor func dasksControlCheck() async throws {
    let defaults = UserDefaults.standard
    let before = defaults.object(forKey: AgentWork.enabledKey)
    defer { if let before { defaults.set(before, forKey: AgentWork.enabledKey) } else { defaults.removeObject(forKey: AgentWork.enabledKey) } }
    defaults.set(true, forKey: AgentWork.enabledKey)

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-dasks-control-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    try expect(DasksRequests.isTaskID("darvis.t-voice-fix") && DasksRequests.isTaskID("a.t-1-2"), "valid task ids")
    try expect(!DasksRequests.isTaskID("../tasks") && !DasksRequests.isTaskID("darvis.voice") && !DasksRequests.isTaskID("darvis.t-"), "invalid task ids")

    let fakeToken = ["ghp", String(repeating: "Ab12", count: 9)].joined(separator: "_")
    let splitSecret = "api" + "_key: " + "Zx9" + "-long-secret-value-42"

    guard case .dasksDoing(let doingApp, let doingCard) = try ConversationTools.parse("dasks_doing", arguments: ["app": "Darvis", "card": "darvis.t-voice-fix"]),
          doingApp == "darvis", doingCard == "darvis.t-voice-fix" else {
        throw CheckError.failed("dasks control: dasks_doing parse")
    }
    guard case .dasksSteer(let captainSteer) = try ConversationTools.parse("dasks_steer", arguments: ["target": "captain", "text": "지금 테스트 먼저 끝내줘"]),
          captainSteer.target == .captain else {
        throw CheckError.failed("dasks control: steer captain parse")
    }
    guard case .dasksSteer(let cardSteer) = try ConversationTools.parse("dasks_steer", arguments: ["target": "DARVIS.T-VOICE-FIX", "text": "로그 레벨을 debug로 낮춰 줘"]),
          cardSteer.target == .card("darvis.t-voice-fix") else {
        throw CheckError.failed("dasks control: steer card parse")
    }
    guard case .dasksStop(let pauseDraft) = try ConversationTools.parse("dasks_stop_card", arguments: ["card": "darvis.t-voice-fix", "action": "pause", "reason": "긴급 이슈 먼저 처리"]),
          pauseDraft.action == .pause, pauseDraft.card == "darvis.t-voice-fix" else {
        throw CheckError.failed("dasks control: stop pause parse")
    }
    guard case .dasksStop(let cancelDraft) = try ConversationTools.parse("dasks_stop_card", arguments: ["card": "everest.t-sync", "action": "cancel", "reason": "방향이 바뀌었어요"]),
          cancelDraft.action == .cancel else {
        throw CheckError.failed("dasks control: stop cancel parse")
    }
    guard case .dasksReprioritize(let prioDraft) = try ConversationTools.parse(
        "dasks_reprioritize",
        arguments: ["card": "darvis.t-queued", "priority": "p0", "push": true, "pause_card": "darvis.t-voice-fix", "note": "출시 전 필수"]
    ), prioDraft.priority == .p0, prioDraft.push, prioDraft.pauseCard == "darvis.t-voice-fix" else {
        throw CheckError.failed("dasks control: reprioritize parse")
    }

    let invalidCalls: [(String, [String: Any])] = [
        ("dasks_doing", ["app": "../bad", "card": ""]),
        ("dasks_doing", ["app": "", "card": "not-a-card"]),
        ("dasks_steer", ["target": "not-a-card", "text": "안녕"]),
        ("dasks_steer", ["target": "captain", "text": "  "]),
        ("dasks_steer", ["target": "captain", "text": String(repeating: "가", count: 700)]),
        ("dasks_steer", ["target": "captain", "text": "키는 " + fakeToken]),
        ("dasks_steer", ["target": "captain", "text": splitSecret]),
        ("dasks_steer", ["target": "captain", "text": "bidi\u{202E}bad"]),
        ("dasks_stop_card", ["card": "bad", "action": "pause", "reason": "멈춰"]),
        ("dasks_stop_card", ["card": "darvis.t-1", "action": "kill", "reason": "멈춰"]),
        ("dasks_stop_card", ["card": "darvis.t-1", "action": "pause", "reason": "첫줄\n둘째줄"]),
        ("dasks_stop_card", ["card": "darvis.t-1", "action": "pause", "reason": String(repeating: "😀", count: 460)]),
        ("dasks_stop_card", ["card": "darvis.t-1", "action": "pause", "reason": fakeToken]),
        ("dasks_reprioritize", ["card": "darvis.t-1", "priority": "p9", "push": true, "pause_card": "", "note": ""]),
        ("dasks_reprioritize", ["card": "darvis.t-1", "priority": "p0", "push": "true", "pause_card": "", "note": ""]),
        ("dasks_reprioritize", ["card": "darvis.t-1", "priority": "p0", "push": 1, "pause_card": "", "note": ""]),
        ("dasks_reprioritize", ["card": "darvis.t-1", "priority": "p0", "push": false, "pause_card": "darvis.t-1", "note": ""]),
        ("dasks_reprioritize", ["card": "darvis.t-1", "priority": "p0", "push": false, "pause_card": "", "note": String(repeating: "😀", count: 460)]),
        ("dasks_reprioritize", ["card": "darvis.t-1", "priority": "p0", "push": false, "pause_card": "", "note": fakeToken])
    ]
    for (tool, args) in invalidCalls {
        _ = try await controlRefused("\(tool) invalid \(args.keys.sorted())") {
            _ = try ConversationTools.parse(tool, arguments: args)
            return "parsed"
        }
    }

    let board = ControlBoard()
    let cards = ControlCards()
    let tools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory")), dasksBoard: board.client())
    let doingText = try await tools.performConfirmed(.dasksDoing(app: "darvis", card: "darvis.t-voice-fix")) { await cards.ask($0, .accepted) }
    try expect(await cards.shown.isEmpty, "dasks_doing asks no confirmation card")
    try expect(doingText.contains("darvis.t-voice-fix") && doingText.contains("claude-1") && doingText.contains("swift test 실행") && !doingText.contains("everest.t-sync"),
               "dasks_doing filters by app and includes live steps (\(doingText))")

    for call in [ConversationToolCall.dasksSteer(captainSteer), .dasksSteer(cardSteer), .dasksStop(pauseDraft), .dasksReprioritize(prioDraft)] {
        guard let card = await tools.approval(for: call) else { throw CheckError.failed("dasks control: expected approval card for \(call)") }
        try expect(card.irreversible != nil && card.standing == nil && !card.offersStandingDecisions(conversation: true) && card.acceptsOnlyWholeDraft,
                   "irreversible whole-draft card without standing option")
        try card.validate()
    }

    let beforeDecline = board.count
    for (answer, expected) in [(ConversationConfirmation.declined, ConversationTools.declined), (.expired, ConversationTools.expired), (.stopped, ConversationTools.stopped)] {
        let out = try await tools.performConfirmed(.dasksSteer(captainSteer)) { await cards.ask($0, answer) }
        try expect(out == expected, "decline/expire/stop text")
    }
    try expect(board.count == beforeDecline, "declined/expired/stopped send zero requests")

    let steerCapOut = try await tools.performConfirmed(.dasksSteer(captainSteer)) { await cards.ask($0, .accepted) }
    try expect(steerCapOut == "Dasks 선장에게 지시를 보냈어요.", "captain steer reply (\(steerCapOut))")
    try expect(board.bodies(at: "/api/captain-chat").last?["text"] as? String == captainSteer.text, "captain-chat payload")

    board.expireNextWrite = true
    let steerCardOut = try await tools.performConfirmed(.dasksSteer(cardSteer)) { await cards.ask($0, .accepted) }
    try expect(steerCardOut == "darvis.t-voice-fix 카드에 지시 메시지를 등록했어요.", "card steer reply (\(steerCardOut))")
    let msgBodies = board.bodies(at: "/api/tasks/darvis.t-voice-fix/messages")
    try expect(msgBodies.last?["kind"] as? String == "fyi" && (msgBodies.last?["text"] as? String)?.contains(cardSteer.text) == true, "card message payload after 401 retry")

    let reqCountBeforePause = board.requests.count
    let pauseOut = try await tools.performConfirmed(.dasksStop(pauseDraft)) { await cards.ask($0, .accepted) }
    try expect(pauseOut.contains("darvis.t-voice-fix 카드를 보류(blocked-on-user)로 바꿨어요."), "pause reply (\(pauseOut))")
    let pausePaths = board.requests.dropFirst(reqCountBeforePause).compactMap { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" }
    let updateIdx = pausePaths.firstIndex(of: "POST /api/tasks/darvis.t-voice-fix")
    let releaseIdx = pausePaths.firstIndex(of: "POST /api/tasks/darvis.t-voice-fix/release")
    try expect(updateIdx != nil && releaseIdx != nil && updateIdx! < releaseIdx!, "pause updates status BEFORE release (\(pausePaths))")
    let relBody = board.bodies(at: "/api/tasks/darvis.t-voice-fix/release").last
    let updBody = board.bodies(at: "/api/tasks/darvis.t-voice-fix").last
    try expect(relBody?["force"] as? Bool == true && updBody?["status"] as? String == "blocked-on-user"
               && updBody?["job_end"] as? String == "run-voice-1"
               && (updBody?["needs_user"] as? String)?.contains(pauseDraft.reason) == true,
               "pause sets blocked-on-user + job_end fence and releases claim")

    let cancelOut = try await tools.performConfirmed(.dasksStop(cancelDraft)) { await cards.ask($0, .accepted) }
    try expect(cancelOut.contains("everest.t-sync 카드를 취소(cancelled)로 바꿨어요."), "cancel reply (\(cancelOut))")
    let cancelBody = board.bodies(at: "/api/tasks/everest.t-sync").last
    try expect(cancelBody?["status"] as? String == "cancelled" && cancelBody?["job_end"] as? String == "run-sync-2"
               && cancelBody?["expected_version"] as? Int == 2, "cancel sets status cancelled + job_end fence + expected_version")

    board.ignoreStatusChangeOnCard = "darvis.t-voice-fix"
    let reqBeforeStaleStop = board.requests.count
    let stalePauseErr = try await controlRefused("200 with unchanged status on pause") {
        try await tools.performConfirmed(.dasksStop(pauseDraft)) { await cards.ask($0, .accepted) }
    }
    board.ignoreStatusChangeOnCard = nil
    let staleReleases = board.requests.dropFirst(reqBeforeStaleStop).filter { $0.url?.path.hasSuffix("/release") == true }
    try expect(staleReleases.isEmpty && stalePauseErr.contains("보류되지 않았어요"), "unchanged 200 refuses without calling /release (\(stalePauseErr))")

    let swapOut = try await tools.performConfirmed(.dasksReprioritize(prioDraft)) { await cards.ask($0, .accepted) }
    try expect(swapOut == "darvis.t-voice-fix를 보류하고 darvis.t-queued 우선순위를 p0로 바꿨어요 (맨 앞으로 밀기 완료).", "reprioritize swap reply (\(swapOut))")
    let queuedBody = board.bodies(at: "/api/tasks/darvis.t-queued").last
    try expect(queuedBody?["priority"] as? String == "p0" && queuedBody?["push"] as? Bool == true, "reprioritize sent priority + push")

    board.pushConflictOnCard = "darvis.t-queued"
    board.conflictRule = "push"
    let noSwap = try DasksPriorityDraft(card: "darvis.t-queued", priority: "p1", push: true, pauseCard: "", note: "재조정")
    let fallbackOut = try await tools.performConfirmed(.dasksReprioritize(noSwap)) { await cards.ask($0, .accepted) }
    try expect(fallbackOut.contains("p1로 바꿨어요") && fallbackOut.contains("건너뜀"), "409 rule=push fallback keeps priority change (\(fallbackOut))")
    let fallbackBody = board.bodies(at: "/api/tasks/darvis.t-queued").last
    try expect(fallbackBody?["priority"] as? String == "p1" && fallbackBody?["push"] == nil, "409 retry drops push")

    board.conflictRule = "version-conflict"
    _ = try await controlRefused("non-push 409") {
        try await tools.performConfirmed(.dasksReprioritize(noSwap)) { await cards.ask($0, .accepted) }
    }
    board.pushConflictOnCard = nil

    let reqBeforeMissing = board.requests.count
    let badSwap = try DasksPriorityDraft(card: "darvis.t-missing", priority: "p0", push: true, pauseCard: "darvis.t-voice-fix", note: "")
    _ = try await controlRefused("missing target in swap") {
        try await tools.performConfirmed(.dasksReprioritize(badSwap)) { await cards.ask($0, .accepted) }
    }
    let missingSwapPosts = board.requests.dropFirst(reqBeforeMissing).filter { $0.httpMethod == "POST" }
    try expect(missingSwapPosts.isEmpty, "missing swap target sends zero POST writes to pauseCard")

    board.failUpdateOnCard = "darvis.t-queued"
    let partialErr = try await controlRefused("partial swap failure") {
        try await tools.performConfirmed(.dasksReprioritize(prioDraft)) { await cards.ask($0, .accepted) }
    }
    board.failUpdateOnCard = nil
    try expect(partialErr.contains("darvis.t-voice-fix는 이미 보류됐지만"), "partial swap failure tells Alex pauseCard was paused (\(partialErr))")

    let quiet = ControlBoard()
    let gated = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory2")), dasksBoard: quiet.client()) { _ in "ran" }
    let unasked = ControlCards()
    let writeCalls: [ConversationToolCall] = [.dasksSteer(captainSteer), .dasksStop(pauseDraft), .dasksReprioritize(prioDraft)]
    let mismatchCard = await gated.approval(for: .dasksSteer(cardSteer))
    for call in writeCalls {
        _ = try await controlRefused("plain perform \(call)") { try await gated.perform(call) }
        _ = try await controlRefused("ConversationTools.run \(call)") { try await ConversationTools.run(call) }
        _ = try await controlRefused("performApproved nil card \(call)") { try await gated.performApproved(call, pin: nil) }
        _ = try await controlRefused("performApproved mismatched card \(call)") { try await gated.performApproved(call, pin: nil, approved: mismatchCard) }
        _ = try await controlRefused("performConfirmed nil confirmer \(call)") { try await gated.performConfirmed(call, confirm: nil) }

        let own = await gated.approval(for: call)
        defaults.set(false, forKey: AgentWork.enabledKey)
        let offMsg = try await controlRefused("mode off \(call)") { try await gated.performConfirmed(call) { await unasked.ask($0, .accepted) } }
        try expect(offMsg == ConversationTools.dasksOffReply, "mode off message (\(offMsg))")
        _ = try await controlRefused("mode off at run time \(call)") { try await gated.performApproved(call, pin: nil, approved: own) }
        defaults.set(true, forKey: AgentWork.enabledKey)

        DarvisProfile.setGuestForTesting(true)
        _ = try await controlRefused("guest build \(call)") { try await gated.performConfirmed(call) { await unasked.ask($0, .accepted) } }
        _ = try await controlRefused("guest build at run time \(call)") { try await gated.performApproved(call, pin: nil, approved: own) }
        DarvisProfile.setGuestForTesting(nil)
    }
    try expect(await unasked.shown.isEmpty && quiet.count == 0, "all gated paths show no card and send zero requests (\(quiet.count))")
    print("DASKS_CONTROL_OK")
}
