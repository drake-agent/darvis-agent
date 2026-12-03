import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

private actor ChatThoughtSource: ThoughtSource {
    var list: [ThoughtSummary] = []
    var records: [UUID: Data] = [:]
    var failReads = false
    func set(list: [ThoughtSummary]) { self.list = list }
    func set(record: Data, for id: UUID) { records[id] = record }
    func set(failReads: Bool) { self.failReads = failReads }

    func thoughtSupport() async throws -> Bool { true }
    func thoughtList() async throws -> [ThoughtSummary] { list }
    func thoughtRead(id: UUID, name: String, offset: Int) async throws -> ThoughtPart {
        guard !failReads, name == ThoughtStore.recordName, let data = records[id] else { throw DarvisError.transport("read failed") } // copy:fixture
        return ThoughtPart(data: data.subdata(in: offset..<data.count), offset: offset, total: data.count, version: ThoughtFiles.hash(data))
    }
}

extension SelfTest {
    @MainActor static func phoneChatCardsCheck() async throws {
        func check(_ ok: Bool, _ label: String) throws { if !ok { throw CheckError.failed("phone chat cards: \(label)") } }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-phone-chat-cards-\(UUID().uuidString)", isDirectory: true)
        let suite = "darvis-phone-chat-cards-\(UUID().uuidString)"
        defer {
            try? FileManager.default.removeItem(at: scratch)
            UserDefaults().removePersistentDomain(forName: suite)
        }
        guard let defaults = UserDefaults(suiteName: suite) else { throw CheckError.failed("phone chat cards: defaults") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var record = ThoughtRecord(startedAt: at(2, 8))
        record.duration = 154
        record.status = .done
        record.transcript = "받아쓴 첫 줄\n둘째 줄" // copy:fixture
        record.organized = ThoughtOrganized(echo: "\n이번 주는 대화 카드부터 끝낸다\n나머지는 다음 주", // copy:fixture
                                            nextActions: ["메모 카드 시안 고르기", " TestFlight 올리기 "]) // copy:fixture
        let recordData = try encoder.encode(record)
        let organizing = ThoughtSummary(id: record.id, title: "주간 계획", startedAt: record.startedAt, duration: 154, // copy:fixture
                                        status: .organizing, playable: true, hash: "old")
        let older = ThoughtSummary(id: UUID(), title: nil, startedAt: at(1, 21), duration: 30, status: .done, playable: true, hash: "x")
        var done = organizing
        done.status = .done
        done.hash = ThoughtFiles.hash(recordData)

        let source = ChatThoughtSource()
        await source.set(list: [organizing, older])
        await source.set(record: recordData, for: record.id)
        let thoughts = PhoneThoughts()
        var noticed: [ThoughtSummary] = []
        thoughts.onListed = { _, fresh in noticed += fresh }
        thoughts.attach(computer: UUID(), source: source, base: scratch)
        await thoughts.refresh()
        try check(noticed.isEmpty, "the first list (one memo already done) adds no card")
        await thoughts.refresh()
        try check(noticed.isEmpty, "the same list again adds no card")
        await source.set(list: [done, older])
        await thoughts.refresh()
        try check(noticed.map(\.id) == [record.id], "the memo turning 완료 adds exactly one card")
        await thoughts.refresh()
        try check(noticed.count == 1, "a memo already seen done adds no second card")

        let cards = PhoneChatCards(store: PhoneMemoChecks(defaults: defaults), calendar: calendar)
        try check(cards.addMemo(done) && !cards.addMemo(done), "one card per memo")
        await source.set(failReads: true)
        await cards.fetchWaiting([done, older]) { await thoughts.cardRecord($0) }
        guard case .memo(let bareFirst)? = cards.cards.first?.kind, bareFirst.firstLine == nil, bareFirst.todos.isEmpty else {
            throw CheckError.failed("phone chat cards: a failed download leaves the card bare")
        }
        await source.set(failReads: false)
        var fetched = 0
        await cards.fetchWaiting([done, older]) { fetched += 1; return await thoughts.cardRecord($0) }
        try check(fetched == 1, "only the waiting card's memo is fetched")
        try check(await thoughts.cardRecord(done) == record, "the record matching the listed hash fills the card")
        await cards.fetchWaiting([done]) { fetched += 1; return await thoughts.cardRecord($0) }
        try check(fetched == 1, "a filled card is not fetched again")
        guard case .memo(let memo)? = cards.cards.first?.kind else { throw CheckError.failed("phone chat cards: memo card kind") }
        try check(memo.title == "주간 계획" && memo.length == "2:34", "title and m:ss length")
        try check(memo.firstLine == "이번 주는 대화 카드부터 끝낸다", "first line of the organized echo")
        try check(memo.todoLine == "할 일 2개 뽑음" && memo.todos == ["메모 카드 시안 고르기", "TestFlight 올리기"], "할 일 2개 뽑음 and two rows")

        var transcriptOnly = record
        transcriptOnly.organized = ThoughtOrganized(echo: "  ")
        let plain = PhoneMemoCard.make(older, record: transcriptOnly, calendar: calendar)
        try check(plain.firstLine == "받아쓴 첫 줄" && plain.todoLine == nil && plain.todos.isEmpty,
                  "no echo: the transcript's first line, and no to-do line without to-dos")
        try check(plain.title == "12월 1일 오후 9:00", "an untitled memo shows its start time")

        var moved = done
        moved.hash = "newer-version-on-the-mac"
        await source.set(failReads: true)
        try check(await thoughts.cardRecord(moved) == nil, "an older saved copy never fills the card")
        let bare = PhoneMemoCard.make(moved, record: nil, calendar: calendar)
        try check(bare.firstLine == nil && bare.todos.isEmpty && bare.length == "2:34", "an undownloadable memo shows its card bare")

        noticed = []
        thoughts.attach(computer: UUID(), source: source, base: scratch)
        await thoughts.refresh()
        try check(noticed.isEmpty, "another Mac's first list adds no card")

        cards.toggle(memo: done.id, item: "메모 카드 시안 고르기")
        let reloaded = PhoneChatCards(store: PhoneMemoChecks(defaults: defaults), calendar: calendar)
        try check(reloaded.isChecked(memo: done.id, item: "메모 카드 시안 고르기")
                  && !reloaded.isChecked(memo: done.id, item: "TestFlight 올리기"), "a checked row stays checked after reload")
        reloaded.toggle(memo: done.id, item: "메모 카드 시안 고르기")
        try check(!PhoneChatCards(store: PhoneMemoChecks(defaults: defaults)).isChecked(memo: done.id, item: "메모 카드 시안 고르기"),
                  "unchecking is kept too")

        try check(PhoneScheduleCard.asksToday("오늘 일정 알려줘") && PhoneScheduleCard.asksToday("오늘 일정"), "오늘 일정 asks")
        try check(!PhoneScheduleCard.asksToday("내일 일정") && !PhoneScheduleCard.asksToday("오늘 날씨"), "내일 일정 does not")
        let now = at(2, 10, 15)
        let five = TodayEvents(events: [
            TodayEvent(title: "가족 여행", start: at(2, 0), end: at(3, 0), allDay: true), // copy:fixture
            TodayEvent(title: "스탠드업", start: at(2, 9, 30), end: at(2, 10), allDay: false, location: "회의실 3"), // copy:fixture
            TodayEvent(title: "리뷰", start: at(2, 11), end: at(2, 12), allDay: false, location: "  "), // copy:fixture
            TodayEvent(title: "치과", start: at(2, 18, 30), end: at(2, 19), allDay: false), // copy:fixture
            TodayEvent(title: "운동", start: at(2, 20), end: at(2, 21), allDay: false) // copy:fixture
        ], available: true)
        let card = PhoneScheduleCard.make(five, now: now, calendar: calendar)
        try check(card?.header == "12월 2일 수요일", "date header in the iPhone's calendar")
        try check(card?.rows.map(\.title) == ["가족 여행", "스탠드업", "리뷰"] && card?.moreLine == "외 2개", "5 events: 3 rows and 외 2개")
        try check(card?.rows.map(\.time) == ["종일", "09:30", "11:00"], "종일 for all-day, the start time otherwise")
        try check(card?.rows.map(\.hint) == [nil, "회의실 3", nil], "the location is the hint line; blank shows none")
        try check(card?.rows.map(\.isCurrent) == [false, false, true], "the next timed event takes the accent bar")
        let empty = PhoneScheduleCard.make(TodayEvents(events: [], available: true), now: now, calendar: calendar)
        try check(empty?.rows.isEmpty == true && empty?.moreLine == nil && PhoneScheduleCard.emptyLine == "오늘 일정 없음", "an empty day")
        try check(PhoneScheduleCard.make(nil, now: now, calendar: calendar) == nil, "an older Mac (nil) gives no card")
        try check(PhoneScheduleCard.make(.unavailable, now: now, calendar: calendar) == nil, "available == false gives no card")

        let chat = PhoneChatCards(store: PhoneMemoChecks(defaults: defaults), calendar: calendar)
        var asked: [(Date, Date)] = []
        await chat.answer("내일 일정", sentAt: now, read: { asked.append(($0, $1)); return five })
        try check(asked.isEmpty && chat.cards.isEmpty, "내일 일정 reads nothing and adds no card")
        await chat.answer("오늘 일정 알려줘", sentAt: at(2, 22), read: { asked.append(($0, $1)); return five })
        try check(asked.count == 1 && asked[0].0 == at(2, 0) && asked[0].1 == at(3, 0), "any hour reads today's whole day")
        try check(chat.cards.count == 1 && chat.cards[0].date == at(2, 22), "the card sits at the send")
        await chat.answer("오늘 일정", sentAt: now, read: { _, _ in nil })
        await chat.answer("오늘 일정", sentAt: now, read: { _, _ in .unavailable })
        await chat.answer("오늘 일정", sentAt: now, read: { _, _ in five }, stillCurrent: { false })
        try check(chat.cards.count == 1, "nil, unavailable or another Mac chosen adds nothing")

        let early = ConversationMessage(role: .user, text: "a", createdAt: at(2, 21)) // copy:fixture
        let late = ConversationMessage(role: .user, text: "b", createdAt: at(2, 23)) // copy:fixture
        let rows = TimelineItem.inserting(chat.cards, into: [.message(early), .message(late)], since: nil)
        try check(rows.map(\.id) == [early.id, chat.cards[0].id, late.id], "the card goes between the rows by time")
        try check(TimelineItem.inserting(chat.cards, into: [], since: at(2, 23)).isEmpty, "a card before 새 대화 stays out")

        let leak = "ya29phonechatsecret"
        let keyed = PhoneTaskFilter.todayEvents(TodayEvents(events: [
            TodayEvent(title: "access_token=\(leak)", start: at(2, 9), end: at(2, 10), allDay: false, location: "access_token=\(leak)")
        ], available: true))
        try check(keyed.events[0].location == keyed.events[0].title && keyed.events[0].location?.contains(leak) == false,
                  "a key-shaped location is filtered like the title")
        let plainPlace = PhoneTaskFilter.todayEvents(TodayEvents(events: [five.events[1]], available: true))
        try check(plainPlace.events[0].location == "회의실 3", "a plain location passes")

        let old = Data(#"{"events":[{"title":"회의","start":"2026-12-02T00:00:00Z","end":"2026-12-02T01:00:00Z","allDay":false}],"available":true}"#.utf8) // copy:fixture
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(TodayEvents.self, from: old)
        try check(decoded.events.first?.location == nil && decoded.events.first?.title == "회의", "an old payload decodes without location")
        print("phone chat cards: ok")
    }
}
