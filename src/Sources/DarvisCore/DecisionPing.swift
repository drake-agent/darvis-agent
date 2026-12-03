import Foundation

public struct DecisionPingItem: Codable, Sendable, Equatable {
    public static let dasks = "dasks"
    public let key: String
    public let card: String
    public let title: String
    public let body: String
    public internal(set) var category: String
    public let source: String
    public let raisedAt: Date
    public let expiresAt: Date?
    public var board: String?

    public init(key: String, card: String, title: String, body: String, category: String, source: String = DecisionPingItem.dasks,
                raisedAt: Date, expiresAt: Date? = nil, board: String? = nil) {
        self.key = key; self.card = card; self.title = title; self.body = body; self.category = category
        self.source = source; self.raisedAt = raisedAt; self.expiresAt = expiresAt; self.board = board
    }

    public var id: String { "darvis.decision." + DasksTurns.digest(key) }
}

public enum DecisionPingClock {
    static let offset: TimeInterval = 9 * 3600
    static let day: TimeInterval = 86_400

    public static func isQuiet(_ date: Date) -> Bool {
        let t = date.timeIntervalSince1970 + offset
        let second = t - (t / day).rounded(.down) * day
        return second >= 22 * 3600 || second < 7 * 3600
    }

    public static func nextMorning(after date: Date) -> Date {
        let t = date.timeIntervalSince1970 + offset
        var morning = (t / day).rounded(.down) * day + 7 * 3600
        if morning <= t { morning += day }
        return Date(timeIntervalSince1970: morning - offset)
    }
}

public enum DecisionPingCategories {
    public struct Category: Sendable, Equatable {
        public let id: String
        public let choices: [String]
    }

    public static let openAction = "darvis.decision.open"
    static let choicePrefix = "darvis.decision.choice."
    static let openOnly = Category(id: "darvis.decision.open-only", choices: [])
    static let askPrefix = "darvis.decision.v2.ask."
    static let signPrefix = "darvis.decision.v2.sign."

    public static let all: [Category] = {
        var out = [openOnly]
        let letters = ["A", "B", "C", "D"]
        for n in 1...letters.count {
            for none in [false, true] {
                let choices = Array(letters.prefix(n)) + (none ? ["none"] : [])
                out.append(Category(id: askPrefix + choices.joined(separator: "."), choices: choices))
            }
        }
        let signs = DasksChoice.allCases.map(\.rawValue)
        for mask in 1..<(1 << signs.count) {
            let choices = signs.indices.filter { mask & (1 << $0) != 0 }.map { signs[$0] }
            out.append(Category(id: signPrefix + choices.joined(separator: "."), choices: choices))
        }
        return out
    }()

    public static func best(ask: Bool, offered: [String]) -> Category {
        let prefix = ask ? askPrefix : signPrefix
        let fits = all.filter { $0.id.hasPrefix(prefix) && Set($0.choices).isSubset(of: offered) }
        return fits.max { $0.choices.count < $1.choices.count } ?? openOnly
    }

    public static func current(_ id: String) -> String {
        let ids = Set(all.map(\.id))
        if ids.contains(id) { return id }
        for (old, new) in [("darvis.decision.ask.", askPrefix), ("darvis.decision.sign.", signPrefix)] where id.hasPrefix(old) {
            let mapped = new + id.dropFirst(old.count)
            if ids.contains(mapped) { return mapped }
        }
        return openOnly.id
    }

    public static func action(_ choice: String) -> String { choicePrefix + choice }

    public static func choice(fromAction id: String) -> String? {
        id.hasPrefix(choicePrefix) ? String(id.dropFirst(choicePrefix.count)) : nil
    }

    public static func label(_ choice: String) -> String {
        if choice == "none" { return "둘 다 아님" }
        return DasksChoice(rawValue: choice)?.label ?? choice
    }
}

public enum DecisionPing {
    static let questionLimit = 140
    static let lineLimit = 80

    public static func item(for turn: DasksTurn, now: Date) -> DecisionPingItem? {
        let key = turn.answerKey
        let title = "결정 필요 · \(turn.card.displayTitle)"
        let asked = turn.askFull.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("선택지") }
        let recLines = asked.filter { $0.hasPrefix("추천") }.map { shortened($0, lineLimit) }
        let question = shortened(asked.filter { !$0.hasPrefix("추천") }.joined(separator: " "), questionLimit)
        var lines = [question.isEmpty ? turn.card.displayTitle : question]
        let category: DecisionPingCategories.Category
        var checked = [title, turn.askFull]
        if let ask = turn.boardAsk, key.hasPrefix("ask|") {
            lines += ask.options.map { "\($0.key) · \(shortened($0.text, lineLimit))" }
            if let rec = ask.rec {
                let why = rec.why?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                lines.append(why.isEmpty ? "추천: \(rec.key)" : "추천: \(rec.key) · \(shortened(why, lineLimit))")
            } else {
                lines += recLines
            }
            checked += ask.options.map(\.text) + [ask.rec?.why ?? "", ask.request.scope]
            category = DecisionPingCategories.best(ask: true, offered: ask.request.choices)
        } else if let decision = turn.decision, key.hasPrefix("decision|") {
            let scopeRec = decision.scope.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.hasPrefix("추천") }.map { shortened($0, lineLimit) }
            lines += decision.choices.map(\.label) + recLines + scopeRec.filter { !recLines.contains($0) }
            checked.append(decision.scope)
            category = DecisionPingCategories.best(ask: false, offered: decision.choices.map(\.rawValue))
        } else {
            return nil
        }
        guard !checked.contains(where: DasksRequests.holdsSecret) else { return nil }
        return DecisionPingItem(key: key, card: turn.card.id, title: title, body: lines.joined(separator: "\n"),
                                category: category.id, raisedAt: now)
    }

    static func shortened(_ text: String, _ limit: Int) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }
}

public struct DecisionPingPlan: Sendable, Equatable {
    public var deliver: [DecisionPingItem] = []
    public var withdraw: [String] = []
    public var expired: [DecisionPingItem] = []
    public var isEmpty: Bool { deliver.isEmpty && withdraw.isEmpty && expired.isEmpty }
}

public struct DecisionPingPlanner {
    struct State: Codable, Equatable {
        var pinged: [String] = []
        var held: [DecisionPingItem] = []
        var shown: [DecisionPingItem] = []
    }

    public static let awayKey = "darvis.decisionPing.away"
    static let pingedCap = 2_000
    static let shownCap = 300

    private let defaults: UserDefaults
    private let stateKey: String
    private let origin: String

    public init(board: URL, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        origin = DasksRequests.origin(board)
        stateKey = MachineMigration.isLegacyBoard(board) ? "darvis.decisionPing" : "darvis.decisionPing." + DasksRequests.origin(board)
    }

    public var away: Bool { defaults.bool(forKey: Self.awayKey) }
    public func setAway(_ on: Bool) { defaults.set(on, forKey: Self.awayKey) }
    public var held: [DecisionPingItem] { load().held }
    public var shown: [DecisionPingItem] { load().shown }

    public func observe(_ turns: [DasksTurn], now: Date) -> DecisionPingPlan {
        var state = load()
        let pinged = Set(state.pinged)
        let byAge = turns.sorted { ($0.card.updated ?? "", $0.id) < ($1.card.updated ?? "", $1.id) }
        for turn in byAge where !pinged.contains(turn.answerKey) {
            guard let item = DecisionPing.item(for: turn, now: now) else { continue }
            state.pinged.append(item.key)
            state.held.append(item)
        }
        return step(&state, now: now, open: Set(turns.map(\.answerKey)))
    }

    public func raise(_ item: DecisionPingItem, now: Date) -> DecisionPingPlan {
        var state = load()
        if !state.pinged.contains(item.key) {
            state.pinged.append(item.key)
            state.held.append(item)
        }
        return step(&state, now: now, open: nil)
    }

    public func release(now: Date, open: Set<String>?) -> DecisionPingPlan {
        var state = load()
        return step(&state, now: now, open: open)
    }

    private func step(_ state: inout State, now: Date, open: Set<String>?) -> DecisionPingPlan {
        var plan = DecisionPingPlan()
        let isExpired = { (item: DecisionPingItem) in item.expiresAt.map { $0 <= now } ?? false }
        plan.expired = state.held.filter(isExpired) + state.shown.filter(isExpired)
        plan.withdraw = state.shown.filter(isExpired).map(\.id)
        state.held.removeAll(where: isExpired)
        state.shown.removeAll(where: isExpired)
        if let open {
            let closed = { (item: DecisionPingItem) in item.source == DecisionPingItem.dasks && !open.contains(item.key) }
            plan.withdraw += state.shown.filter(closed).map(\.id)
            state.shown.removeAll(where: closed)
            state.held.removeAll(where: closed)
        }
        if !DecisionPingClock.isQuiet(now), !away {
            let confirmed = { (item: DecisionPingItem) in open != nil || item.source != DecisionPingItem.dasks }
            plan.deliver = state.held.filter(confirmed).map { item in
                var item = item
                item.board = origin
                item.category = DecisionPingCategories.current(item.category)
                return item
            }
            state.shown = Array((state.shown + plan.deliver).suffix(Self.shownCap))
            state.held.removeAll(where: confirmed)
        }
        state.pinged = Array(state.pinged.suffix(Self.pingedCap))
        save(state)
        return plan
    }

    private func load() -> State {
        guard let data = defaults.data(forKey: stateKey), let state = try? JSONDecoder().decode(State.self, from: data) else { return State() }
        return state
    }

    private func save(_ state: State) {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: stateKey) }
    }
}

public enum DecisionPingPush {
    public static let field = "decision"
    public static let maxBytes = 4_096

    public static func payload(_ item: DecisionPingItem) -> Data? {
        var kept = item.body.count
        while true {
            let body = kept == item.body.count ? item.body : String(item.body.prefix(kept)) + "…"
            var ping = ["key": item.key, "card": item.card]
            if let board = item.board { ping["board"] = board }
            let object: [String: Any] = [
                "aps": ["alert": ["title": item.title, "body": body], "category": DecisionPingCategories.current(item.category), "sound": "default"],
                field: ping,
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return nil }
            if data.count <= maxBytes { return data }
            guard kept > 0 else { return nil }
            kept = max(0, kept - max(1, (data.count - maxBytes) / 4))
        }
    }

    public static func board(userInfo: [AnyHashable: Any]) -> String? {
        (userInfo[field] as? [String: Any])?["board"] as? String
    }

    public static func key(userInfo: [AnyHashable: Any]) -> String? {
        guard let key = (userInfo[field] as? [String: Any])?["key"] as? String, !key.isEmpty else { return nil }
        return key
    }
}
