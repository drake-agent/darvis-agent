import Foundation
import DarvisCore
import DarvisHost
@_spi(SelfTest) import DarvisUI

private func expect(_ ok: Bool, _ label: String) throws {
    if !ok { throw CheckError.failed("dasks create: \(label)") }
}

private let createBoardURL = URL(string: "http://board.test:4747")!

private final class CreateBoard: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    private var live: String?
    private var logins = 0
    private var queued: [(Int, String, [String: String])] = []

    func queue(_ code: Int, _ body: String, headers: [String: String] = [:]) { lock.withLock { queued.append((code, body, headers)) } }

    func handle(_ r: URLRequest) -> (Data, HTTPURLResponse) {
        lock.withLock {
            log.append(r)
            func answer(_ code: Int, _ body: String, _ headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
                (Data(body.utf8), HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: headers)!)
            }
            switch (r.httpMethod, r.url?.path) {
            case ("POST", "/api/session"):
                let body = (try? JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any]) ?? [:]
                guard body["passphrase"] as? String == "right" else { return answer(401, #"{"error":"wrong passphrase"}"#) }
                logins += 1
                let sid = "sid-\(logins)"
                live = sid
                return answer(200, #"{"ok":true,"csrf":"csrf-\#(sid)"}"#, ["Set-Cookie": "dasks_session=\(sid); Path=/; HttpOnly"])
            case ("POST", "/api/tasks"):
                guard let live, r.value(forHTTPHeaderField: "Cookie") == "dasks_session=\(live)",
                      r.value(forHTTPHeaderField: "x-dasks-csrf") == "csrf-\(live)" else { return answer(401, #"{"error":"login required"}"#) }
                if !queued.isEmpty {
                    let (code, body, headers) = queued.removeFirst()
                    if code == 401 { self.live = nil }
                    return answer(code, body, headers)
                }
                let n = log.filter { $0.url?.path == "/api/tasks" }.count
                return answer(201, #"{"id":"darvis.t-new-\#(n)","status":"todo"}"#)
            default: return answer(404, #"{"error":"not found"}"#)
            }
        }
    }
    var count: Int { lock.withLock { log.count } }
    var paths: [String] { lock.withLock { log.compactMap { $0.url?.path } } }
    var posts: [URLRequest] { lock.withLock { log.filter { $0.url?.path == "/api/tasks" } } }
    func client(_ passphrase: String? = "right") -> @Sendable () -> DasksBoardClient {
        let store = DasksPassphraseStore.memory(passphrase)
        return { DasksBoardClient(board: createBoardURL, passphrases: store, transport: { r in self.handle(r) }) }
    }
}

private actor CreateCards {
    private(set) var shown: [CodexApprovalRequest] = []
    func ask(_ card: CodexApprovalRequest, _ answer: ConversationConfirmation) -> ConversationConfirmation { shown.append(card); return answer }
}

private actor CreateDecisions {
    private(set) var all: [CodexApprovalDecision] = []
    func add(_ decision: CodexApprovalDecision) { all.append(decision) }
}

private func postBody(_ r: URLRequest) -> [String: String] {
    ((try? JSONSerialization.jsonObject(with: r.httpBody ?? Data())) as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
}

private func createRefused(_ label: String, _ run: () async throws -> String) async throws -> String {
    let text: String
    do { text = try await run() } catch { return error.localizedDescription }
    throw CheckError.failed("dasks create: \(label) must be refused, got \(text)")
}

@MainActor private func createSettle() async throws {
    for _ in 0..<40 { await Task.yield() }
    try await Task.sleep(for: .milliseconds(100))
    for _ in 0..<40 { await Task.yield() }
}

@MainActor func dasksCreateCheck() async throws {
    let defaults = UserDefaults.standard
    let before = defaults.object(forKey: AgentWork.enabledKey)
    defer { if let before { defaults.set(before, forKey: AgentWork.enabledKey) } else { defaults.removeObject(forKey: AgentWork.enabledKey) } }
    defaults.set(true, forKey: AgentWork.enabledKey)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-dasks-create-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let padded = ["project": " Darvis ", "title": "   음성으로 카드 만들기   ", "body": "통화에서 말로 카드를 만든다."]
    let korean = ["project": "everest", "title": "Halo 가족방 알림 정리",
                  "body": "\n  가족방 알림이 두 번 와요.\n둘째 줄: 엄마 폰에서만 그래요.\n\n- 셋째 줄 목록\n\t탭으로 들여쓴 줄  \n"]
    func call(_ arguments: [String: String]) throws -> ConversationToolCall { try ConversationTools.parse(DasksDraft.toolName, arguments: arguments) }
    guard case .dasksCreate(let first) = try call(padded), case .dasksCreate(let second) = try call(korean) else {
        throw CheckError.failed("dasks create: the tool parses to the create call")
    }
    try expect(first.project == "darvis" && first.title == "음성으로 카드 만들기" && first.body == "통화에서 말로 카드를 만든다.", "trimmed draft (\(first))")
    try expect(second.body == "가족방 알림이 두 번 와요.\n둘째 줄: 엄마 폰에서만 그래요.\n\n- 셋째 줄 목록\n\t탭으로 들여쓴 줄", "the body keeps its lines, trimmed at the ends")

    let board = CreateBoard()
    let cards = CreateCards()
    let tools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory")), dasksBoard: board.client())
    let keyTitle = "api" + "_key:", keyBody = "Zx9" + "-long-value-42"
    try expect(!DasksRequests.holdsSecret(keyTitle) && !DasksRequests.holdsSecret(keyBody), "each half alone passes the credential check")
    let awsName = "AWS_SECRET" + "_ACCESS_KEY", awsValue = "wJalrXUtnFEMI/K7MDENG/" + "bPxRfiCYEXAMPLEKEY"
    try expect(!DasksRequests.holdsSecret(awsName) && !DasksRequests.holdsSecret(awsValue), "the AWS name and value alone pass the credential check")
    let invalid: [[String: Any]] = [
        ["project": "darvis", "title": "x"], ["project": "darvis", "title": "x", "body": "", "kind": "bug"],
        ["project": "darvis", "title": "   ", "body": ""], ["project": "darvis", "title": "첫 줄\n둘째 줄", "body": ""],
        ["project": "darvis", "title": String(repeating: "가", count: 201), "body": ""],
        ["project": "darvis", "title": String(repeating: "😀", count: 101), "body": ""],
        ["project": "darvis", "title": "x", "body": String(repeating: "나", count: 3_001)],
        ["project": "../tasks", "title": "x", "body": ""], ["project": "Darvis Board", "title": "x", "body": ""],
        ["project": "darvis", "title": 7, "body": ""], ["project": "darvis", "title": "x", "body": "벨\u{7}소리"],
        ["project": "darvis", "title": "x\u{202E}y", "body": ""],
        ["project": "darvis", "title": keyTitle, "body": keyBody],
        ["project": "darvis", "title": awsName, "body": awsValue], ["project": "darvis", "title": "내 " + awsName, "body": "메모\n" + awsValue],
        ["project": "darvis", "title": awsName + " 교체하기", "body": "새 값은 " + awsValue + " 이에요."],
        ["project": "darvis", "title": "스테이징 토큰 정리", "body": String(repeating: "a1", count: 16) + " 지우기"]
    ]
    for arguments in invalid {
        _ = try await createRefused("\(arguments.keys.sorted()) \(String(describing: arguments["title"]).prefix(20))") {
            let parsed = try ConversationTools.parse(DasksDraft.toolName, arguments: arguments)
            return try await tools.performConfirmed(parsed) { await cards.ask($0, .accepted) }
        }
    }
    let secretText = try await createRefused("a split credential") {
        try await tools.performConfirmed(try call(["project": "darvis", "title": keyTitle, "body": keyBody])) { await cards.ask($0, .accepted) }
    }
    try expect(secretText.contains("인증키나 비밀번호"), "a split credential says why (\(secretText))")
    try expect(await cards.shown.isEmpty && board.count == 0, "refused drafts ask no card and send nothing (\(board.count))")
    try expect((try? call(["project": "darvis", "title": String(repeating: "가", count: 200), "body": String(repeating: "나", count: 3_000)])) != nil,
               "200 and 3,000 characters are allowed")
    try expect((try? call(["project": "darvis", "title": "Rotate the staging API key", "body": "Document the rotation procedure."])) != nil
               && (try? call(["project": "darvis", "title": "토큰 갱신 고치기", "body": "darvis.t-v2-p3-dasks 참고, https://github.com/example-org/darvis/pull/101"])) != nil,
               "a draft that only talks about keys is allowed")

    for draft in [first, second] {
        guard let card = await tools.approval(for: .dasksCreate(draft)) else { throw CheckError.failed("dasks create: a card is asked") }
        try expect(card.irreversible == DasksDraft.toolName && card.acceptsOnlyWholeDraft && card.standing == nil
                   && !card.offersStandingDecisions(conversation: true) && !CallApproval.offersStanding(card), "an irreversible card with no standing option")
        try expect(card.command == draft.shown && card.command?.contains("프로젝트: \(draft.project)\n제목: \(draft.title)\n") == true
                   && card.command?.hasSuffix(draft.body) == true, "the command shows project, title and the whole body (\(card.command ?? ""))")
        try card.validate()
    }

    let closed: [(ConversationConfirmation, String)] = [(.declined, ConversationTools.declined), (.expired, ConversationTools.expired), (.stopped, ConversationTools.stopped)]
    for (answer, text) in closed {
        let result = try await tools.performConfirmed(.dasksCreate(first)) { await cards.ask($0, answer) }
        try expect(result == text, "\(answer) returns its text (\(result))")
    }
    try expect(board.count == 0, "decline, expiry and Stop send nothing (\(board.count))")

    for draft in [first, second] {
        let before = board.posts.count
        let result = try await tools.performConfirmed(.dasksCreate(draft)) { await cards.ask($0, .accepted) }
        let sent = board.posts
        try expect(sent.count == before + 1, "one POST per accept (\(sent.count - before))")
        let request = sent[sent.count - 1], body = postBody(request), accepted = await cards.shown.last
        try expect(Set(body.keys) == ["goal", "title", "body"] && body["goal"] == draft.project && body["title"] == draft.title && body["body"] == draft.body
                   && accepted?.command == draft.shown, "the POST carries exactly the accepted draft (\(body))")
        try expect(request.httpMethod == "POST" && request.url == createBoardURL.appendingPathComponent("api/tasks")
                   && request.value(forHTTPHeaderField: "Cookie")?.hasPrefix("dasks_session=sid-") == true
                   && request.value(forHTTPHeaderField: "x-dasks-csrf")?.hasPrefix("csrf-sid-") == true
                   && request.value(forHTTPHeaderField: "Origin") == "http://board.test:4747"
                   && request.value(forHTTPHeaderField: "X-Goalboard-Actor") == "user", "session, CSRF, Origin and actor headers")
        try expect(result == "카드를 만들었어요: darvis.t-new-\(sent.count)", "the result is what Darvis says (\(result))")
    }
    try await dasksCreateCodexCheck(root, first: first, second: second)

    let answers = CreateBoard()
    let client = answers.client()()
    func said() async throws -> String { try await ConversationTools.dasksCreateText(first, client: client) }
    answers.queue(200, #"{"id":"darvis.t-old","status":"todo"}"#, headers: ["X-Dasks-Replayed": "darvis.t-old"])
    try expect(try await said() == "이미 만든 카드예요: darvis.t-old", "a replayed create names the first card")
    answers.queue(202, #"{"intake":"idea","goal":"darvis","open_todo":40,"limit":40,"idea":{"id":"idea-17","title":"x"}}"#)
    try expect(try await said() == "할 일이 꽉 차서 아이디어로 넣었어요: idea-17", "a full todo list files an idea")
    answers.queue(500, #"{"error":"disk full"}"#)
    try expect(try await createRefused("500") { try await said() } == DasksBoardError.refused(500, "disk full").message, "a 500 is the board error text")
    answers.queue(200, #"{"id":"darvis.t-old"}"#, headers: ["X-Dasks-Replayed": "  "])
    try expect(try await createRefused("a 200 with a blank replay header") { try await said() }.contains("(200)"), "a blank replay header is an error")
    answers.queue(201, #"{"status":"todo"}"#)
    try expect(try await createRefused("a 201 without an id") { try await said() }.contains("(201)"), "an answer without an id is an error")
    let posted = answers.posts.count
    answers.queue(401, #"{"error":"login required"}"#)
    try expect(try await said() == "카드를 만들었어요: darvis.t-new-\(posted + 2)", "a 401 logs in once and posts again")
    try expect(Array(answers.paths.suffix(3)) == ["/api/tasks", "/api/session", "/api/tasks"], "401 → one login → one more POST (\(answers.paths.suffix(3)))")
    let twice = answers.posts.count
    answers.queue(401, #"{"error":"login required"}"#)
    answers.queue(401, #"{"error":"login required"}"#)
    try expect(try await createRefused("401 twice") { try await said() } == DasksBoardError.notLoggedIn.message, "a second 401 is the login-needed text")
    try expect(answers.posts.count == twice + 2, "never a third POST (\(answers.posts.count - twice))")
    let none = CreateBoard()
    let noLogin = try await createRefused("no passphrase") { try await ConversationTools.dasksCreateText(first, client: none.client(nil)()) }
    try expect(noLogin == DasksBoardError.notLoggedIn.message && none.count == 0, "no saved passphrase: the login-needed text, no request")
    let wrong = CreateBoard()
    _ = try await createRefused("a wrong passphrase") { try await ConversationTools.dasksCreateText(first, client: wrong.client("wrong")()) }
    try expect(wrong.posts.isEmpty, "a failed login posts nothing")

    let quiet = CreateBoard()
    let gated = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory2")), dasksBoard: quiet.client()) { _ in "ran" }
    let unasked = CreateCards()
    _ = try await createRefused("the plain run") { try await gated.perform(.dasksCreate(first)) }
    _ = try await createRefused("ConversationTools.run") { try await ConversationTools.run(.dasksCreate(first)) }
    _ = try await createRefused("performApproved with no card") { try await gated.performApproved(.dasksCreate(first), pin: nil) }
    let otherCard = await gated.approval(for: .dasksCreate(second))
    _ = try await createRefused("a card for another draft") { try await gated.performApproved(.dasksCreate(first), pin: nil, approved: otherCard) }
    _ = try await createRefused("no confirmer") { try await gated.performConfirmed(.dasksCreate(first), confirm: nil) }
    let ownCard = await gated.approval(for: .dasksCreate(first))
    defaults.set(false, forKey: AgentWork.enabledKey)
    let offText = try await createRefused("mode off") { try await gated.performConfirmed(.dasksCreate(first)) { await unasked.ask($0, .accepted) } }
    _ = try await createRefused("mode off at run time") { try await gated.performApproved(.dasksCreate(first), pin: nil, approved: ownCard) }
    defaults.set(true, forKey: AgentWork.enabledKey)
    try expect(offText == ConversationTools.dasksOffReply, "mode off says why (\(offText))")
    DarvisProfile.setGuestForTesting(true)
    _ = try await createRefused("a guest build") { try await gated.performConfirmed(.dasksCreate(first)) { await unasked.ask($0, .accepted) } }
    _ = try await createRefused("a guest build at run time") { try await gated.performApproved(.dasksCreate(first), pin: nil, approved: ownCard) }
    DarvisProfile.setGuestForTesting(nil)
    try expect(await unasked.shown.isEmpty && quiet.count == 0, "no card and no request on the unconfirmed paths (\(quiet.count))")

    try await dasksCreateHostCheck(root, first: first, second: second)
    print("DASKS_CREATE_OK")
}

private func dasksCreateCodexCheck(_ root: URL, first: DasksDraft, second: DasksDraft) async throws {
    let board = CreateBoard()
    let replies = root.appendingPathComponent("codex-replies.log")
    let argumentsFile = root.appendingPathComponent("codex-arguments.json")
    let arguments = [first, second].map { ["project": $0.project, "title": "  \($0.title)  ", "body": $0.body] }
    try JSONSerialization.data(withJSONObject: arguments).write(to: argumentsFile)
    let script = root.appendingPathComponent("fake-luna-dasks-create")
    let source = #"""
    #!/usr/bin/python3
    import json, sys
    ARGS = json.load(open("ARGSPATH"))
    REPLIES = "REPLIESPATH"
    def out(m): print(json.dumps(m, ensure_ascii=False), flush=True)
    thread, turns, waiting = "fake-thread", 0, {}
    while True:
        line = sys.stdin.readline()
        if not line: sys.exit(0)
        value = json.loads(line)
        method = value.get("method")
        if method == "initialized": continue
        if "id" in value and "method" not in value:
            turn = waiting.pop(value["id"], None)
            if turn:
                with open(REPLIES, "a") as f: f.write(json.dumps(value, ensure_ascii=False) + "\n")
                body = {"type": "agentMessage", "id": "item-%s" % turn, "text": "답변"}
                for name in ("item/started", "item/completed"):
                    out({"method": name, "params": {"threadId": thread, "turnId": turn, "item": body}})
                out({"method": "turn/completed", "params": {"threadId": thread, "turn": {"id": turn, "status": "completed"}}})
            continue
        if method == "initialize": result = {}
        elif method == "config/read": result = {"config": {"mcp_servers": {}}}
        elif method == "model/list": result = {"data": [{"id": "gpt-6-luna", "supportedReasoningEfforts": [{"reasoningEffort": "low"}]}]}
        elif method == "thread/start": result = {"model": value["params"]["model"], "modelProvider": "openai", "runtimeWorkspaceRoots": [], "thread": {"id": thread}}
        elif method == "mcpServerStatus/list": result = {"data": []}
        elif method == "turn/start":
            turns += 1
            result = {"turn": {"id": "fake-turn-%d" % turns}}
        else:
            out({"id": value["id"], "result": {}})
            continue
        out({"id": value["id"], "result": result})
        if method == "turn/start":
            turn, request = "fake-turn-%d" % turns, 900 + turns
            waiting[request] = turn
            out({"id": request, "method": "item/tool/call", "params": {"threadId": thread, "turnId": turn, "callId": "call-%d" % turns,
                 "namespace": None, "tool": "dasks_create_card", "arguments": ARGS[(turns - 1) % len(ARGS)]}})
    """#.replacingOccurrences(of: "ARGSPATH", with: argumentsFile.path).replacingOccurrences(of: "REPLIESPATH", with: replies.path)
    try Data(source.utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let tools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("codex-memory")), dasksBoard: board.client())
    let server = CodexConversationServer(executable: script, tools: tools, logDirectory: root)
    let cards = CreateCards()
    func lines() -> [[String: Any]] {
        ((try? String(contentsOf: replies, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }
    func replyText(_ line: [String: Any]?) -> (text: String, ok: Bool) {
        let result = line?["result"] as? [String: Any] ?? [:]
        return (((result["contentItems"] as? [[String: Any]])?.first?["text"] as? String) ?? "", result["success"] as? Bool ?? false)
    }
    do {
        for (index, draft) in [first, second].enumerated() {
            _ = try await ConversationTools.$confirmation.withValue({ card in await cards.ask(card, .accepted) }) {
                try await server.turn(chain: UUID(), prompt: "이걸 카드로 만들어 줘", history: [], effort: "low", onDelta: { _ in })
            }
            let posts = board.posts
            try expect(posts.count == index + 1, "Codex path: one POST per accept (\(posts.count))")
            let request = posts[posts.count - 1], body = postBody(request), shown = await cards.shown.last?.command
            try expect(body == ["goal": draft.project, "title": draft.title, "body": draft.body] && shown == draft.shown,
                       "Codex path: the POST is the accepted card (\(body))")
            try expect(request.value(forHTTPHeaderField: "X-Goalboard-Actor") == "user" && request.value(forHTTPHeaderField: "x-dasks-csrf") != nil,
                       "Codex path: signed as Alex")
            let reply = replyText(lines().last)
            try expect(reply.ok && reply.text == "카드를 만들었어요: darvis.t-new-\(index + 1)", "Codex path: the tool result (\(reply.text))")
        }
        _ = try? await server.turn(chain: UUID(), prompt: "이걸 카드로 만들어 줘", history: [], effort: "low", onDelta: { _ in })
        let refused = replyText(lines().last)
        try expect(lines().count == 3 && !refused.ok && board.posts.count == 2, "Codex path: a missing approval refuses with no request (\(refused.text))")
        await server.stop()
    } catch {
        await server.stop()
        throw error
    }
}

@MainActor private func dasksCreateHostCheck(_ root: URL, first: DasksDraft, second: DasksDraft) async throws {
    let board = CreateBoard()
    let tools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("host-memory")), dasksBoard: board.client())
    let conversation = LocalConversation(responder: { prompt, _, _, _ in
        let text = try await tools.performConfirmed(.dasksCreate(prompt.contains("everest") ? second : first), confirm: ConversationTools.confirmation)
        return ConversationTools.ran(text) ? "네, 만들었어요." : text
    }, weather: { _ in throw DarvisError.invalidRequest })
    let store = try TaskStore(directory: root.appendingPathComponent("store"))
    let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], conversation: conversation,
                          approvalDirectory: root.appendingPathComponent("support"))
    func pending(_ id: UUID) async throws -> TaskRecord {
        let record = try await SelfTest.waitStore(store, id) { $0.status == .awaitingApproval || $0.status.isTerminal }
        try expect(record.status == .awaitingApproval && record.pendingApproval != nil, "the host shows a card (\(record.status))")
        return record
    }
    func stillPending(_ record: TaskRecord, _ label: String) async throws {
        let now = await store.get(record.id)
        try expect(now?.status == .awaitingApproval && now?.pendingApproval?.id == record.pendingApproval?.id
                   && now?.pendingApproval?.proposalDigest == record.pendingApproval?.proposalDigest && (now?.approvalHistory ?? []).isEmpty
                   && board.count == 0, "\(label): refused, the same card still waits, no request (\(board.count))")
    }

    let run = try await host.submit(.init(kind: .conversation, prompt: "darvis에 음성 카드 만들기 카드 하나 만들어 줘", target: "Darvis"))
    let waiting = try await pending(run.id)
    let card = waiting.pendingApproval!
    try expect(card.acceptsOnlyWholeDraft && card.command == first.shown && card.standing == nil, "the host's card is the whole draft")
    var plain = CodexApprovalSubmission(approval: card, decision: .accept)
    _ = try await createRefused("an accept not from the whole-draft form") { try await host.decideApproval(run.id, submission: plain).result ?? "" }
    try await stillPending(waiting, "not the whole-draft form")
    var spoken = CodexApprovalSubmission(approval: card, decision: .accept, spoken: true)
    spoken.wholeDraft = true
    let spokenText = try await createRefused("a spoken accept") { try await host.decideApproval(run.id, submission: spoken).result ?? "" }
    try expect(spokenText.contains("Mac 화면의 확인 카드"), "a refused accept says where to accept (\(spokenText))")
    try await stillPending(waiting, "spoken")
    plain.wholeDraft = true
    let rpc = try await HostRPC.handle(try JSONEncoder().encode(HostCall.decideApproval(taskID: run.id, submission: plain)), client: host)
    guard case .failure = try JSONDecoder().decode(HostReply.self, from: rpc) else {
        throw CheckError.failed("dasks create: a paired device's whole-draft claim is refused")
    }
    try await stillPending(waiting, "a paired device")

    let phoneCalls = CreateDecisions()
    let endpoint = try PairingEndpoint(host: "localhost", port: 1, name: "test", identity: UUID(), secret: Data(repeating: 0, count: 32))
    let phone = DarvisViewModel(client: RemoteClient(endpoint: endpoint, transport: { bytes, _ in
        if case .decideApproval(_, let submission)? = try? JSONDecoder().decode(HostCall.self, from: bytes) { await phoneCalls.add(submission.decision) }
        return try await HostRPC.handle(bytes, client: host)
    }))
    phone.isConnected = true
    phone.tasks = [waiting]
    phone.decideApproval(task: waiting, decision: .accept, wholeDraft: true)
    try await createSettle()
    let phoneSent = await phoneCalls.all
    try expect(phoneSent.isEmpty && phone.errorMessage == DarvisViewModel.wholeDraftOnlyLine, "the phone sends no accept (\(phone.errorMessage ?? "-"))")
    try await stillPending(waiting, "the phone's accept")
    phone.decideApproval(task: waiting, decision: .decline, wholeDraft: true)
    let declined = try await SelfTest.waitStore(store, run.id) { $0.status.isTerminal }
    let phoneDecided = await phoneCalls.all
    try expect(phoneDecided == [.decline] && declined.result == ConversationTools.declined && board.count == 0,
               "the phone's decline works after the refused accepts (\(declined.result ?? "-"))")

    let next = try await host.submit(.init(kind: .conversation, prompt: "everest에 알림 정리 카드 만들어 줘", target: "Darvis"))
    let waiting2 = try await pending(next.id)
    let mac = DarvisViewModel(client: host)
    mac.isConnected = true
    mac.tasks = [waiting2]
    mac.decideApproval(task: waiting2, decision: .accept)
    try await createSettle()
    try await stillPending(waiting2, "the call window's accept")
    mac.decideApproval(task: waiting2, decision: .accept, wholeDraft: true)
    let made = try await SelfTest.waitStore(store, next.id) { $0.status.isTerminal }
    let posts = board.posts
    try expect(posts.count == 1 && postBody(posts[0]) == ["goal": second.project, "title": second.title, "body": second.body],
               "the whole-draft accept makes exactly one POST (\(posts.count))")
    try expect(made.result == "카드를 만들었어요: darvis.t-new-1\n네, 만들었어요.", "Darvis says the new id even when the model left it out (\(made.result ?? "-"))")
}
