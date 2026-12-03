import Foundation
import DarvisCore
import DarvisUI

@MainActor func decisionPingCheck() async throws {
    defer {
        for board in Rig.boards { UserDefaults.standard.removeObject(forKey: DasksAnswered.key(for: board)) }
        for suite in Rig.suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }
    try decisionPingClockCheck()
    try decisionPingContentCheck()
    try await decisionPingFlowCheck()
    try await decisionPingHoldCheck()
    try await decisionPingAnswerCheck()
    try await decisionPingHooksCheck()
    try await decisionPingGuestAndSecretCheck()
    try await decisionPingBoardCheck()
    try await decisionPingStaleReleaseCheck()
    try await decisionPingProvisionalCheck()
    try await decisionPingPreV2HeldCheck()
    print("DECISION_PING_OK")
}

private func expect(_ ok: Bool, _ label: String) throws {
    if !ok { throw CheckError.failed("decision ping: \(label)") }
}

private func kst(_ text: String) -> Date { ISO8601DateFormatter().date(from: text + "+09:00")! }

private final class PingBoard: @unchecked Sendable {
    private let lock = NSLock()
    private var cards: [[String: Any]] = []
    private var asks: [[String: Any]] = []
    private var log: [URLRequest] = []
    var readsFail = false
    var duringWrite: (@Sendable () async -> Void)?
    var afterRead: (@Sendable () async -> Void)?
    private var session: String?

    func set(cards: [[String: Any]], asks: [[String: Any]] = []) { lock.withLock { self.cards = cards; self.asks = asks } }
    var requests: [URLRequest] { lock.withLock { log } }
    var posts: [URLRequest] { requests.filter { $0.httpMethod == "POST" } }
    var writes: [URLRequest] { posts.filter { $0.url?.path != "/api/session" } }
    var liveSession: String? { lock.withLock { session } }
    func takeAfterRead() -> (@Sendable () async -> Void)? { lock.withLock { defer { afterRead = nil }; return afterRead } }

    func handle(_ r: URLRequest) -> (Data, HTTPURLResponse) {
        lock.lock(); defer { lock.unlock() }
        log.append(r)
        func answer(_ code: Int, _ object: Any, headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
            (try! JSONSerialization.data(withJSONObject: object), HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: headers)!)
        }
        let path = r.url?.path ?? ""
        if readsFail, r.httpMethod != "POST" { return answer(503, ["error": "down"]) }
        if path == "/api/tasks", r.httpMethod != "POST" { return answer(200, ["tasks": cards]) }
        if path == "/api/asks" { return answer(200, ["items": asks]) }
        if path == "/api/session" {
            session = "sid-\(log.count)"
            return answer(200, ["ok": true, "csrf": "csrf-\(session!)"], headers: ["Set-Cookie": "dasks_session=\(session!); Path=/"])
        }
        return answer(201, ["ok": true])
    }
}

@MainActor private final class FakeNotifier: DecisionPingNotifier {
    var status: DecisionPingPermission = .undecided
    var afterAsk: DecisionPingPermission = .allowed
    var asked = 0
    var registered: [DecisionPingCategories.Category] = []
    var posted: [DecisionPingItem] = []
    var removed: [String] = []

    func permission() async -> DecisionPingPermission { status }
    func ask() async -> Bool { asked += 1; status = afterAsk; return afterAsk == .allowed }
    func register(_ categories: [DecisionPingCategories.Category]) { registered = categories }
    func post(_ item: DecisionPingItem) { posted.append(item) }
    func remove(_ ids: [String]) { removed += ids }
}

private final class Clock: @unchecked Sendable { var now = Date() }

private func askCard(_ id: String, version: Int = 1) -> [String: Any] {
    ["id": id, "title": id, "title_ko": "카드 \(id)", "status": "blocked-on-user", "alex_ask": ["q": "x"], "version": version,
     "updated": "2026-11-20T01:00:00Z"]
}

private func ask(_ card: String, ask: String = "k1", revision: Int = 1, text: String = "가족방 안건 사본을 v1에 넣을까요?",
                 choices: [String] = ["A", "B", "none"]) -> [String: Any] {
    ["card": card, "text": text + "\n선택지: A 넣기 / B 뒤로",
     "options": [["key": "A", "text": "v1에 넣기"], ["key": "B", "text": "출시 뒤로"]], "rec": ["key": "B", "why": "v1 범위가 늘어나요"],
     "request": ["card": card, "ask": ask, "revision": revision, "scope": "card: \(card)\nrevision: \(revision)\nask: \(ask)", "choices": choices]]
}

private func prCard(_ id: String, version: Int) -> [String: Any] {
    ["id": id, "title": id, "status": "review", "needs_user": "PR 머지 OK가 필요해요", "pr": "https://github.com/example-org/x/pull/1",
     "version": version, "updated": "2026-11-21T01:00:00Z",
     "decision_request": ["card": id, "revision": version, "scope": "card: \(id)\nrevision: \(version)\nasks: approve or reject\n"]]
}

private func signCard(_ id: String) -> [String: Any] {
    ["id": id, "title": id, "status": "blocked-on-user", "needs_user": "이 변경을 허용할까요?\n추천: 거절 · 추가 확인이 필요해요", "version": 2,
     "updated": "2026-11-18T01:00:00Z",
     "decision_request": ["card": id, "revision": 2, "scope": "card: \(id)\nrevision: 2\nasks: approve or reject\n"]]
}

private func noteCard(_ id: String) -> [String: Any] {
    ["id": id, "title": id, "status": "blocked-on-user", "needs_user": "문구만 고칠지 정해 주세요", "version": 3, "updated": "2026-11-19T01:00:00Z"]
}

@MainActor private final class Rig {
    static var boards: Set<URL> = []
    static var suites: [String] = []
    let url: URL
    let board: PingBoard
    let notifier = FakeNotifier()
    let clock: Clock
    let defaults: UserDefaults
    let model: DasksTurnsModel
    let center: DecisionPingCenter
    let passphrases: DasksPassphraseStore
    var opened: [String] = []
    var logs: [String] = []

    init(board: PingBoard = PingBoard(), clock: Clock = Clock(), defaults: UserDefaults? = nil, login: Bool = true, url: URL? = nil) {
        let url = url ?? URL(string: "http://ping-\(UUID().uuidString.prefix(8).lowercased()).test:4747")!
        Rig.boards.insert(url)
        self.url = url
        self.board = board
        self.clock = clock
        if let defaults {
            self.defaults = defaults
        } else {
            let suite = "darvis-decision-ping-\(UUID().uuidString)"
            Rig.suites.append(suite)
            self.defaults = UserDefaults(suiteName: suite)!
        }
        let passphrases = DasksPassphraseStore.memory(login ? "pw" : nil)
        self.passphrases = passphrases
        model = DasksTurnsModel(client: DasksBoardClient(board: url, passphrases: passphrases, transport: { [board] r in
            if r.httpMethod == "POST", r.url?.path != "/api/session", let during = board.duringWrite { await during() }
            let answer = board.handle(r)
            if r.httpMethod != "POST", r.url?.path == "/api/tasks", let after = board.takeAfterRead() { await after() }
            return answer
        }))
        var open: (String) -> Void = { _ in }
        var log: (String) -> Void = { _ in }
        center = DecisionPingCenter(model: model, notifier: notifier, defaults: self.defaults, now: { [clock] in clock.now },
                                    log: { log($0) }, open: { open($0) })
        open = { [unowned self] in self.opened.append($0) }
        log = { [unowned self] in self.logs.append($0) }
    }
}

private func decisionPingClockCheck() throws {
    let saved = NSTimeZone.default
    defer { NSTimeZone.default = saved }
    for zone in ["UTC", "America/Los_Angeles"] {
        NSTimeZone.default = TimeZone(identifier: zone)!
        try expect(!DecisionPingClock.isQuiet(kst("2026-11-25T21:59:59")), "21:59:59 KST is on (\(zone))")
        try expect(DecisionPingClock.isQuiet(kst("2026-11-25T22:00:00")), "22:00:00 KST is held (\(zone))")
        try expect(DecisionPingClock.isQuiet(kst("2026-11-26T06:59:59")), "06:59:59 KST is held (\(zone))")
        try expect(!DecisionPingClock.isQuiet(kst("2026-11-26T07:00:00")), "07:00:00 KST is on (\(zone))")
        try expect(DecisionPingClock.nextMorning(after: kst("2026-11-25T23:00:00")) == kst("2026-11-26T07:00:00"), "23:00 → next 07:00 (\(zone))")
        try expect(DecisionPingClock.nextMorning(after: kst("2026-11-26T03:00:00")) == kst("2026-11-26T07:00:00"), "03:00 → same day 07:00 (\(zone))")
        try expect(DecisionPingClock.nextMorning(after: kst("2026-11-26T07:00:00")) == kst("2026-11-27T07:00:00"), "07:00 → the next day's (\(zone))")
    }
}

private func decisionPingContentCheck() throws {
    let cards = try DasksTurns.decodeBoard(JSONSerialization.data(withJSONObject: ["tasks": [askCard("everest.t-halo"), prCard("dash.t-pr", version: 4), noteCard("dash.t-note")]]))
    let asks = try DasksTurns.decodeAsks(JSONSerialization.data(withJSONObject: ["items": [ask("everest.t-halo")]]))
    let turns = DasksTurns.turns(cards, asks: asks)
    let now = kst("2026-11-25T10:00:00")
    let halo = try DecisionPing.item(for: turns.first { $0.id == "everest.t-halo" }!, now: now).unwrapped("ask item")
    try expect(halo.title == "결정 필요 · 카드 everest.t-halo", "the title names the card (\(halo.title))")
    let lines = halo.body.components(separatedBy: "\n")
    try expect(lines.first == "가족방 안건 사본을 v1에 넣을까요?", "the question first (\(lines))")
    try expect(lines.contains("A · v1에 넣기") && lines.contains("B · 출시 뒤로"), "one line per option (\(lines))")
    try expect(lines.contains("추천: B · v1 범위가 늘어나요"), "the recommendation with its reason (\(lines))")
    try expect(!halo.body.contains("되돌") && !halo.title.contains("되돌"), "no undo text")
    try expect(halo.category == DecisionPingCategories.best(ask: true, offered: ["A", "B", "none"]).id
               && DecisionPingCategories.best(ask: true, offered: ["A", "B", "none"]).choices == ["A", "B", "none"], "the ask's choices are buttons")
    try expect(DecisionPingCategories.all.contains { $0.id == halo.category }, "a fixed category")
    try expect(DecisionPingCategories.all.allSatisfy { $0.choices.isEmpty || $0.id.hasPrefix("darvis.decision.v2.") },
               "button sets carry new ids, so an older phone shows the push without buttons")
    let pr = try DecisionPing.item(for: turns.first { $0.id == "dash.t-pr" }!, now: now).unwrapped("decision item")
    try expect(DecisionPingCategories.all.first { $0.id == pr.category }?.choices == ["approve", "reject"], "the decision's choices are buttons")
    let signTurns = try DasksTurns.turns(DasksTurns.decodeBoard(JSONSerialization.data(withJSONObject: ["tasks": [signCard("dash.t-sign")]])))
    let sign = try signTurns.first.flatMap { DecisionPing.item(for: $0, now: now) }.unwrapped("sign item")
    try expect(sign.body.components(separatedBy: "\n") == ["이 변경을 허용할까요?", "허용", "거절", "추천: 거절 · 추가 확인이 필요해요"],
               "a decision's 추천 line is shown (\(sign.body))")
    var scoped = signCard("dash.t-scoped")
    scoped["needs_user"] = "이 변경을 허용할까요?"
    scoped["decision_request"] = ["card": "dash.t-scoped", "revision": 2, "scope": "card: dash.t-scoped\nrevision: 2\nasks: approve or reject\n추천: 거절 · 범위 확인 필요\n"]
    let scopedTurns = try DasksTurns.turns(DasksTurns.decodeBoard(JSONSerialization.data(withJSONObject: ["tasks": [scoped]])))
    let scopedItem = try scopedTurns.first.flatMap { DecisionPing.item(for: $0, now: now) }.unwrapped("scoped item")
    try expect(scopedItem.body.components(separatedBy: "\n") == ["이 변경을 허용할까요?", "허용", "거절", "추천: 거절 · 범위 확인 필요"],
               "a 추천 line in the signed scope is shown (\(scopedItem.body))")
    try expect(DecisionPing.item(for: turns.first { $0.id == "dash.t-note" }!, now: now) == nil, "note| never pings")
    try expect(DecisionPingCategories.best(ask: true, offered: ["A", "B", "C", "D", "E", "none"]).choices == ["A", "B", "C", "D", "none"], "extra choices via 열기")
    try expect(DecisionPingCategories.label("none") == "둘 다 아님" && DecisionPingCategories.label("approve") == "허용"
               && DecisionPingCategories.label("retry") == "다시 하기", "button words")
}

@MainActor private func decisionPingFlowCheck() async throws {
    let rig = Rig()
    rig.clock.now = kst("2026-11-25T10:00:00")
    rig.board.set(cards: [askCard("everest.t-halo"), prCard("dash.t-pr", version: 4), noteCard("dash.t-note")], asks: [ask("everest.t-halo")])
    await rig.center.start()
    try expect(rig.notifier.asked == 1 && rig.center.allowed, "permission asked once")
    try expect(rig.notifier.registered == DecisionPingCategories.all, "fixed categories registered at launch")
    await rig.model.refresh()
    try expect(rig.notifier.posted.map(\.card).sorted() == ["dash.t-pr", "everest.t-halo"], "open asks and decisions ping, notes do not (\(rig.notifier.posted.map(\.card)))")
    await rig.model.refresh()
    try expect(rig.notifier.posted.count == 2, "the same key never pings twice (\(rig.notifier.posted.count))")
    let oldPR = rig.notifier.posted.first { $0.card == "dash.t-pr" }!
    rig.board.set(cards: [askCard("everest.t-halo"), prCard("dash.t-pr", version: 5), noteCard("dash.t-note")], asks: [ask("everest.t-halo")])
    await rig.model.refresh()
    try expect(rig.notifier.posted.count == 3 && rig.notifier.posted.last?.card == "dash.t-pr", "a new revision pings once")
    try expect(rig.notifier.removed == [oldPR.id], "the old revision's ping is withdrawn (\(rig.notifier.removed))")
    let again = Rig(board: rig.board, clock: rig.clock, defaults: rig.defaults, url: rig.url)
    again.notifier.status = .allowed
    await again.center.start()
    await again.model.refresh()
    try expect(again.notifier.asked == 0 && again.notifier.posted.isEmpty, "no second ask and no repeat after a restart")
    rig.board.set(cards: [prCard("dash.t-pr", version: 5)])
    await rig.model.refresh()
    try expect(rig.notifier.removed.contains(rig.notifier.posted.first { $0.card == "everest.t-halo" }!.id), "an answered key is withdrawn")
    let denied = Rig()
    denied.notifier.status = .denied
    denied.clock.now = kst("2026-11-25T10:00:00")
    denied.board.set(cards: [askCard("everest.t-halo")], asks: [ask("everest.t-halo")])
    await denied.center.start()
    await denied.model.refresh()
    try expect(denied.notifier.asked == 0 && denied.notifier.posted.isEmpty && !denied.center.allowed, "denied → no ask, no pings")
}

@MainActor private func decisionPingHoldCheck() async throws {
    let rig = Rig()
    rig.notifier.status = .allowed
    await rig.center.start()
    rig.clock.now = kst("2026-11-25T23:00:00")
    rig.board.set(cards: [askCard("a.t-one")], asks: [ask("a.t-one")])
    await rig.model.refresh()
    rig.clock.now = kst("2026-11-25T23:30:00")
    rig.board.set(cards: [askCard("a.t-one"), askCard("a.t-two")], asks: [ask("a.t-one"), ask("a.t-two")])
    await rig.model.refresh()
    try expect(rig.notifier.posted.isEmpty, "quiet hours hold every ping")
    rig.clock.now = kst("2026-11-26T06:59:59")
    await rig.center.release(.morning)
    await rig.model.refresh()
    try expect(rig.notifier.posted.isEmpty, "06:59:59 still holds")
    rig.clock.now = kst("2026-11-26T07:00:00")
    await rig.center.release(.morning)
    try expect(rig.notifier.posted.map(\.card) == ["a.t-one", "a.t-two"], "07:00:00 releases in raise order (\(rig.notifier.posted.map(\.card)))")
    await rig.center.release(.morning)
    await rig.model.refresh()
    try expect(rig.notifier.posted.count == 2, "each held ping goes out once")

    let night = Rig()
    night.notifier.status = .allowed
    await night.center.start()
    night.clock.now = kst("2026-11-25T23:10:00")
    night.board.set(cards: [askCard("a.t-night")], asks: [ask("a.t-night")])
    await night.model.refresh()
    let restarted = Rig(board: night.board, clock: night.clock, defaults: night.defaults, url: night.url)
    restarted.notifier.status = .allowed
    await restarted.center.start()
    try expect(restarted.center.held.map(\.card) == ["a.t-night"], "the held queue survives a restart")
    restarted.clock.now = kst("2026-11-26T08:00:00")
    await restarted.center.release(.launch)
    try expect(restarted.notifier.posted.map(\.card) == ["a.t-night"] && night.notifier.posted.isEmpty, "released after the restart, once")

    let away = Rig()
    away.notifier.status = .allowed
    await away.center.start()
    away.clock.now = kst("2026-11-25T15:00:00")
    away.center.setAway(true)
    away.board.set(cards: [askCard("a.t-away")], asks: [ask("a.t-away")])
    await away.model.refresh()
    away.clock.now = kst("2026-11-26T07:00:00")
    await away.center.release(.morning)
    try expect(away.notifier.posted.isEmpty, "외출 holds past 07:00")
    try expect(Rig(defaults: away.defaults).center.away, "외출 is kept across launches")
    away.center.setAway(false)
    await away.center.release(.awayOff)
    try expect(away.notifier.posted.map(\.card) == ["a.t-away"], "외출 off releases")

    let sleep = Rig()
    sleep.notifier.status = .allowed
    await sleep.center.start()
    sleep.clock.now = kst("2026-11-25T23:00:00")
    sleep.board.set(cards: [askCard("a.t-sleep")], asks: [ask("a.t-sleep")])
    await sleep.model.refresh()
    sleep.clock.now = kst("2026-11-26T08:30:00")
    await sleep.center.release(.wake)
    await sleep.center.release(.morning)
    try expect(sleep.notifier.posted.map(\.card) == ["a.t-sleep"], "a sleep past 07:00 releases on wake, once (\(sleep.notifier.posted.count))")

    let closed = Rig()
    closed.notifier.status = .allowed
    await closed.center.start()
    closed.clock.now = kst("2026-11-25T23:00:00")
    closed.board.set(cards: [askCard("a.t-gone")], asks: [ask("a.t-gone")])
    await closed.model.refresh()
    closed.board.set(cards: [])
    closed.clock.now = kst("2026-11-26T07:00:00")
    await closed.center.release(.morning)
    try expect(closed.notifier.posted.isEmpty && closed.center.held.isEmpty, "a held ping whose key closed is dropped")

    let offline = Rig()
    offline.notifier.status = .allowed
    await offline.center.start()
    offline.clock.now = kst("2026-11-25T23:00:00")
    offline.board.set(cards: [askCard("a.t-phone")], asks: [ask("a.t-phone")])
    await offline.model.refresh()
    offline.board.set(cards: [])
    offline.board.readsFail = true
    offline.clock.now = kst("2026-11-26T07:00:00")
    await offline.center.release(.morning)
    try expect(offline.notifier.posted.isEmpty && offline.center.held.count == 1, "a failed read releases nothing")
    offline.board.readsFail = false
    await offline.center.release(.wake)
    try expect(offline.notifier.posted.isEmpty && offline.center.held.isEmpty, "the next good read drops the closed key")

    let both = Rig()
    both.notifier.status = .allowed
    await both.center.start()
    both.clock.now = kst("2026-11-25T23:30:00")
    both.board.set(cards: [askCard("a.t-older"), prCard("a.t-newer", version: 2)], asks: [ask("a.t-older")])
    await both.model.refresh()
    both.clock.now = kst("2026-11-26T07:00:00")
    await both.center.release(.morning)
    try expect(both.notifier.posted.map(\.card) == ["a.t-older", "a.t-newer"], "oldest card first, not asking order (\(both.notifier.posted.map(\.card)))")
}

@MainActor private func decisionPingAnswerCheck() async throws {
    let rig = Rig()
    rig.notifier.status = .allowed
    rig.clock.now = kst("2026-11-25T10:00:00")
    rig.board.set(cards: [askCard("everest.t-halo")], asks: [ask("everest.t-halo")])
    await rig.center.start()
    await rig.model.refresh()
    let item = try rig.notifier.posted.first.unwrapped("posted ask")
    let readsBefore = rig.board.requests.filter { $0.url?.path == "/api/tasks" }.count
    await rig.center.handle(action: DecisionPingCategories.action("B"), key: item.key, board: item.board)
    try expect(rig.board.requests.filter { $0.url?.path == "/api/tasks" }.count > readsBefore, "a fresh read before the write")
    let writes = rig.board.writes
    try expect(writes.count == 1, "exactly one write (\(writes.count))")
    let request = try DasksTurns.decodeAsks(JSONSerialization.data(withJSONObject: ["items": [ask("everest.t-halo")]])).first!.request
    let session = try rig.board.liveSession.unwrapped("session")
    let inApp = try DasksRequests.write(rig.url, tap: .answerAsk(request, choice: "B", comment: nil),
                                        session: session, csrf: "csrf-\(session)")
    try expect(writes[0].url == inApp.url && writes[0].httpBody == inApp.httpBody && writes[0].allHTTPHeaderFields == inApp.allHTTPHeaderFields,
               "choice B makes exactly the in-app B request")
    try expect(rig.notifier.removed.contains(item.id) && rig.opened.isEmpty, "the answered ping is withdrawn, nothing opens")

    func fresh(login: Bool = true) async throws -> (Rig, DecisionPingItem) {
        let r = Rig(login: login)
        r.notifier.status = .allowed
        r.clock.now = kst("2026-11-25T10:00:00")
        r.board.set(cards: [askCard("everest.t-halo"), prCard("dash.t-pr", version: 4)], asks: [ask("everest.t-halo")])
        await r.center.start()
        await r.model.refresh()
        return (r, try r.notifier.posted.first { $0.card == "everest.t-halo" }.unwrapped("ask"))
    }
    var (r, ping) = try await fresh()
    r.board.readsFail = true
    await r.center.handle(action: DecisionPingCategories.action("A"), key: ping.key, board: ping.board)
    try expect(r.board.posts.isEmpty && r.opened == ["everest.t-halo"], "a failed fresh read writes nothing and opens the card")
    (r, ping) = try await fresh()
    r.board.set(cards: [askCard("everest.t-halo", version: 2)], asks: [ask("everest.t-halo", revision: 2)])
    await r.center.handle(action: DecisionPingCategories.action("A"), key: ping.key, board: ping.board)
    try expect(r.board.posts.isEmpty && r.opened == ["everest.t-halo"], "a changed key writes nothing and opens the card")
    (r, ping) = try await fresh()
    r.board.set(cards: [prCard("dash.t-pr", version: 4)])
    await r.center.handle(action: DecisionPingCategories.action("A"), key: ping.key, board: ping.board)
    try expect(r.board.posts.isEmpty && r.opened == ["everest.t-halo"], "a closed key writes nothing and opens the card")
    (r, ping) = try await fresh()
    r.board.set(cards: [askCard("everest.t-halo")], asks: [ask("everest.t-halo", choices: ["A", "none"])])
    await r.center.handle(action: DecisionPingCategories.action("B"), key: ping.key, board: ping.board)
    try expect(r.board.posts.isEmpty && r.opened == ["everest.t-halo"], "a choice no longer offered writes nothing and opens the card")
    (r, ping) = try await fresh(login: false)
    await r.center.handle(action: DecisionPingCategories.action("A"), key: ping.key, board: ping.board)
    try expect(r.board.posts.isEmpty && r.opened == ["everest.t-halo"], "no login writes nothing and opens the card")
    (r, ping) = try await fresh()
    await r.center.handle(action: DecisionPingCenter.defaultAction, key: ping.key, board: ping.board)
    await r.center.handle(action: DecisionPingCategories.openAction, key: ping.key, board: ping.board)
    try expect(r.board.posts.isEmpty && r.opened == ["everest.t-halo", "everest.t-halo"], "the banner and 열기 open the card")
    let typed = Rig()
    typed.notifier.status = .allowed
    typed.clock.now = kst("2026-11-25T10:00:00")
    typed.board.set(cards: [signCard("dash.t-sign")])
    await typed.center.start()
    await typed.model.refresh()
    let signPing = try typed.notifier.posted.first.unwrapped("sign ping")
    typed.model.drafts["dash.t-sign"] = "검증이 끝난 뒤에만 허용"
    await typed.center.handle(action: DecisionPingCategories.action("approve"), key: signPing.key, board: signPing.board)
    try expect(typed.board.posts.isEmpty && typed.opened == ["dash.t-sign"] && typed.model.drafts["dash.t-sign"] == "검증이 끝난 뒤에만 허용",
               "a typed answer is kept: nothing is signed without it, the card opens")
    let racing = Rig()
    racing.notifier.status = .allowed
    racing.clock.now = kst("2026-11-25T10:00:00")
    racing.board.set(cards: [signCard("dash.t-sign")])
    await racing.center.start()
    await racing.model.refresh()
    let racePing = try racing.notifier.posted.first.unwrapped("race ping")
    racing.board.duringWrite = { @MainActor [racing] in racing.model.drafts["dash.t-sign"] = "다음엔 먼저 물어보기" }
    await racing.center.handle(action: DecisionPingCategories.action("approve"), key: racePing.key, board: racePing.board)
    try expect(racing.board.writes.count == 1 && racing.model.drafts["dash.t-sign"] == "다음엔 먼저 물어보기",
               "words typed while the write was in flight are kept")
    (r, _) = try await fresh()
    let pr = try r.notifier.posted.first { $0.card == "dash.t-pr" }.unwrapped("pr ping")
    await r.center.handle(action: DecisionPingCategories.action("approve"), key: pr.key, board: pr.board)
    let body = try r.board.writes.first.flatMap { $0.httpBody }.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }.unwrapped("decision body")
    try expect(r.board.writes.count == 1 && r.board.writes[0].url?.path == "/api/decisions" && body["choice"] as? String == "approve"
               && body["revision"] as? Int == 4, "허용 signs the decision")
}

@MainActor private func decisionPingHooksCheck() async throws {
    let rig = Rig()
    rig.notifier.status = .allowed
    await rig.center.start()
    var released: [String] = []
    var expired: [String] = []
    rig.center.releaseHooks.append { released.append($0.key) }
    rig.center.expiredHooks.append { expired.append($0.key) }
    rig.clock.now = kst("2026-11-25T23:00:00")
    rig.board.set(cards: [askCard("a.t-held")], asks: [ask("a.t-held")])
    await rig.model.refresh()
    rig.center.raise(DecisionPingItem(key: "approval|x", card: "a.t-x", title: "t", body: "b", category: DecisionPingCategories.all[0].id,
                                      source: "approval", raisedAt: rig.clock.now, expiresAt: kst("2026-11-26T00:00:00")))
    rig.clock.now = kst("2026-11-26T07:00:00")
    await rig.center.release(.morning)
    try expect(expired == ["approval|x"], "an item whose expiry passed goes to the expired hook (\(expired))")
    try expect(released.count == 1 && released[0].hasPrefix("ask|a.t-held"), "every release goes through the release hook (\(released))")
    try expect(!rig.notifier.posted.contains { $0.key == "approval|x" }, "an expired item is never shown")
    rig.clock.now = kst("2026-11-26T09:00:00")
    rig.center.raise(DecisionPingItem(key: "approval|y", card: "a.t-y", title: "t", body: "b", category: DecisionPingCategories.all[0].id,
                                      source: "approval", raisedAt: rig.clock.now, expiresAt: kst("2026-11-26T09:05:00")))
    let shown = try rig.notifier.posted.first { $0.key == "approval|y" }.unwrapped("shown approval")
    rig.clock.now = kst("2026-11-26T09:06:00")
    await rig.center.release(.wake)
    try expect(expired == ["approval|x", "approval|y"] && rig.notifier.removed.contains(shown.id), "a shown item past its expiry is withdrawn and handed over")
}

@MainActor private func decisionPingGuestAndSecretCheck() async throws {
    DarvisProfile.setGuestForTesting(true)
    let guest = Rig()
    guest.clock.now = kst("2026-11-25T10:00:00")
    guest.board.set(cards: [askCard("everest.t-halo")], asks: [ask("everest.t-halo")])
    await guest.center.start()
    await guest.model.refresh()
    await guest.center.release(.launch)
    DarvisProfile.setGuestForTesting(nil)
    try expect(guest.notifier.asked == 0 && guest.notifier.registered.isEmpty && guest.notifier.posted.isEmpty && guest.board.requests.isEmpty,
               "a guest build never asks, registers, pings or reads")

    let token = "ghp_" + "A1b2C3d4E5f6G7h8I9j0K1l2M3n4O5p6Q7r8"
    try expect(DasksRequests.holdsSecret(token), "the fixture looks like a credential")
    let rig = Rig()
    rig.notifier.status = .allowed
    rig.clock.now = kst("2026-11-25T10:00:00")
    rig.board.set(cards: [askCard("everest.t-halo")], asks: [ask("everest.t-halo", text: "이 키를 넣을까요? \(token)")])
    await rig.center.start()
    await rig.model.refresh()
    try expect(rig.notifier.posted.isEmpty, "secret-looking text gets no ping")
    try expect(!rig.logs.contains { $0.contains(token) || $0.contains("이 키를") }, "and its text is in no log line")
}

@MainActor private func decisionPingBoardCheck() async throws {
    let a = Rig(), b = Rig()
    for rig in [a, b] {
        rig.notifier.status = .allowed
        rig.clock.now = kst("2026-11-25T10:00:00")
        rig.board.set(cards: [askCard("everest.t-halo")], asks: [ask("everest.t-halo")])
        await rig.center.start()
        await rig.model.refresh()
    }
    let fromA = try a.notifier.posted.first.unwrapped("board A ping")
    let fromB = try b.notifier.posted.first.unwrapped("board B ping")
    try expect(fromA.board == DasksRequests.origin(a.url) && fromB.board == DasksRequests.origin(b.url), "a ping records its board")
    try expect(fromA.key == fromB.key, "both boards show the same answer key")
    await b.center.handle(action: DecisionPingCategories.action("B"), key: fromA.key, board: fromA.board)
    try expect(b.board.writes.isEmpty && a.board.writes.isEmpty && b.opened == [""],
               "another board's banner writes nothing and opens the list, not B's card with that id (\(b.board.writes.count), \(b.opened))")
    await b.center.handle(action: DecisionPingCategories.action("B"), key: fromB.key, board: nil)
    try expect(b.board.writes.isEmpty && b.opened == ["", "everest.t-halo"], "a banner with no board writes nothing and opens the card")
    await b.center.handle(action: DecisionPingCategories.action("B"), key: fromB.key, board: fromB.board)
    try expect(b.board.writes.count == 1 && a.board.writes.isEmpty && b.opened.count == 2, "the board's own banner still answers")
}

@MainActor private func decisionPingStaleReleaseCheck() async throws {
    let rig = Rig()
    rig.notifier.status = .allowed
    rig.clock.now = kst("2026-11-25T10:00:00")
    await rig.center.start()
    rig.board.set(cards: [askCard("a.t-old")], asks: [ask("a.t-old")])
    await rig.model.refresh()
    rig.board.afterRead = { @MainActor [rig] in
        rig.board.set(cards: [askCard("a.t-old"), prCard("a.t-k5", version: 5)], asks: [ask("a.t-old")])
        await rig.model.refresh()
    }
    await rig.center.release(.wake)
    let k5 = try rig.notifier.posted.first { $0.card == "a.t-k5" }.unwrapped("K5 ping")
    try expect(!rig.notifier.removed.contains(k5.id), "an older release read never withdraws a newer read's ping (\(rig.notifier.removed))")
    try expect(DecisionPingPlanner(board: rig.url, defaults: rig.defaults).shown.contains { $0.key == k5.key }, "K5 stays shown in the ledger")
    try expect(rig.notifier.posted.count == 2, "and it delivers nothing again (\(rig.notifier.posted.map(\.card)))")
}

@MainActor private func decisionPingProvisionalCheck() async throws {
    let cases: [(DecisionPingPermission, Bool)] = [(.allowed, true), (.provisional, true), (.denied, false)]
    for (after, posts) in cases {
        let rig = Rig()
        rig.notifier.status = .provisional
        rig.notifier.afterAsk = after
        rig.clock.now = kst("2026-11-25T10:00:00")
        rig.board.set(cards: [askCard("everest.t-halo")], asks: [ask("everest.t-halo")])
        await rig.center.start()
        await rig.center.start()
        try expect(rig.notifier.asked == 1, "provisional asks once per launch (\(after): \(rig.notifier.asked))")
        await rig.model.refresh()
        try expect(rig.notifier.posted.isEmpty == !posts && rig.center.allowed == posts, "after the ask, \(after) → posts \(posts)")
    }
}

@MainActor private func decisionPingPreV2HeldCheck() async throws {
    let rig = Rig()
    rig.notifier.status = .allowed
    rig.clock.now = kst("2026-11-26T08:00:00")
    rig.board.set(cards: [askCard("everest.t-halo")], asks: [ask("everest.t-halo")])
    var pushed: [Data?] = []
    rig.center.releaseHooks.append { pushed.append(DecisionPingPush.payload($0)) }
    let halo = try DecisionPing.item(for: try await rig.model.refresh().unwrapped("first read")[0], now: rig.clock.now).unwrapped("halo item")
    let current = DecisionPingCategories.best(ask: false, offered: ["approve", "reject"]).id
    let held: [(key: String, category: String, source: String)] = [
        (halo.key, "darvis.decision.ask.A.B", DecisionPingItem.dasks),
        ("approval|sign", "darvis.decision.sign.approve.reject", "approval"),
        ("approval|madeup", "darvis.decision.made.up", "approval"),
        ("approval|current", current, "approval"),
    ]
    struct Saved: Encodable { let pinged: [String]; let held: [DecisionPingItem]; let shown: [DecisionPingItem] }
    let items = held.map { DecisionPingItem(key: $0.key, card: "everest.t-halo", title: "t", body: "b", category: $0.category,
                                            source: $0.source, raisedAt: kst("2026-11-25T23:00:00")) }
    let state = try JSONEncoder().encode(Saved(pinged: items.map(\.key), held: items, shown: []))
    rig.defaults.set(state, forKey: "darvis.decisionPing." + DasksRequests.origin(rig.url))
    try expect(DecisionPingPlanner(board: rig.url, defaults: rig.defaults).held.map(\.category) == held.map(\.category), "the old ids are seeded")
    await rig.center.start()
    await rig.center.release(.launch)
    let ids = Set(DecisionPingCategories.all.map(\.id))
    try expect(rig.notifier.posted.map(\.key) == held.map(\.key), "every held ping goes out (\(rig.notifier.posted.map(\.key)))")
    try expect(rig.notifier.posted.allSatisfy { ids.contains($0.category) },
               "the Mac banner gets a current id (\(rig.notifier.posted.map(\.category)))")
    try expect(rig.notifier.posted.last?.category == current, "a current id is kept")
    try expect(rig.notifier.posted.first { $0.key == "approval|madeup" }?.category == "darvis.decision.open-only", "an unknown id opens only")
    try expect(pushed.count == held.count, "every one goes to the iPhone sender (\(pushed.count))")
    for data in pushed {
        let object = try JSONSerialization.jsonObject(with: try data.unwrapped("push payload")) as? [String: Any]
        let category = (object?["aps"] as? [String: Any])?["category"] as? String
        try expect(category.map(ids.contains) == true, "aps.category is a current id (\(category ?? "none"))")
    }
    let stale = DecisionPingItem(key: "k", card: "c", title: "t", body: "b", category: "darvis.decision.ask.A.B", raisedAt: rig.clock.now)
    let staleObject = try JSONSerialization.jsonObject(with: try DecisionPingPush.payload(stale).unwrapped("stale payload")) as? [String: Any]
    try expect(((staleObject?["aps"] as? [String: Any])?["category"] as? String).map(ids.contains) == true, "the payload never carries a pre-v2 id")
}

private extension Optional {
    func unwrapped(_ what: String) throws -> Wrapped {
        guard let self else { throw CheckError.failed("decision ping: missing \(what)") }
        return self
    }
}
