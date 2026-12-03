import Foundation

public enum HomeDeck {
    public static let enabledKey = "darvis.home.enabled"
    public static let enabledSetting = Setting(enabledKey, default: true)
    public static var enabled: Bool { enabledSetting.value() }
    public static let lastShownKey = "darvis.home.lastShown"
    public static let laterKey = "darvis.home.later"

    public static let maxCards = 3
    public static let minSleep: TimeInterval = 30 * 60
    public static let restAfterShown: TimeInterval = 3 * 60 * 60
    public static let foldAfter: TimeInterval = 10
    public static let titleLimit = 60
    public static let bodyLimit = 90

    public struct Turn: Sendable, Equatable {
        public var id: String
        public var title: String
        public var ask: String
        public var since: Date?
        public init(id: String, title: String, ask: String, since: Date?) {
            self.id = id; self.title = title; self.ask = ask; self.since = since
        }
    }

    public struct Offer: Sendable, Equatable {
        public var id: String
        public var question: String
        public var reason: String
        public var canStart: Bool
        public var waitingList: Bool
        public init(id: String, question: String, reason: String, canStart: Bool, waitingList: Bool = false) {
            self.id = id; self.question = question; self.reason = reason; self.canStart = canStart; self.waitingList = waitingList
        }

        public init(_ offer: PlateOffer) {
            self.init(id: offer.id, question: offer.question, reason: offer.reason, canStart: !offer.needsAlex,
                      waitingList: offer.kind == .waitingCards)
        }
    }

    public struct Input: Sendable {
        public var turns: [Turn]
        public var offer: Offer?
        public var goals: [Goal]
        public var later: Set<String>
        public var now: Date
        public init(turns: [Turn], offer: Offer?, goals: [Goal], later: Set<String> = [], now: Date) {
            self.turns = turns; self.offer = offer; self.goals = goals; self.later = later; self.now = now
        }
    }

    public static func cards(_ input: Input) -> [HomeCard] {
        var waiting: [(since: Date, card: HomeCard)] = []
        for goal in input.goals where goal.status.isOpen && goal.waitingOnAlex {
            waiting.append((goal.updatedAt, card(waitingGoal: goal)))
        }
        for turn in input.turns {
            waiting.append((turn.since ?? .distantFuture, card(turn: turn)))
        }
        var ordered = waiting.enumerated().sorted { a, b in
            a.element.since != b.element.since ? a.element.since < b.element.since : a.offset < b.offset
        }.map(\.element.card)
        if let offer = input.offer, offer.canStart, !(offer.waitingList && !input.turns.isEmpty) { ordered.append(card(offer: offer)) }
        let working = input.goals.filter { $0.status == .active && !$0.waitingOnAlex }
            .sorted { ($0.lastBeat?.at ?? $0.createdAt) > ($1.lastBeat?.at ?? $1.createdAt) }
        ordered += working.map { card(workingGoal: $0, now: input.now) }
        var seen: Set<String> = []
        var out: [HomeCard] = []
        for card in ordered where !input.later.contains(card.id) && seen.insert(card.id).inserted {
            out.append(card)
            if out.count == maxCards { break }
        }
        return out
    }

    static func card(turn: Turn) -> HomeCard {
        HomeCard(kind: .dasks, id: "dasks|" + turn.id, source: "내 차례", title: cut(turn.title, titleLimit),
                 body: cut(turn.ask, bodyLimit), primary: .openDasksCard(turn.id))
    }

    static func card(waitingGoal goal: Goal) -> HomeCard {
        let body = [goal.nextStep, goal.state, goal.doneWhen].first { !$0.trimmed.isEmpty } ?? ""
        return HomeCard(kind: .goal, id: "goal|" + goal.id.uuidString, source: "목표 · 내 차례", title: cut(goal.title, titleLimit),
                        body: cut(body, bodyLimit), primary: .openGoal(goal.id))
    }

    static func card(offer: Offer) -> HomeCard {
        HomeCard(kind: .offer, id: "offer|" + offer.id, source: "맡길 일", title: cut(offer.question, titleLimit),
                 body: cut(offer.reason, bodyLimit), primary: .takeOffer(offer.id))
    }

    static func card(workingGoal goal: Goal, now: Date) -> HomeCard {
        let body = [goal.lastBeat?.line ?? "", goal.state, goal.nextStep].first { !$0.trimmed.isEmpty } ?? ""
        return HomeCard(kind: .goal, id: "goal|" + goal.id.uuidString, source: "목표 · " + dayCount(since: goal.createdAt, now: now),
                        title: cut(goal.title, titleLimit), body: cut(body, bodyLimit), primary: .openGoal(goal.id))
    }

    public static func cut(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard line.count > limit else { return line }
        return String(line.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    public static func shouldShow(enabled: Bool, cardCount: Int, slept: TimeInterval?, lastShown: Date?, now: Date) -> Bool {
        guard enabled, cardCount > 0, let slept, slept >= minSleep else { return false }
        if let lastShown, now.timeIntervalSince(lastShown) < restAfterShown { return false }
        return !DecisionPingClock.isQuiet(now)
    }

    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? TimeZone(secondsFromGMT: 9 * 3600)!
        calendar.locale = Locale(identifier: "ko_KR")
        return calendar
    }

    public static func countWord(_ count: Int) -> String {
        switch count {
        case ...1: "한"
        case 2: "두"
        default: "세"
        }
    }

    public static func greeting(count: Int) -> String {
        "오늘은 이 \(countWord(count)) 가지만 보면 돼요." // copy:voice
    }

    public static func dayLine(_ now: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEEE a h:mm"
        return formatter.string(from: now)
    }

    public static func dayCount(since start: Date, now: Date) -> String {
        let calendar = calendar
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: now)).day ?? 0
        return days <= 0 ? "오늘" : "\(days)일째"
    }

    public static func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public static func laterToday(_ stored: [String: String], now: Date) -> Set<String> {
        let today = dayKey(now)
        return Set(stored.filter { $0.value == today }.keys)
    }
}

public struct HomeCard: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case dasks, offer, goal }

    public enum Secondary: Sendable, Equatable {
        case later
        public var title: String { "나중에" }
    }

    public enum Action: Sendable, Equatable {
        case openDasksCard(String)
        case takeOffer(String)
        case openGoal(UUID)

        public var title: String {
            switch self {
            case .openDasksCard, .openGoal: "열기"
            case .takeOffer: "맡기기"
            }
        }
    }

    public let kind: Kind
    public let id: String
    public let source: String
    public let title: String
    public let body: String
    public let primary: Action
    public let secondary: Secondary = .later

    public init(kind: Kind, id: String, source: String, title: String, body: String, primary: Action) {
        self.kind = kind; self.id = id; self.source = source; self.title = title; self.body = body; self.primary = primary
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
