import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

func chatStatusCardCheck() async throws {
    try dasksChatCardCheck()
    try await dasksBoardRereadCheck()
    try await macStatusCardCheck()
    try await macStatusWireCheck()
    try await macStatusRealReadCheck()
    print("CHAT_STATUS_CARDS_OK")
}

private let chatBoard = URL(string: "http://100.64.0.1:4747")!

private func dasksChatCardCheck() throws {
    let cases: [(DasksCard, DasksChatCard.Step?, String, Bool)] = [
        (DasksCard(id: "darvis.t-a", title: "A", status: "todo"), .spec, "스펙", false),
        (DasksCard(id: "darvis.t-b", title: "B", status: "todo", specState: "blocked"), .spec, "막힘", false),
        (DasksCard(id: "darvis.t-c", title: "C", status: "doing", claimedBy: "human-claude@studio"), .build, "빌드", false),
        (DasksCard(id: "darvis.t-d", title: "D", status: "review", pr: "https://github.com/example-org/darvis/pull/12", prDraft: true), .pr, "PR", false),
        (DasksCard(id: "darvis.t-d2", title: "D2", status: "review"), .pr, "PR", false),
        (DasksCard(id: "darvis.t-e", title: "E", status: "review", pr: "https://github.com/example-org/darvis/pull/13"), .review, "리뷰", false),
        (DasksCard(id: "darvis.t-f", title: "F", status: "done"), nil, "끝", true),
        (DasksCard(id: "darvis.t-g", title: "G", status: "cancelled"), nil, "취소", false),
    ]
    for (card, lit, stage, finished) in cases {
        guard let shown = PhoneChatStatusCards.dasksCard(card, board: chatBoard) else { throw CheckError.failed("dasks: \(card.status) shows a card") }
        try require(shown.lit == lit && shown.stage == stage && shown.finished == finished,
                    "dasks: \(card.status)\(card.specState.map { " (\($0))" } ?? "")\(card.pr == nil ? "" : card.prDraft ? " draft PR" : " ready PR") lights \(lit?.word ?? "nothing"), says \(stage)")
    }
    let done = PhoneChatStatusCards.dasksCard(cases[6].0, board: chatBoard)!
    try require(DasksChatCard.Step.allCases.allSatisfy(done.isDone), "dasks: done marks all four steps done")
    let cancelled = PhoneChatStatusCards.dasksCard(cases[7].0, board: chatBoard)!
    try require(!DasksChatCard.Step.allCases.contains(where: cancelled.isDone), "dasks: cancelled marks no step done")
    let review = PhoneChatStatusCards.dasksCard(cases[5].0, board: chatBoard)!
    try require(review.isDone(.spec) && review.isDone(.build) && review.isDone(.pr) && !review.isDone(.review), "dasks: steps before the lit one are done")
    try require(review.prNumber == 13 && PhoneChatStatusCards.dasksCard(cases[0].0, board: chatBoard)?.prNumber == nil,
                "dasks: PR number from the PR link, none without a PR")
    try require(PhoneChatStatusCards.dasksCard(DasksCard(id: "darvis.t-x", title: "X", status: "blocked-on-user"), board: chatBoard) == nil,
                "dasks: a status outside the five shows no card")

    let titled = DasksCard(id: "darvis.t-search-tidy", title: "Search tidy", titleKo: "검색 화면 정리", status: "doing", claimedBy: "wake-runner@studio") // copy:fixture
    let blankKo = DasksCard(id: "darvis.t-blank-ko", title: "Plain", titleKo: "  ", status: "todo", claimedBy: " ")
    let board = Dictionary(uniqueKeysWithValues: (cases.map(\.0) + [titled, blankKo]).map { ($0.id, $0) })

    let answer = "darvis.t-search-tidy 카드는 빌드 중이고, darvis.t-e도 리뷰 중이에요. 다시 darvis.t-search-tidy." // copy:fixture
    let shown = PhoneChatStatusCards.dasksCards(answer: answer, board: board, estate: true, boardURL: chatBoard)
    try require(shown.map(\.id) == ["darvis.t-search-tidy", "darvis.t-e"], "dasks: one card per distinct listed id, in order of first mention")
    let first = shown[0]
    try require(first.title == "검색 화면 정리" && first.claimedBy == "wake-runner@studio" && first.stage == "빌드",
                "dasks: the card carries titleKo, the claim holder and the stage word")
    try require(first.page?.absoluteString == "http://100.64.0.1:4747/#/card/darvis.t-search-tidy", "dasks: 보드 열기 opens the card's board page")
    let plain = PhoneChatStatusCards.dasksCards(answer: "darvis.t-blank-ko", board: board, estate: true, boardURL: chatBoard)
    try require(plain.first?.title == "Plain" && plain.first?.claimedBy == nil, "dasks: a blank titleKo falls back to title, a blank claim is left out")
    try require(PhoneChatStatusCards.dasksCards(answer: "darvis.t-not-on-board 카드요", board: board, estate: true, boardURL: chatBoard).isEmpty, // copy:fixture
                "dasks: an id the board does not list shows no card")
    try require(PhoneChatStatusCards.dasksCards(answer: answer, board: board, estate: false, boardURL: chatBoard).isEmpty,
                "dasks: a guest profile shows no card")
    try require(PhoneChatStatusCards.dasksCards(answer: answer, board: nil, estate: true, boardURL: chatBoard).isEmpty,
                "dasks: no successful board read yet shows no card")
    try require(PhoneChatStatusCards.dasksIDs(in: "(darvis.t-e), `one.t-x-`, Darvis.t-e2, foo.darvis.t-zz") == ["darvis.t-e", "one.t-x"],
                "dasks: ids inside punctuation and code marks, a trailing dash dropped, no match inside a longer word")
}

private final class FakeBoardReads: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [[String]?]
    private var made = 0
    init(_ replies: [[String]?]) { self.replies = replies }
    var reads: Int { lock.withLock { made } }

    func handle(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let ids: [String]? = lock.withLock {
            made += 1
            return replies.count > 1 ? replies.removeFirst() : replies[0]
        }
        guard let ids else { throw URLError(.notConnectedToInternet) }
        let body = try JSONSerialization.data(withJSONObject: ids.map { ["id": $0, "title": $0, "status": "doing"] })
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor private func dasksBoardRereadCheck() async throws {
    let fake = FakeBoardReads([["darvis.t-old"], ["darvis.t-old", "darvis.t-new"]])
    let model = DasksLiveModel(client: DasksBoardClient(board: chatBoard, passphrases: .memory("pw"), transport: { try fake.handle($0) }),
                               enableSSE: false)
    let start = Date()
    let first = "darvis.t-old 카드예요." // copy:fixture
    await model.readBoardCards(naming: PhoneChatStatusCards.dasksIDs(in: first), answer: UUID(), now: start)
    try require(fake.reads == 1, "reread: the first answer reads the board once (\(fake.reads))")

    let reply = "방금 만든 darvis.t-new 카드예요." // copy:fixture
    let replyTurn = UUID()
    await model.readBoardCards(naming: PhoneChatStatusCards.dasksIDs(in: reply), answer: replyTurn, now: start.addingTimeInterval(10))
    try require(fake.reads == 2, "reread: an answer naming a card the last read lacks reads once more inside 60 s (\(fake.reads))")
    let shown = PhoneChatStatusCards.dasksCards(answer: reply, board: model.boardCards, estate: model.enabled, boardURL: chatBoard)
    try require(shown.map(\.id) == ["darvis.t-new"], "reread: the new card shows under the answer after that read")

    await model.readBoardCards(naming: PhoneChatStatusCards.dasksIDs(in: "darvis.t-old, darvis.t-new"), answer: UUID(), now: start.addingTimeInterval(20))
    try require(fake.reads == 2, "reread: an answer naming only ids already read inside 60 s reads nothing (\(fake.reads))")

    let ghost = "darvis.t-ghost 카드요." // copy:fixture
    let ghostIDs = PhoneChatStatusCards.dasksIDs(in: ghost), ghostTurn = UUID()
    await model.readBoardCards(naming: ghostIDs, answer: ghostTurn, now: start.addingTimeInterval(30))
    try require(fake.reads == 3, "reread: a still-missing id reads once (\(fake.reads))")
    await model.readBoardCards(naming: ghostIDs, answer: ghostTurn, now: start.addingTimeInterval(31))
    await model.readBoardCards(naming: ghostIDs, answer: ghostTurn, now: start.addingTimeInterval(32))
    try require(fake.reads == 3, "reread: the same answer shown again reads no more (\(fake.reads))")
    try require(PhoneChatStatusCards.dasksCards(answer: ghost, board: model.boardCards, estate: model.enabled, boardURL: chatBoard).isEmpty,
                "reread: an id the board still lacks shows no card")

    let streamTurn = UUID()
    await model.readBoardCards(naming: ["darvis.t-streaming"], answer: nil, now: start.addingTimeInterval(33))
    await model.readBoardCards(naming: ["darvis.t-streaming", "darvis.t-streaming-b"], answer: nil, now: start.addingTimeInterval(34))
    await model.readBoardCards(naming: ["darvis.t-streaming", "darvis.t-streaming-b"], answer: nil, now: start.addingTimeInterval(35))
    try require(fake.reads == 3, "reread: a streaming answer reads nothing inside 60 s (\(fake.reads))")
    await model.readBoardCards(naming: ["darvis.t-streaming", "darvis.t-streaming-b"], answer: streamTurn, now: start.addingTimeInterval(36))
    try require(fake.reads == 4, "reread: the streamed turn, once finished with an id still missing, reads exactly once (\(fake.reads))")
    await model.readBoardCards(naming: ["darvis.t-streaming", "darvis.t-streaming-b"], answer: streamTurn, now: start.addingTimeInterval(37))
    try require(fake.reads == 4, "reread: the finished streamed turn redrawn reads no more (\(fake.reads))")

    let followFake = FakeBoardReads([["darvis.t-old"], nil, ["darvis.t-old", "darvis.t-follow"]])
    let follow = DasksLiveModel(client: DasksBoardClient(board: chatBoard, passphrases: .memory("pw"), transport: { try followFake.handle($0) }),
                                enableSSE: false)
    let followTurn = UUID(), before = "darvis.t-follow 카드를 만들게요.", after = "darvis.t-follow 카드를 만들었어요." // copy:fixture
    await follow.readBoardCards(naming: ["darvis.t-old"], answer: UUID(), text: "darvis.t-old", now: start)
    await follow.readBoardCards(naming: PhoneChatStatusCards.dasksIDs(in: before), answer: followTurn, text: before, now: start.addingTimeInterval(5))
    try require(followFake.reads == 2 && follow.boardCards?["darvis.t-follow"] == nil, "reread: the turn's first answer reads once and the board is out of reach (\(followFake.reads))")
    await follow.readBoardCards(naming: PhoneChatStatusCards.dasksIDs(in: after), answer: followTurn, text: after, now: start.addingTimeInterval(10))
    try require(followFake.reads == 3 && follow.boardCards?["darvis.t-follow"] != nil,
                "reread: a follow-up answer in the same turn gets its own read after a failed one (\(followFake.reads))")
    await follow.readBoardCards(naming: PhoneChatStatusCards.dasksIDs(in: after), answer: followTurn, text: after, now: start.addingTimeInterval(11))
    try require(followFake.reads == 3, "reread: the follow-up answer redrawn reads no more (\(followFake.reads))")

    let offline = FakeBoardReads([["darvis.t-old"], nil, ["darvis.t-old", "darvis.t-new"]])
    let cut = DasksLiveModel(client: DasksBoardClient(board: chatBoard, passphrases: .memory("pw"), transport: { try offline.handle($0) }),
                             enableSSE: false)
    let cutTurn = UUID()
    await cut.readBoardCards(naming: ["darvis.t-old"], answer: UUID(), now: start)
    await cut.readBoardCards(naming: ["darvis.t-new"], answer: cutTurn, now: start.addingTimeInterval(5))
    await cut.readBoardCards(naming: ["darvis.t-new"], answer: cutTurn, now: start.addingTimeInterval(6))
    try require(offline.reads == 2 && cut.boardCards.map { Array($0.keys) } == ["darvis.t-old"],
                "reread: a failed read keeps the last good board and is not retried for that answer (\(offline.reads))")
    await cut.readBoardCards(naming: ["darvis.t-new"], answer: UUID(), now: start.addingTimeInterval(20))
    try require(offline.reads == 3 && cut.boardCards?["darvis.t-new"] != nil, "reread: a later answer gets its own read after a failed one (\(offline.reads))")

    let stale = FakeBoardReads([["darvis.t-old"], nil])
    let late = DasksLiveModel(client: DasksBoardClient(board: chatBoard, passphrases: .memory("pw"), transport: { try stale.handle($0) }),
                              enableSSE: false)
    let lateTurn = UUID()
    await late.readBoardCards(naming: ["darvis.t-old"], answer: UUID(), now: start)
    await late.readBoardCards(naming: ["darvis.t-new"], answer: lateTurn, now: start.addingTimeInterval(61))
    await late.readBoardCards(naming: ["darvis.t-new"], answer: lateTurn, now: start.addingTimeInterval(62))
    try require(stale.reads == 2 && late.boardCards?["darvis.t-old"] != nil,
                "reread: a failed read on a stale board is not retried for that answer (\(stale.reads))")

    let never = FakeBoardReads([nil])
    let cold = DasksLiveModel(client: DasksBoardClient(board: chatBoard, passphrases: .memory("pw"), transport: { try never.handle($0) }),
                              enableSSE: false)
    for chunk in 0..<4 {
        await cold.readBoardCards(naming: ["darvis.t-new"], answer: nil, now: start.addingTimeInterval(Double(chunk)))
    }
    try require(never.reads == 1, "reread: an unreachable board is asked once while a reply streams, not per chunk (\(never.reads))")
    let coldTurn = UUID()
    await cold.readBoardCards(naming: ["darvis.t-new"], answer: coldTurn, now: start.addingTimeInterval(5))
    await cold.readBoardCards(naming: ["darvis.t-new"], answer: coldTurn, now: start.addingTimeInterval(6))
    try require(never.reads == 2 && cold.boardCards == nil,
                "reread: the finished turn gets its one read, then no more; no card without a good read (\(never.reads))")

    await model.readBoardCards(naming: [], answer: UUID(), now: start.addingTimeInterval(40))
    try require(fake.reads == 4, "reread: an answer naming no id inside 60 s reads nothing")
    await model.readBoardCards(naming: [], answer: UUID(), now: start.addingTimeInterval(97))
    try require(fake.reads == 5, "reread: after 60 s an answer reads the board again (\(fake.reads))")
}

private struct FakeMac: MacStatusSource {
    enum Answer: Sendable { case status(MacStatus), older, silent, fails }
    let answer: Answer
    func macStatus() async throws -> MacStatus? {
        switch answer {
        case .status(let status): return status
        case .older: return nil
        case .silent: try await Task.sleep(for: .seconds(30)); return nil
        case .fails: throw DarvisError.transport("no route")
        }
    }
}

private func macStatusCardCheck() async throws {
    let studio = MacStatus(cpuPercent: 37, ramUsedBytes: 12_300_000_000, ramTotalBytes: 64_000_000_000)
    let macs = [
        MacStatusMac(id: UUID(), name: "Studio", source: FakeMac(answer: .status(studio))),
        MacStatusMac(id: UUID(), name: "MacBook", source: FakeMac(answer: .silent)),
        MacStatusMac(id: UUID(), name: "Old Mac", source: FakeMac(answer: .older)),
        MacStatusMac(id: UUID(), name: "Gone", source: FakeMac(answer: .fails)),
        MacStatusMac(id: UUID(), name: "No client", source: nil),
    ]
    let started = ContinuousClock.now
    let rows = await PhoneChatStatusCards.readMacStatus(macs, limit: .milliseconds(400))
    try require(started.duration(to: .now) < .seconds(5), "mac: a silent Mac does not hold the card past the time limit")
    try require(rows.map(\.name) == macs.map(\.name), "mac: one card per paired Mac, in pairing order")
    try require(rows[0].state == .connected(studio) && rows[0].isConnected, "mac: the answering Mac is 연결됨 with its numbers")
    try require(PhoneChatStatusCards.cpuLine(studio) == "37%" && PhoneChatStatusCards.ramLine(studio) == "12.3 / 64 GB", "mac: CPU 37% and RAM 12.3 / 64 GB")
    try require(rows[1].state == .disconnected && !rows[1].isConnected, "mac: a Mac that does not answer in time is 끊김 with no bars")
    try require(rows[2].state == .noStatus && rows[2].isConnected, "mac: a Mac without the new flag is 연결됨 with no numbers")
    try require(rows[3].state == .disconnected && rows[4].state == .disconnected, "mac: a failed call or no client is 끊김")
    try require(await PhoneChatStatusCards.readMacStatus([]).isEmpty, "mac: no paired Mac, no card")

    let bad = MacStatus(cpuPercent: 140, ramUsedBytes: 9, ramTotalBytes: 8)
    let badRows = await PhoneChatStatusCards.readMacStatus([MacStatusMac(id: UUID(), name: "Bad", source: FakeMac(answer: .status(bad)))], limit: .seconds(1))
    try require(badRows.first?.state == .disconnected, "mac: out-of-range numbers are not shown")

    let names = ["Studio", "Alex의 MacBook Pro"] // copy:fixture
    for question in ["맥 상태 알려 줘", "Mac 상태", "mac상태 어때?", "Studio 어때", "studio  어때?", "Alex의 MacBook Pro 상태는?", "맥의 상태 알려 줘"] { // copy:fixture
        try require(PhoneChatStatusCards.asksMacStatus(question, macNames: names), "mac: \"\(question)\" asks about the Macs")
    }
    for question in ["오늘 일정 알려 줘", "상태 메시지 바꿔 줘", "MacBook 사고 싶어"] { // copy:fixture
        try require(!PhoneChatStatusCards.asksMacStatus(question, macNames: names), "mac: \"\(question)\" does not")
    }
}

private func macStatusWireCheck() async throws {
    let status = MacStatus(cpuPercent: 37, ramUsedBytes: 12_300_000_000, ramTotalBytes: 64_000_000_000)
    let wire = try ReplyFrame.data(.macStatus(status))
    let json = String(decoding: wire, as: UTF8.self).lowercased()
    try require(!json.contains("load") && !json.contains("avg"), "wire: the encoded reply has no load-average field")
    guard case .macStatus(let back) = try JSONDecoder().decode(HostReply.self, from: wire), back == status else {
        throw CheckError.failed("wire: the reply decodes to the same numbers")
    }
    print("PASS: wire: the reply passes the phone filter unchanged")

    let endpoint = try PairingEndpoint(host: "localhost", port: 1, name: "Studio", identity: UUID(), secret: Data(repeating: 0, count: 32))
    func client(flag: Bool, reply: HostReply) -> RemoteClient {
        RemoteClient(endpoint: endpoint) { payload, _ in
            let call = try JSONDecoder().decode(HostCall.self, from: payload)
            switch call {
            case .info:
                var info = HostInfo(name: "Studio", projectPath: nil)
                info.supportsMacStatus = flag ? true : nil
                return try JSONEncoder().encode(HostReply.info(info))
            case .macStatus: return try JSONEncoder().encode(reply)
            default: return try JSONEncoder().encode(HostReply.failure("no"))
            }
        }
    }
    try require(try await client(flag: true, reply: .macStatus(status)).macStatus() == status, "wire: a Mac with the flag sends its numbers")
    try require(try await client(flag: false, reply: .macStatus(status)).macStatus() == nil, "wire: a Mac without the flag is never asked")
    let refused: Bool
    do { _ = try await client(flag: true, reply: .macStatus(MacStatus(cpuPercent: -1, ramUsedBytes: 1, ramTotalBytes: 2))).macStatus(); refused = false }
    catch { refused = true }
    try require(refused, "wire: an out-of-range reply is refused")
}

private func macStatusRealReadCheck() async throws {
    #if os(macOS)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-chat-status-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let host = HostClient(store: try TaskStore(directory: root), codexExecutable: URL(fileURLWithPath: "/usr/bin/true"), allowedProjects: [root],
                          approvalDirectory: root)
    let info = try JSONDecoder().decode(HostReply.self, from: try await HostRPC.handle(try JSONEncoder().encode(HostCall.info), client: host))
    guard case .info(let shown) = info, shown.supportsMacStatus == true else { throw CheckError.failed("real: the Mac says it sends its status") }
    let reply = try JSONDecoder().decode(HostReply.self, from: try await HostRPC.handle(try JSONEncoder().encode(HostCall.macStatus), client: host))
    guard case .macStatus(let status) = reply else { throw CheckError.failed("real: the Mac answers .macStatus (\(reply))") }
    try require((0...100).contains(status.cpuPercent), "real: CPU \(Int(status.cpuPercent))% is between 0 and 100")
    try require(status.ramUsedBytes > 0 && status.ramUsedBytes <= status.ramTotalBytes,
                "real: RAM \(PhoneChatStatusCards.ramLine(status)) used is above 0 and not above total")
    #else
    print("SKIP: real: not a macOS host")
    #endif
}
