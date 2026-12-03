import Foundation
import DarvisCore

@MainActor func homeDeckCheck() async throws {
    func expect(_ ok: Bool, _ label: String) throws {
        if !ok { throw CheckError.failed("home deck: \(label)") }
    }
    func kst(_ text: String) -> Date { ISO8601DateFormatter().date(from: text + "+09:00")! }
    let now = kst("2026-12-07T08:40:00")
    func goal(_ title: String, waiting: Bool = false, status: Goal.Status = .active, created: Date, updated: Date? = nil,
              beat: Date? = nil) -> Goal {
        Goal(title: title, doneWhen: "끝", status: status, waitingOnAlex: waiting, state: "상태",
             lastBeat: beat.map { Goal.Beat(at: $0, line: "\(title) 확인함") }, createdAt: created, updatedAt: updated)
    }
    let oldTurn = HomeDeck.Turn(id: "darvis.t-old", title: "오래된 카드", ask: "정해 주세요", since: kst("2026-12-01T09:00:00"))
    let newTurn = HomeDeck.Turn(id: "darvis.t-new", title: "새 카드", ask: "승인", since: kst("2026-12-06T09:00:00"))
    let waitingGoal = goal("답 기다리는 목표", waiting: true, created: kst("2026-12-01T09:00:00"), updated: kst("2026-12-03T09:00:00"))
    let offer = HomeDeck.Offer(id: "ci|a/b|3|build", question: "빌드 실패 원인 볼까요?", reason: "빨간 검사", canStart: true)
    let blocked = HomeDeck.Offer(id: "ci|a/b|4|build", question: "직접 시작", reason: "규칙 밖", canStart: false)
    let olderBeat = goal("예전 목표", created: kst("2026-12-04T09:00:00"), beat: kst("2026-12-06T10:00:00"))
    let newerBeat = goal("최근 목표", created: kst("2026-12-04T09:00:00"), beat: kst("2026-12-07T07:00:00"))
    let paused = goal("멈춘 목표", status: .paused, created: kst("2026-12-01T09:00:00"))

    let full = HomeDeck.cards(.init(turns: [newTurn, oldTurn], offer: offer, goals: [newerBeat, olderBeat, paused, waitingGoal], now: now))
    try expect(full.map(\.id) == ["dasks|darvis.t-old", "goal|\(waitingGoal.id.uuidString)", "dasks|darvis.t-new"],
               "waiting cards first, oldest first, cap 3: \(full.map(\.id))")
    try expect(full.count == HomeDeck.maxCards, "never more than 3")
    let mixed = HomeDeck.cards(.init(turns: [oldTurn], offer: offer, goals: [olderBeat, newerBeat, paused], now: now))
    try expect(mixed.map(\.kind) == [.dasks, .offer, .goal], "turn, offer, goal: \(mixed.map(\.kind))")
    try expect(mixed[2].primary == .openGoal(newerBeat.id), "goals at work by the latest heartbeat")
    try expect(mixed[0].primary == .openDasksCard("darvis.t-old") && mixed[1].primary == .takeOffer(offer.id), "one main action each")
    try expect(mixed.allSatisfy { $0.secondary == .later }, "나중에 on every card")
    try expect(!mixed.contains { $0.title == paused.title }, "a paused goal is not a working goal")

    let twice = HomeDeck.cards(.init(turns: [oldTurn, oldTurn], offer: nil, goals: [newerBeat, newerBeat], now: now))
    try expect(twice.map(\.id) == ["dasks|darvis.t-old", "goal|\(newerBeat.id.uuidString)"], "one card per id: \(twice.map(\.id))")
    let list = HomeDeck.Offer(id: PlateOfferRule.waitingID, question: "내 차례 볼까요?", reason: "카드 2개", canStart: true, waitingList: true)
    try expect(!HomeDeck.cards(.init(turns: [oldTurn], offer: list, goals: [], now: now)).contains { $0.kind == .offer },
               "the 내 차례 offer is left out beside Dasks cards")
    try expect(HomeDeck.cards(.init(turns: [], offer: list, goals: [], now: now)).map(\.kind) == [.offer], "the 내 차례 offer alone shows")

    try expect(HomeDeck.cards(.init(turns: [], offer: blocked, goals: [], now: now)).isEmpty, ".needsAlex offer skipped")
    let real = PlateOffer(id: "x", kind: .redCI, tag: "CI", question: "q", reason: "r", action: .needsAlex)
    try expect(!HomeDeck.Offer(real).canStart, "PlateOffer .needsAlex → canStart false")
    let later = HomeDeck.laterToday(["dasks|darvis.t-old": HomeDeck.dayKey(now), "dasks|darvis.t-new": "2026-12-06"], now: now)
    try expect(later == ["dasks|darvis.t-old"], "나중에 counts for today only: \(later)")
    try expect(HomeDeck.cards(.init(turns: [oldTurn, newTurn], offer: nil, goals: [], later: later, now: now)).map(\.id) == ["dasks|darvis.t-new"],
               "a card put off today is left out")

    let long = HomeDeck.Turn(id: "x", title: String(repeating: "아주 긴 제목 ", count: 20), ask: "줄\n바꿈  " + String(repeating: "가", count: 200), since: nil)
    let cut = HomeDeck.cards(.init(turns: [long], offer: nil, goals: [], now: now))[0]
    try expect(cut.title.count <= HomeDeck.titleLimit && cut.title.hasSuffix("…"), "title cut: \(cut.title.count)")
    try expect(cut.body.count <= HomeDeck.bodyLimit && cut.body.hasSuffix("…") && !cut.body.contains("\n"), "body cut to one line")

    let slept: TimeInterval = 8 * 3600
    try expect(HomeDeck.cards(.init(turns: [], offer: nil, goals: [], now: now)).isEmpty, "empty input → no cards")
    try expect(!HomeDeck.shouldShow(enabled: true, cardCount: 0, slept: slept, lastShown: nil, now: now), "no cards → no home")
    try expect(HomeDeck.shouldShow(enabled: true, cardCount: 2, slept: slept, lastShown: nil, now: now), "a morning wake shows the home")
    try expect(!HomeDeck.shouldShow(enabled: true, cardCount: 2, slept: 29 * 60, lastShown: nil, now: now), "sleep under 30 min → no home")
    try expect(HomeDeck.shouldShow(enabled: true, cardCount: 2, slept: 30 * 60, lastShown: nil, now: now), "30 min sleep → home")
    try expect(!HomeDeck.shouldShow(enabled: true, cardCount: 2, slept: nil, lastShown: nil, now: now), "unseen sleep → no home")
    try expect(!HomeDeck.shouldShow(enabled: true, cardCount: 2, slept: slept, lastShown: now.addingTimeInterval(-2 * 3600), now: now),
               "shown 2 h ago → no home")
    try expect(HomeDeck.shouldShow(enabled: true, cardCount: 2, slept: slept, lastShown: now.addingTimeInterval(-4 * 3600), now: now),
               "shown 4 h ago → home")
    try expect(!HomeDeck.shouldShow(enabled: true, cardCount: 2, slept: slept, lastShown: nil, now: kst("2026-12-07T23:00:00")),
               "23:00 KST is quiet")
    try expect(!HomeDeck.shouldShow(enabled: true, cardCount: 2, slept: slept, lastShown: nil, now: kst("2026-12-07T06:59:00")),
               "06:59 KST is quiet")
    try expect(!HomeDeck.shouldShow(enabled: false, cardCount: 2, slept: slept, lastShown: nil, now: now), "feature off → no home")

    try expect(HomeDeck.greeting(count: 1) == "오늘은 이 한 가지만 보면 돼요." && HomeDeck.greeting(count: 2) == "오늘은 이 두 가지만 보면 돼요."
               && HomeDeck.greeting(count: 3) == "오늘은 이 세 가지만 보면 돼요.", "count word 1/2/3")
    try expect(HomeDeck.dayCount(since: kst("2026-12-07T00:10:00"), now: now) == "오늘", "same Seoul day → 오늘")
    try expect(HomeDeck.dayCount(since: kst("2026-12-04T23:50:00"), now: now) == "3일째", "three Seoul days → 3일째")
    try expect(mixed[2].source == "목표 · 3일째", "goal source line: \(mixed[2].source)")
    try expect(HomeDeck.dayLine(now) == "월요일 오전 8:40", "day line: \(HomeDeck.dayLine(now))")
    try expect(HomeDeck.dayKey(kst("2026-12-07T00:30:00")) == "2026-12-07", "Seoul day key")
    try await homeOfferTapCheck(now: now)
    print("HOME_DECK_OK")
}

@MainActor private func homeOfferTapCheck(now: Date) async throws {
    func expect(_ ok: Bool, _ label: String) throws {
        if !ok { throw CheckError.failed("home deck: \(label)") }
        print("PASS: home deck: \(label)")
    }
    final class Counts { var starts = 0, lists = 0, windows = 0 }
    let suite = "darvis-selftest-home-deck-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let counts = Counts()
    let desk = PlateOfferDesk(book: PlateOfferBook(defaults: defaults), now: { now })
    desk.start = { _ in counts.starts += 1 }
    desk.open = { counts.lists += 1 }
    let repo = "example-org/everest"
    let record = AgentPRReturnRecord(id: "home-deck-31", agentPane: "thread:home-deck-31", agentName: "일꾼", repo: repo, // copy:fixture
                                     branch: "feature", number: 31, url: "https://github.com/\(repo)/pull/31",
                                     events: [.checkFailed(name: "swift-test", conclusion: "FAILURE", runID: "77", key: "31|sha|swift-test")],
                                     text: "red check", createdAt: now.addingTimeInterval(-3600), state: .refused("일꾼 끝남")) // copy:fixture
    func signals(_ records: [AgentPRReturnRecord]) -> PlateOfferSignals {
        PlateOfferSignals(records: records, waitingCount: 2, workMode: true, estate: true, projects: [repo: "/tmp/darvis-home-deck/everest"])
    }
    func press(_ id: String) async { await desk.takeFromHome(id) { counts.windows += 1 } }

    desk.update(signals([record]))
    guard let ci = desk.current, case .investigate = ci.action else { throw CheckError.failed("home deck: no red-CI offer") }
    desk.update(signals([]))
    guard let waiting = desk.current, waiting.action == .openWaitingList else { throw CheckError.failed("home deck: no 내 차례 offer") }
    await press(ci.id)
    try expect(counts.starts == 0 && counts.lists == 0 && counts.windows == 0,
               "맡기기 on the stale red-CI card: 0 starts, 0 list opens, 0 windows (\(counts.starts)/\(counts.lists)/\(counts.windows))")
    try expect(desk.current?.id == waiting.id, "the stale press leaves the 내 차례 offer current")
    await press(waiting.id)
    try expect(counts.starts == 0 && counts.lists == 1 && counts.windows == 1,
               "맡기기 on the current 내 차례 card: 0 starts, 1 list open, 1 window (\(counts.starts)/\(counts.lists)/\(counts.windows))")
    await press(waiting.id)
    try expect(counts.lists == 1 && counts.windows == 1, "a second press on that card after the list opened does nothing")

    let fresh = "darvis-selftest-home-deck-\(UUID().uuidString)"
    let freshDefaults = UserDefaults(suiteName: fresh)!
    defer { freshDefaults.removePersistentDomain(forName: fresh) }
    let ciCounts = Counts()
    let ciDesk = PlateOfferDesk(book: PlateOfferBook(defaults: freshDefaults), now: { now })
    ciDesk.start = { _ in ciCounts.starts += 1 }
    ciDesk.open = { ciCounts.lists += 1 }
    ciDesk.update(signals([record]))
    guard let current = ciDesk.current else { throw CheckError.failed("home deck: no red-CI offer on the fresh desk") }
    await ciDesk.takeFromHome(current.id) { ciCounts.windows += 1 }
    try expect(ciCounts.starts == 1 && ciCounts.lists == 0 && ciCounts.windows == 0,
               "맡기기 on the current red-CI card: 1 start, 0 list opens, 0 windows (\(ciCounts.starts)/\(ciCounts.lists)/\(ciCounts.windows))")
}
