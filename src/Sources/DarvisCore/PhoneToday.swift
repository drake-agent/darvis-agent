import Foundation

public struct TodayEvent: Codable, Sendable, Equatable {
    public var title: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var location: String?
    public init(title: String, start: Date, end: Date, allDay: Bool, location: String? = nil) {
        self.title = title; self.start = start; self.end = end; self.allDay = allDay; self.location = location
    }
}

public struct TodayEvents: Codable, Sendable, Equatable {
    public var events: [TodayEvent]
    public var available: Bool
    public static let maxEvents = 10
    public static let maxRange: TimeInterval = 26 * 3_600
    public init(events: [TodayEvent], available: Bool) { self.events = events; self.available = available }
    public static let unavailable = TodayEvents(events: [], available: false)

    public static func overlapping<S: Sequence>(_ all: S, from: Date, to: Date) -> [TodayEvent] where S.Element == TodayEvent {
        let inside = all.filter { $0.start < to && ($0.end > from || ($0.end <= $0.start && $0.start >= from)) }
        return Array(inside.sorted { ($0.start, $0.title) < ($1.start, $1.title) }.prefix(maxEvents))
    }
}

public struct PhoneToday: Sendable, Equatable {
    public struct Turn: Sendable, Equatable, Identifiable {
        public let id: String
        public let title: String
        public init(id: String, title: String) { self.id = id; self.title = title }
    }

    public let greeting: String
    public let turns: [Turn]
    public let turnCount: Int
    public let events: [TodayEvent]
    public let overnight: Int

    public static let maxTurns = 3
    public static let maxEvents = 5
    public static let morningStartHour = 5
    public static let morningEndHour = 12
    public static let overnightStartHour = 22

    public static func card(now: Date, calendar: Calendar, turns: [Turn], events: TodayEvents?, tasks: [TaskRecord],
                            dismissedDay: String?) -> PhoneToday? {
        guard isMorning(now, calendar: calendar), dismissedDay != dayKey(now, calendar: calendar) else { return nil }
        let count = overnightCount(now: now, calendar: calendar, tasks: tasks)
        let shownEvents = events?.available == true ? Array(events!.events.prefix(maxEvents)) : []
        guard !turns.isEmpty || !shownEvents.isEmpty || count > 0 else { return nil }
        return PhoneToday(greeting: greeting(overnight: count, turns: turns.count, events: shownEvents.count),
                          turns: Array(turns.prefix(maxTurns)), turnCount: turns.count, events: shownEvents, overnight: count)
    }

    public static func isMorning(_ now: Date, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: now)
        return hour >= morningStartHour && hour < morningEndHour
    }

    public static func nextMinute(after now: Date, calendar: Calendar) -> Date {
        let minute = calendar.dateInterval(of: .minute, for: now)?.start ?? now
        return calendar.date(byAdding: .minute, value: 1, to: minute) ?? now.addingTimeInterval(60)
    }

    public static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public static func todayRange(_ now: Date, calendar: Calendar) -> (from: Date, to: Date) {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return (start, end)
    }

    public static func overnightCount(now: Date, calendar: Calendar, tasks: [TaskRecord]) -> Int {
        let today = calendar.startOfDay(for: now)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
              let since = calendar.date(bySettingHour: overnightStartHour, minute: 0, second: 0, of: yesterday) else { return 0 }
        return tasks.filter { $0.status == .completed && $0.updatedAt >= since && $0.updatedAt < now }.count
    }

    public static func greeting(overnight: Int, turns: Int, events: Int) -> String {
        let hello = "좋은 아침이에요." // copy:voice
        if overnight > 0, turns > 0 { return "\(hello) 밤사이 \(overnight)개 끝냈고, \(turns)개는 Alex 차례예요." } // copy:voice
        if overnight > 0 { return "\(hello) 밤사이 \(overnight)개 끝냈어요." } // copy:voice
        if turns > 0 { return "\(hello) \(turns)개는 Alex 차례예요." } // copy:voice
        if events > 0 { return "\(hello) 오늘 일정은 \(events)개예요." } // copy:voice
        return hello
    }
}
