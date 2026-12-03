import Foundation

public enum RoutineSchedule: Codable, Sendable, Equatable {
    case once(Date)
    case daily(hour: Int, minute: Int)
    case weekly(weekdays: Set<Int>, hour: Int, minute: Int)
    case every(minutes: Int)
}

public enum RoutineAction: Codable, Sendable, Equatable {
    case remind(text: String)
    case ask(prompt: String)
    case agent(prompt: String, projectPath: String)

    public var usesHost: Bool { if case .remind = self { return false }; return true }
}

public enum RoutineDelivery: String, Codable, Sendable { case notch, callWindow }

public struct Routine: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var schedule: RoutineSchedule
    public var action: RoutineAction
    public var delivery: RoutineDelivery
    public var paused: Bool
    public var createdAt: Date
    public var nextFire: Date?
    public var note: String?
    public var graceMinutes: Int?
    public var playbook: PlaybookReference?

    public static let titleLimit = 80
    public static let textLimit = 2_000
    public static let userMinutes = 15...1440
    public static let defaultGraceMinutes = 720
    public static let graceRange = 1...2_880

    public var grace: TimeInterval {
        let minutes = graceMinutes.map { min(max($0, Self.graceRange.lowerBound), Self.graceRange.upperBound) } ?? Self.defaultGraceMinutes
        return TimeInterval(minutes) * 60
    }

    public init(id: UUID = UUID(), title: String, schedule: RoutineSchedule, action: RoutineAction, delivery: RoutineDelivery = .notch,
                paused: Bool = false, createdAt: Date, nextFire: Date? = nil, note: String? = nil, graceMinutes: Int? = nil,
                playbook: PlaybookReference? = nil) {
        self.id = id; self.title = title; self.schedule = schedule; self.action = action; self.delivery = delivery
        self.paused = paused; self.createdAt = createdAt; self.nextFire = nextFire; self.note = note; self.graceMinutes = graceMinutes
        self.playbook = playbook
    }

    public static func validate(_ schedule: RoutineSchedule, allowTestInterval: Bool) throws {
        func clock(_ hour: Int, _ minute: Int) throws {
            guard (0...23).contains(hour), (0...59).contains(minute) else { throw DarvisError.unsupported("시각은 00:00부터 23:59까지로 써 주세요.") } // copy:prompt
        }
        switch schedule {
        case .once: break
        case .daily(let hour, let minute): try clock(hour, minute)
        case .weekly(let weekdays, let hour, let minute):
            try clock(hour, minute)
            guard !weekdays.isEmpty, weekdays.allSatisfy({ (1...7).contains($0) }) else {
                throw DarvisError.unsupported("요일을 하나 이상 골라 주세요(1 = 일요일 … 7 = 토요일).") // copy:prompt
            }
        case .every(let minutes):
            guard userMinutes.contains(minutes) || (allowTestInterval && (1...1440).contains(minutes)) else {
                throw DarvisError.unsupported("반복 간격은 15분부터 1440분(하루)까지예요.") // copy:prompt
            }
        }
    }

    public func next(after date: Date, in zone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func wall(_ components: DateComponents) -> Date? {
            var after = date
            for _ in 0..<4 {
                guard let candidate = calendar.nextDate(after: after, matching: components, matchingPolicy: .nextTime,
                                                        repeatedTimePolicy: .first, direction: .forward) else { return nil }
                let local = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: candidate)
                if let first = calendar.date(from: local), first < candidate, first.timeIntervalSince(candidate) > -7_200,
                   calendar.dateComponents([.hour, .minute], from: first) == calendar.dateComponents([.hour, .minute], from: candidate) {
                    after = candidate
                    continue
                }
                return candidate
            }
            return nil
        }
        switch schedule {
        case .once(let instant):
            return instant > date ? instant : nil
        case .daily(let hour, let minute):
            return wall(DateComponents(hour: hour, minute: minute, second: 0))
        case .weekly(let weekdays, let hour, let minute):
            return weekdays.compactMap { wall(DateComponents(hour: hour, minute: minute, second: 0, weekday: $0)) }.min()
        case .every(let minutes):
            guard minutes > 0 else { return nil }
            let step = Double(minutes) * 60
            let anchor = (createdAt.timeIntervalSinceReferenceDate / 60).rounded(.up) * 60
            let elapsed = date.timeIntervalSinceReferenceDate - anchor
            let index = elapsed < 0 ? 1 : (elapsed / step).rounded(.down) + 1
            return Date(timeIntervalSinceReferenceDate: anchor + index * step)
        }
    }

    public func missedCount(from stored: Date, to now: Date, in zone: TimeZone) -> Int { dueSlots(from: stored, to: now, in: zone).count }

    public func dueSlots(from stored: Date, to now: Date, in zone: TimeZone) -> (count: Int, latest: Date) {
        guard stored <= now else { return (0, stored) }
        if case .every(let minutes) = schedule, minutes > 0 {
            let step = Double(minutes) * 60
            let steps = ((now.timeIntervalSince(stored)) / step).rounded(.down)
            let latest = stored.addingTimeInterval(steps * step)
            return (Int(min(steps, 1_000_000_000)) + 1, latest)
        }
        var count = 1
        var cursor = stored
        while count < 100_000, let next = next(after: cursor, in: zone), next <= now { count += 1; cursor = next }
        return (count, cursor)
    }

    public func summary(in zone: TimeZone) -> String {
        [Self.when(schedule, in: zone), title, delivery == .notch ? "노치로 알려요" : "통화 창으로 알려요"].joined(separator: " · ")
    }

    public var summary: String { summary(in: .current) }

    public static func whenLine(_ schedule: RoutineSchedule, in zone: TimeZone) -> String { when(schedule, in: zone) }

    static func when(_ schedule: RoutineSchedule, in zone: TimeZone) -> String {
        func clock(_ hour: Int, _ minute: Int) -> String { String(format: "%02d:%02d", hour, minute) }
        switch schedule {
        case .once(let instant):
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "ko_KR")
            formatter.timeZone = zone
            formatter.dateFormat = "M월 d일 HH:mm"
            return "한 번 · " + formatter.string(from: instant)
        case .daily(let hour, let minute): return "매일 " + clock(hour, minute)
        case .weekly(let weekdays, let hour, let minute):
            let names = ["일", "월", "화", "수", "목", "금", "토"]
            let valid = weekdays.filter { (1...7).contains($0) }
            let order = valid.sorted { (($0 + 5) % 7) < (($1 + 5) % 7) }
            return "매주 " + order.map { names[$0 - 1] }.joined(separator: "·") + " " + clock(hour, minute)
        case .every(let minutes):
            return minutes % 60 == 0 ? "\(minutes / 60)시간마다" : "\(minutes)분마다"
        }
    }
}

public enum RoutineOutcome: String, Codable, Sendable {
    case ok, needsYou, failed, missed, skippedOverlap, cancelled
    case skippedLimit
    case skippedLogin
    case waiting
    public var title: String {
        switch self {
        case .ok: "완료"
        case .needsYou: "확인 필요"
        case .failed: "실패"
        case .missed: "놓침"
        case .skippedOverlap: "건너뜀(앞 실행 중)"
        case .cancelled: "취소됨"
        case .skippedLimit: "건너뜀(한도)"
        case .skippedLogin: "로그인 필요"
        case .waiting: "답 기다리는 중"
        }
    }
    public var isProblem: Bool { self == .failed || self == .missed || self == .skippedLogin }

    var legacy: RoutineOutcome {
        switch self {
        case .skippedLimit, .skippedLogin: .skippedOverlap
        case .waiting: .failed
        default: self
        }
    }
}

public struct RoutineRun: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var routineID: UUID
    public var routineTitle: String
    public var scheduledFor: Date
    public var startedAt: Date
    public var endedAt: Date?
    public var outcome: RoutineOutcome
    public var askedApproval: String?
    public var taskID: UUID?
    public var detail: String
    public var test: Bool
    public var missedCount: Int

    public static func history(_ runs: [RoutineRun], routineID: UUID, limit: Int) -> [RoutineRun] {
        Array(runs.filter { $0.routineID == routineID }
            .sorted { ($0.startedAt, $0.scheduledFor) > ($1.startedAt, $1.scheduledFor) }.prefix(limit))
    }

    public static let unfinishedDetail = "앱 종료로 끝나지 않음"
    public static let detailLimit = 500

    public init(id: UUID = UUID(), routineID: UUID, routineTitle: String, scheduledFor: Date, startedAt: Date, endedAt: Date? = nil,
                outcome: RoutineOutcome, askedApproval: String? = nil, taskID: UUID? = nil, detail: String, test: Bool = false, missedCount: Int = 0) {
        self.id = id; self.routineID = routineID; self.routineTitle = routineTitle; self.scheduledFor = scheduledFor
        self.startedAt = startedAt; self.endedAt = endedAt; self.outcome = outcome; self.askedApproval = askedApproval
        self.taskID = taskID; self.detail = detail; self.test = test; self.missedCount = missedCount
    }

    private enum CodingKeys: String, CodingKey {
        case id, routineID, routineTitle, scheduledFor, startedAt, endedAt, outcome, askedApproval, taskID, detail, test, missedCount
        case limitSkip, status
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        routineID = try c.decode(UUID.self, forKey: .routineID)
        routineTitle = try c.decode(String.self, forKey: .routineTitle)
        scheduledFor = try c.decode(Date.self, forKey: .scheduledFor)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        let stored = try c.decode(RoutineOutcome.self, forKey: .outcome)
        if let status = try c.decodeIfPresent(String.self, forKey: .status).flatMap(RoutineOutcome.init(rawValue:)), status.legacy == stored {
            outcome = status
        } else {
            outcome = try c.decodeIfPresent(Bool.self, forKey: .limitSkip) == true && stored == .skippedOverlap ? .skippedLimit : stored
        }
        askedApproval = try c.decodeIfPresent(String.self, forKey: .askedApproval)
        taskID = try c.decodeIfPresent(UUID.self, forKey: .taskID)
        detail = try c.decode(String.self, forKey: .detail)
        test = try c.decode(Bool.self, forKey: .test)
        missedCount = try c.decode(Int.self, forKey: .missedCount)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(routineID, forKey: .routineID)
        try c.encode(routineTitle, forKey: .routineTitle)
        try c.encode(scheduledFor, forKey: .scheduledFor)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encodeIfPresent(endedAt, forKey: .endedAt)
        try c.encode(outcome.legacy, forKey: .outcome)
        if outcome == .skippedLimit { try c.encode(true, forKey: .limitSkip) }
        if outcome.legacy != outcome { try c.encode(outcome.rawValue, forKey: .status) }
        try c.encodeIfPresent(askedApproval, forKey: .askedApproval)
        try c.encodeIfPresent(taskID, forKey: .taskID)
        try c.encode(detail, forKey: .detail)
        try c.encode(test, forKey: .test)
        try c.encode(missedCount, forKey: .missedCount)
    }
}

public enum RoutineLogin {
    static let phrases = ["not logged in", "not signed in", "codex login", "please log in", "please login", "login required",
                          "unauthorized", "로그인 필요", "로그인이 필요"]

    public static func reason(_ error: String) -> String? {
        let lower = error.lowercased()
        guard phrases.contains(where: { lower.contains($0) }) else { return nil }
        return RoutineText.clean(error.split(separator: "\n").first.map(String.init) ?? error, limit: 120)
    }
}

public enum RoutineText {
    public static func clean(_ text: String, limit: Int) -> String {
        let scrubbed = SecretText.scrub(text)
        guard scrubbed.count > limit else { return scrubbed }
        return String(scrubbed.prefix(max(0, limit - 1))) + "…"
    }
}

public enum RoutineQuiet: Equatable, Sendable {
    case nothing
    case failed(String)

    public static let noUpdate = "routine_no_update"
    public static let failurePrefix = "routine_report_failure:"
    public static let noUpdateDetail = "알릴 것 없음"
    public static let instruction = "(루틴: 알릴 것이 없으면 마지막 줄에 \(noUpdate), 해내지 못했으면 마지막 줄에 \(failurePrefix) <이유>)" // copy:prompt

    public static func parse(_ text: String) -> (marker: RoutineQuiet, rest: String)? {
        var lines = text.components(separatedBy: .newlines)
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        guard let last = lines.last?.trimmingCharacters(in: .whitespaces) else { return nil }
        let rest = lines.dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if last == noUpdate { return (.nothing, rest) }
        guard last.hasPrefix(failurePrefix) else { return nil }
        let reason = last.dropFirst(failurePrefix.count).trimmingCharacters(in: .whitespaces)
        return (.failed(reason.isEmpty ? "이유 없음" : reason), rest)
    }
}
