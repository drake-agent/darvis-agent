import Foundation

public enum UsageLimitStop {
    public static func line(_ agent: UsageAgent, resetsAt: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        let head = agent.title + " 사용 한도 도달"
        guard let resetsAt, resetsAt > now else {
            return agent == .codex ? head + " · Codex 앱에서 남은 사용량 확인" : head
        }
        return head + " · " + timeText(resetsAt, now: now, calendar: calendar) + " 리셋"
    }

    public static func timeText(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "M월 d일 HH:mm"
        return formatter.string(from: date)
    }

    public static func epoch(_ value: Any?) -> Date? { UsageParse.number(value).flatMap(UsageParse.epoch) }

    public static func codexReset(_ reading: UsageReading?) -> Date? {
        let windows = reading?.windows ?? []
        if let full = windows.filter({ $0.usedPercent >= 100 }).compactMap(\.resetsAt).max() { return full }
        return windows.filter { $0.usedPercent >= nearFull }.compactMap(\.resetsAt).min()
    }

    public static let nearFull: Double = 95
}
