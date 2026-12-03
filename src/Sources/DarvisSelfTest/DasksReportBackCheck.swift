import Foundation
import DarvisCore
import DarvisHost

private func expect(_ ok: Bool, _ label: String) throws {
    if !ok { throw CheckError.failed("dasks report-back: \(label)") }
}

private let reportBoardURL = URL(string: "http://board.test:4747")!

private final class ReportBoard: @unchecked Sendable {
    private let lock = NSLock()
    private var made = 0
    private var nextCreate: (Int, String)?
    private var rows: [[String: Any]] = []
    private(set) var reads = 0
    var failReads = false

    func setCards(_ cards: [[String: Any]]) { lock.withLock { rows = cards } }
    func queueCreate(_ code: Int, _ body: String) { lock.withLock { nextCreate = (code, body) } }
    var readCount: Int { lock.withLock { reads } }

    func handle(_ r: URLRequest) -> (Data, HTTPURLResponse) {
        lock.withLock {
            func answer(_ code: Int, _ body: Data, _ headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
                (body, HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: headers)!)
            }
            switch (r.httpMethod ?? "GET", r.url?.path) {
            case ("POST", "/api/session"):
                return answer(200, Data(#"{"ok":true,"csrf":"c1"}"#.utf8), ["Set-Cookie": "dasks_session=s1; Path=/; HttpOnly"])
            case ("POST", "/api/tasks"):
                if let (code, body) = nextCreate { nextCreate = nil; return answer(code, Data(body.utf8)) }
                made += 1
                return answer(201, Data(#"{"id":"darvis.t-made-\#(made)","status":"todo"}"#.utf8))
            case ("GET", "/api/tasks"):
                reads += 1
                if failReads { return answer(503, Data(#"{"error":"down"}"#.utf8)) }
                return answer(200, (try? JSONSerialization.data(withJSONObject: ["tasks": rows])) ?? Data())
            default: return answer(404, Data(#"{"error":"not found"}"#.utf8))
            }
        }
    }

    func client() -> DasksBoardClient {
        DasksBoardClient(board: reportBoardURL, passphrases: .memory("right"), transport: { r in self.handle(r) })
    }
}

private actor Told {
    private(set) var posts: [(UUID, String)] = []
    private(set) var notices: [String] = []
    func post(_ id: UUID, _ text: String) { posts.append((id, text)) }
    func notice(_ text: String) { notices.append(text) }
}

@MainActor func dasksReportBackCheck() async throws {
    let defaults = UserDefaults.standard
    let before = defaults.object(forKey: AgentWork.enabledKey)
    defer { if let before { defaults.set(before, forKey: AgentWork.enabledKey) } else { defaults.removeObject(forKey: AgentWork.enabledKey) } }
    defaults.set(true, forKey: AgentWork.enabledKey)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-dasks-report-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let tasks = try TaskStore(directory: root.appendingPathComponent("tasks"))
    let asked = try await tasks.submit(TaskRequest(kind: .conversation, prompt: "이거 카드로 만들어 줘", target: "Darvis"))
    _ = try await tasks.update(asked.id, generation: asked.generation, status: .completed, result: "카드를 만들었어요")

    let board = ReportBoard()
    let told = Told()
    let clock = Clock()
    func makeWatch() -> DasksReportWatch {
        DasksReportWatch(store: DasksWatchStore(directory: root.appendingPathComponent("support")),
                         read: { try? await board.client().cards() },
                         post: { id, text, line in
                             await told.post(id, text)
                             return (try? await tasks.appendNote(id, text: text, messageID: line)) ?? false
                         },
                         notify: { text in await told.notice(text) }, now: { clock.now })
    }
    let watch = makeWatch()
    let firstTools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory")),
                                       dasksBoard: { board.client() }, dasksWatches: watch)
    func create(_ title: String, turn: UUID?, with tools: ConversationTools? = nil) async throws -> String {
        let tools = tools ?? firstTools
        guard case .dasksCreate(let draft) = try ConversationTools.parse(DasksDraft.toolName,
                                                                         arguments: ["project": "darvis", "title": title, "body": "본문"]) else {
            throw CheckError.failed("dasks report-back: the create tool parses")
        }
        return try await ConversationTurn.$id.withValue(turn) {
            try await tools.performConfirmed(.dasksCreate(draft)) { _ in .accepted }
        }
    }

    try expect(try await create("결과 알려주기", turn: asked.id) == "카드를 만들었어요: darvis.t-made-1", "the card is made")
    _ = try await create("턴 밖에서", turn: nil)
    board.queueCreate(202, #"{"intake":"idea","goal":"darvis","idea":{"id":"idea-9","title":"x"}}"#)
    _ = try await create("아이디어로", turn: asked.id)
    let stored = await DasksWatchStore(directory: root.appendingPathComponent("support")).state().watches
    try expect(stored.map(\.card) == ["darvis.t-made-1"] && stored.first?.turn == asked.id,
               "only the card made in a turn is watched, not the turnless one or the idea (\(stored.map(\.card)))")

    board.setCards([["id": "darvis.t-made-1", "title": "Report back", "title_ko": "결과 알려주기", "status": "doing"],
                    ["id": "darvis.t-other", "title": "Other", "status": "done", "result": "남의 카드"]])
    await watch.tick(force: true)
    try expect(await told.posts.isEmpty && board.readCount == 1, "no end state, no line; an unwatched done card is silent")

    let pr = "https://github.com/example-org/darvis/pull/900"
    board.setCards([["id": "darvis.t-made-1", "title": "Report back", "title_ko": "결과 알려주기", "status": "review", "pr": pr]])
    await watch.tick(force: true)
    await watch.tick(force: true)
    var posts = await told.posts
    try expect(posts.count == 1 && posts[0].0 == asked.id && posts[0].1.contains("PR이 올라왔어요") && posts[0].1.contains(pr),
               "review with a PR: exactly one line, to the turn that asked (\(posts.map(\.1)))")

    let readsBefore = board.readCount
    await watch.tick()
    try expect(board.readCount == readsBefore, "no read inside the poll interval")

    let relaunched = makeWatch()
    board.setCards([["id": "darvis.t-made-1", "title": "Report back", "title_ko": "결과 알려주기", "status": "review", "pr": pr]])
    await relaunched.tick(force: true)
    try expect(await told.posts.count == 1, "a restart does not tell the review line again")

    board.failReads = true
    await relaunched.tick(force: true)
    try expect(await told.posts.count == 1, "a failed read tells nothing")
    board.failReads = false

    board.setCards([["id": "darvis.t-made-1", "title": "Report back", "title_ko": "결과 알려주기", "status": "done",
                     "result": "Darvis가 결과를 대화로 알려줘요", "pr": pr]])
    await relaunched.tick(force: true)
    await relaunched.tick(force: true)
    posts = await told.posts
    try expect(posts.count == 2 && posts[1].1.contains("끝났어요") && posts[1].1.contains("Darvis가 결과를 대화로 알려줘요") && posts[1].1.contains(pr),
               "done: one line with the result and the PR (\(posts.map(\.1)))")
    try expect(await told.notices == posts.map(\.1), "each line also goes to the notch, once")
    try expect(await DasksWatchStore(directory: root.appendingPathComponent("support")).state().watches.isEmpty, "done ends the watch")
    let shown = await tasks.get(asked.id)?.messages.filter { $0.role == .system }.map(\.text) ?? []
    try expect(shown == posts.map(\.1), "both lines are in the finished conversation record (\(shown))")
    let readsAfterEnd = board.readCount
    await relaunched.tick(force: true)
    try expect(board.readCount == readsAfterEnd, "no watch left, no board read")

    let relaunchedTools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory")),
                                            dasksBoard: { board.client() }, dasksWatches: relaunched)
    _ = try await create("막힐 카드", turn: asked.id, with: relaunchedTools)
    board.setCards([["id": "darvis.t-made-3", "title": "Blocked", "title_ko": "막힐 카드", "status": "blocked-on-user"]])
    await relaunched.tick(force: true)
    await relaunched.tick(force: true)
    board.setCards([["id": "darvis.t-made-3", "title": "Blocked", "title_ko": "막힐 카드", "status": "cancelled"]])
    await relaunched.tick(force: true)
    posts = await told.posts
    try expect(posts.count == 4 && posts[2].1.contains("막혔어요") && posts[3].1.contains("취소됐어요"),
               "blocked and cancelled: one line each (\(posts.suffix(2).map(\.1)))")

    try expect(DasksReportBack.end(of: DasksCard(id: "x", title: "t", status: "todo", specState: "blocked")) == .blocked,
               "a Spec block reads as blocked")
    try expect(DasksReportBack.end(of: DasksCard(id: "x", title: "t", status: "todo", specState: "ready")) == nil, "a ready todo card is not an end")

    let failing = FailingWrites()
    let shaky = DasksReportWatch(store: DasksWatchStore(directory: root.appendingPathComponent("shaky"), writer: { data, url in
                                     if failing.on { throw CocoaError(.fileWriteOutOfSpace) }
                                     try data.write(to: url, options: .atomic)
                                 }),
                                 read: { try? await board.client().cards() },
                                 post: { id, text, line in (try? await tasks.appendNote(id, text: text, messageID: line)) ?? false },
                                 notify: { text in await told.notice(text) }, now: { clock.now })
    await shaky.watch(card: "darvis.t-shaky", turn: asked.id)
    board.setCards([["id": "darvis.t-shaky", "title": "Shaky", "title_ko": "흔들린 카드", "status": "done", "result": "됐어요"]])
    let noticesBefore = await told.notices.count
    failing.on = true
    await shaky.tick(force: true)
    try expect(await told.notices.count == noticesBefore, "a failed mark tells the notch nothing yet")
    failing.on = false
    await shaky.tick(force: true)
    await shaky.tick(force: true)
    let shakyLines = await tasks.get(asked.id)?.messages.filter { $0.role == .system && $0.text.contains("흔들린 카드") } ?? []
    let noticesAfter = await told.notices.count
    try expect(shakyLines.count == 1 && noticesAfter == noticesBefore + 1,
               "after the retry: one conversation line, one notch line (\(shakyLines.count))")

    let twinA = try await create("릴리스 점검", turn: asked.id, with: relaunchedTools)
    let twinB = try await create("릴리스 점검", turn: asked.id, with: relaunchedTools)
    let twinIDs = [twinA, twinB].map { String($0.split(separator: " ").last ?? "") }
    try expect(twinIDs[0] != twinIDs[1], "two different cards (\(twinIDs))")
    board.setCards(twinIDs.map { ["id": $0, "title": "Release check", "title_ko": "릴리스 점검", "status": "cancelled"] })
    await relaunched.tick(force: true)
    let twinLines = await tasks.get(asked.id)?.messages.filter { $0.role == .system && $0.text == "Dasks 카드가 취소됐어요: 릴리스 점검" } ?? []
    try expect(twinLines.count == 2, "two cards with the same line text keep a line each (\(twinLines.count))")

    let secretLine = DasksReportBack.line(DasksCard(id: "x", title: "t", status: "done", result: "token: ghp_" + String(repeating: "a", count: 36)), .done)
    try expect(!secretLine.contains("ghp_"), "a secret-looking result stays out of the line")

    let banner = DasksReportBack.banner(posts[1].1)
    try expect(banner.title == "Dasks 카드가 끝났어요: 결과 알려주기" && banner.body == "Darvis가 결과를 대화로 알려줘요\n\(pr)",
               "the banner splits title and body (\(banner))")
    try expect(DasksReportBack.banner("한 줄").body.isEmpty, "a one-line report has an empty banner body")

    try expect(DasksReportBack.notificationOptions.isSuperset(of: [.provisional, .alert, .sound]),
               "the banner asks for provisional, alert and sound (\(DasksReportBack.notificationOptions.rawValue))")

    print("dasks report-back: OK (notification options, two cards same text, spec block, retry after failed write, banner, watch on create, PR/done/blocked/cancelled once each, restart, failed read, unwatched, idea, no turn)")
}

private final class FailingWrites: @unchecked Sendable {
    var on = false
}

private final class Clock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}
