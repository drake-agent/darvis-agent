import Foundation
import DarvisCore
import DarvisHost

private actor TodayCalendarStub: MacPresenceDriver {
    nonisolated let homeDirectory = "/Users/test"
    var access = true
    var stored: [CalendarEventInfo]
    var loseAccessDuringRead = false
    var failRead = false
    init(_ stored: [CalendarEventInfo]) { self.stored = stored }
    func set(access: Bool) { self.access = access }
    func set(loseAccessDuringRead: Bool) { self.loseAccessDuringRead = loseAccessDuringRead }
    func set(failRead: Bool) { self.failRead = failRead }

    func accessibilityTrusted() async -> Bool { false }
    func windowElements(app: String?, limit: Int) async -> AppWindowElements? { nil }
    func press(_ target: ElementTarget, allowed: @escaping @Sendable () -> Bool) async -> PressResult { .failed }
    func calendarAccess() async -> Bool { access }
    func events(from: Date, to: Date) async throws -> [CalendarEventInfo] {
        if failRead { throw DarvisError.unsupported("read failed") } // copy:fixture
        if loseAccessDuringRead { access = false }
        return stored
    }
    func createEvent(title: String, start: Date, end: Date, notes: String?) async throws -> String { "" }
    func media(_ action: MediaAction) async throws -> String { "" }
    func spotlight(_ query: String, limit: Int) async throws -> [FileHit] { [] }
    func fileInfo(_ path: String) async -> FileHit? { nil }
    func open(_ path: String) async throws {}
}

extension SelfTest {
    @MainActor static func phoneTodayCheck() async throws {
        func check(_ ok: Bool, _ label: String) throws { if !ok { throw CheckError.failed("phone today: \(label)") } }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
        }
        let seven = at(2, 7)
        func task(_ status: TaskStatus, _ updated: Date) -> TaskRecord {
            TaskRecord(kind: .codex, title: "밤 작업", prompt: "p", target: "Codex", status: status, updatedAt: updated) // copy:fixture
        }
        let turns = [PhoneToday.Turn(id: "darvis.t-a", title: "카드 A"), PhoneToday.Turn(id: "darvis.t-b", title: "카드 B")] // copy:fixture
        let nine = TodayEvents(events: [TodayEvent(title: "회의", start: at(2, 9), end: at(2, 10), allDay: false)], available: true) // copy:fixture
        let overnight = (0..<3).map { _ in task(.completed, at(1, 23, 30)) }

        guard let card = PhoneToday.card(now: seven, calendar: calendar, turns: turns, events: nine, tasks: overnight, dismissedDay: nil) else {
            throw CheckError.failed("phone today: no card at 07:00")
        }
        try check(card.turns.count == 2 && card.turnCount == 2 && card.events.count == 1 && card.overnight == 3, "07:00 card content")
        try check(card.greeting.contains("3개") && card.greeting.contains("2개"), "the greeting names 3 and 2: \(card.greeting)")

        func shows(_ now: Date) -> Bool {
            PhoneToday.card(now: now, calendar: calendar, turns: turns, events: nine, tasks: overnight, dismissedDay: nil) != nil
        }
        try check(!shows(at(2, 4, 59)), "04:59 shows nothing")
        try check(shows(at(2, 5)), "05:00 shows the card")
        try check(shows(at(2, 11, 59)), "11:59 shows the card")
        try check(!shows(at(2, 12)), "12:00 shows nothing")
        try check(PhoneToday.nextMinute(after: at(2, 11, 59).addingTimeInterval(30), calendar: calendar) == at(2, 12),
                  "the re-check after 11:59:30 is at 12:00:00")
        try check(PhoneToday.nextMinute(after: at(2, 11, 59), calendar: calendar) == at(2, 12), "the re-check after 11:59:00 is at 12:00:00")

        let notCounted = PhoneToday.overnightCount(now: seven, calendar: calendar,
                                                   tasks: [task(.completed, at(1, 20)), task(.failed, at(1, 23, 30)),
                                                           task(.cancelled, at(1, 23, 30)), task(.completed, at(2, 6))])
        try check(notCounted == 1, "only the 06:00 completed task counts, got \(notCounted)")

        try check(PhoneToday.card(now: seven, calendar: calendar, turns: [], events: TodayEvents(events: [], available: true), tasks: [],
                                  dismissedDay: nil) == nil, "nothing to show is no card")
        let onlyOvernight = PhoneToday.card(now: seven, calendar: calendar, turns: [], events: nil,
                                            tasks: [task(.completed, at(1, 23)), task(.completed, at(2, 1))], dismissedDay: nil)
        try check(onlyOvernight?.overnight == 2 && onlyOvernight?.turns.isEmpty == true && onlyOvernight?.events.isEmpty == true,
                  "only overnight 2 is a card with only the overnight line")

        let unavailable = PhoneToday.card(now: seven, calendar: calendar, turns: [turns[0]], events: .unavailable, tasks: [], dismissedDay: nil)
        try check(unavailable?.turns.count == 1 && unavailable?.events.isEmpty == true, "events unavailable leaves the 일정 section out")

        try check(PhoneToday.card(now: seven, calendar: calendar, turns: turns, events: nine, tasks: overnight,
                                  dismissedDay: "2026-12-02") == nil, "closed today stays hidden")
        try check(PhoneToday.card(now: seven, calendar: calendar, turns: turns, events: nine, tasks: overnight,
                                  dismissedDay: "2026-12-01") != nil, "closed yesterday shows again")
        try check(PhoneToday.dayKey(seven, calendar: calendar) == "2026-12-02", "the dismissal day key")
        let range = PhoneToday.todayRange(seven, calendar: calendar)
        try check(range.from == at(2, 0) && range.to == at(3, 0), "the phone asks for its own local day")

        let allDay = CalendarEventInfo(title: "휴가", start: at(2, 0), end: at(3, 0), allDay: true) // copy:fixture
        let overMidnight = CalendarEventInfo(title: "야간 배포", start: at(1, 23), end: at(2, 1)) // copy:fixture
        let tomorrow = CalendarEventInfo(title: "내일 회의", start: at(3, 10), end: at(3, 11)) // copy:fixture
        let stub = TodayCalendarStub([tomorrow, overMidnight, allDay])
        let read = try await HostTodayEvents.read(from: range.from, to: range.to, driver: stub)
        try check(read.available && read.events.map(\.title) == ["야간 배포", "휴가"], "the range returns the first two only: \(read.events.map(\.title))") // copy:fixture
        try check(read.events.first { $0.title == "휴가" }?.allDay == true, "the all-day flag is kept") // copy:fixture

        await stub.set(access: false)
        let noAccess = try await HostTodayEvents.read(from: range.from, to: range.to, driver: stub)
        try check(noAccess == .unavailable, "no calendar access is an empty unavailable list")
        await stub.set(access: true); await stub.set(loseAccessDuringRead: true)
        let lost = try await HostTodayEvents.read(from: range.from, to: range.to, driver: stub)
        try check(lost == .unavailable, "access lost during the read is an empty unavailable list, no partial list")
        await stub.set(access: true); await stub.set(loseAccessDuringRead: false); await stub.set(failRead: true)
        let failed = try await HostTodayEvents.read(from: range.from, to: range.to, driver: stub)
        try check(failed == .unavailable, "a failed read is an empty unavailable list")
        await stub.set(failRead: false)

        let leak = "ya29phonetodaysecret"
        let secret = TodayCalendarStub([CalendarEventInfo(title: "access_token=\(leak)", start: at(2, 9), end: at(2, 10))])
        let shownSecret = PhoneTaskFilter.reply(.todayEvents(try await HostTodayEvents.read(from: range.from, to: range.to, driver: secret)))
        guard case .todayEvents(let filtered) = shownSecret else { throw CheckError.failed("phone today: filtered reply kind") }
        try check(filtered.events.first?.title == SecretText.Strict.hiddenLine, "a secret title is the hidden line")

        let previous = HostTodayEvents.bound
        defer { HostTodayEvents.bind(previous) }
        let root = URL(fileURLWithPath: "/tmp/dvtoday-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let host = HostClient(store: try TaskStore(directory: root.appendingPathComponent("store", isDirectory: true)), codexExecutable: nil,
                              allowedProjects: [], approvalDirectory: root)
        let endpoint = try PairingEndpoint(host: "localhost", port: 1, name: "test", identity: UUID(), secret: Data(repeating: 0, count: 32))
        let phone = RemoteClient(endpoint: endpoint, transport: { bytes, _ in try await HostRPC.handle(bytes, client: host) })
        HostTodayEvents.bind(secret)
        let wire = try await phone.todayEvents(from: range.from, to: range.to)
        try check(wire?.available == true && wire?.events.first?.title == SecretText.Strict.hiddenLine, "the phone gets the filtered events")
        let reversed = try? await phone.todayEvents(from: range.to, to: range.from)
        try check(reversed == nil, "a reversed range is refused")
        HostTodayEvents.bind(nil)
        let unbound = try await phone.todayEvents(from: range.from, to: range.to)
        try check(unbound == nil, "an unbound Mac sends no flag, so no call")
        print("phone today: ok")
    }
}
