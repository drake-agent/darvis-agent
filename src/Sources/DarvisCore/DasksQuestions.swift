import Foundation

public struct DasksQuestionsDoc: Decodable, Sendable, Equatable {
    public let day: String?
    public let items: [DasksQuestion]

    enum CodingKeys: String, CodingKey { case day, items }

    public init(day: String? = nil, items: [DasksQuestion]) { self.day = day; self.items = items }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        day = try? c.decode(String.self, forKey: .day)
        items = try c.decode([Lossy<DasksQuestion>].self, forKey: .items).compactMap(\.value)
    }
}

public struct DasksQuestion: Decodable, Sendable, Equatable, Identifiable {
    public let key: String
    public let text: String
    public let ageDays: Double?
    public let bundle: Bool
    public let cards: [DasksQuestionCard]
    public var id: String { key }

    enum CodingKeys: String, CodingKey { case key, text, bundle, cards, ageDays = "age_days" }

    public init(key: String, text: String, ageDays: Double? = nil, bundle: Bool = false, cards: [DasksQuestionCard]) {
        self.key = key; self.text = text; self.ageDays = ageDays; self.bundle = bundle; self.cards = cards
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        text = try c.decode(String.self, forKey: .text)
        ageDays = try? c.decode(Double.self, forKey: .ageDays)
        bundle = (try? c.decode(Bool.self, forKey: .bundle)) == true
        cards = try c.decode([Lossy<DasksQuestionCard>].self, forKey: .cards).compactMap(\.value)
    }

    public var approvable: [DasksQuestionCard] { cards.filter { $0.approveRequest != nil } }
    public var skipped: Int { cards.count - approvable.count }

    public var ageLabel: String? {
        guard let ageDays, ageDays.isFinite, ageDays >= 0 else { return nil }
        let days = Int(ageDays.rounded(.down))
        return days == 0 ? "오늘" : "\(days)일째"
    }

    public func dropping(_ answered: Set<String>) -> DasksQuestion {
        DasksQuestion(key: key, text: text, ageDays: ageDays, bundle: bundle,
                      cards: cards.filter { card in card.decisionKey.map { !answered.contains($0) } ?? true })
    }
}

public struct DasksQuestionCard: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let pr: String?
    public let status: String?
    public let decisionRequest: DasksDecisionRequest?
    public let hasAlexAsk: Bool

    enum CodingKeys: String, CodingKey { case id, title, pr, status, decisionRequest = "decision_request", alexAsk = "alex_ask" }

    public init(id: String, title: String, pr: String? = nil, status: String? = nil,
                decisionRequest: DasksDecisionRequest? = nil, hasAlexAsk: Bool = false) {
        self.id = id; self.title = title; self.pr = pr; self.status = status
        self.decisionRequest = decisionRequest; self.hasAlexAsk = hasAlexAsk
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decode(String.self, forKey: .title)) ?? id
        let pr = (try? c.decode(String.self, forKey: .pr))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.pr = pr.isEmpty ? nil : pr
        let status = (try? c.decode(String.self, forKey: .status)) ?? ""
        self.status = status.isEmpty ? nil : status
        decisionRequest = try? c.decode(DasksDecisionRequest.self, forKey: .decisionRequest)
        hasAlexAsk = c.contains(.alexAsk) && (try? c.decodeNil(forKey: .alexAsk)) == false
    }

    public var decision: DasksDecisionRequest? {
        guard let request = decisionRequest, request.card == id else { return nil }
        return request
    }

    public var approveRequest: DasksDecisionRequest? {
        guard !hasAlexAsk, let request = decision, request.choices.contains(.approve) else { return nil }
        return request
    }

    public var decisionKey: String? { decision?.answerKey }

    public var prNumber: String? {
        guard let pr, let range = pr.range(of: #"/pull/(\d+)"#, options: .regularExpression) else { return nil }
        return "#" + pr[range].dropFirst("/pull/".count)
    }
}

public struct DasksCardProgress: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public let at: String
        public let actor: String
        public let action: String
        public let detail: String
        public init(at: String, actor: String, action: String, detail: String) {
            self.at = at; self.actor = actor; self.action = action; self.detail = detail
        }
    }
    public let id: String
    public let title: String
    public let status: String
    public let now: String?
    public let pr: String?
    public let result: String?
    public let activity: [Entry]

    public static let activityLimit = 8

    public init(id: String, title: String, status: String, now: String? = nil, pr: String? = nil, result: String? = nil, activity: [Entry] = []) {
        self.id = id; self.title = title; self.status = status; self.now = now; self.pr = pr; self.result = result; self.activity = activity
    }

    public static func decode(_ data: Data, id: String) throws(DasksBoardError) -> DasksCardProgress {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw .offline("진행 답을 읽지 못했어요") }
        let card = (object["task"] as? [String: Any]) ?? object
        guard card["id"] as? String == id else { throw .offline("진행 답이 다른 카드예요") }
        func text(_ key: String) -> String? {
            guard let raw = card[key] as? String else { return nil }
            let s = SecretText.scrub(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            return s.isEmpty ? nil : s
        }
        let entries = ((card["activity"] as? [[String: Any]]) ?? []).suffix(activityLimit).reversed().map { row -> Entry in
            let note = (row["note"] as? String).map(SecretText.scrub) ?? ""
            let move = [row["from"] as? String, row["to"] as? String].compactMap { $0 }.joined(separator: " → ")
            let detail = note.isEmpty ? move : note
            return Entry(at: row["at"] as? String ?? "", actor: row["actor"] as? String ?? "", action: row["action"] as? String ?? "",
                         detail: detail.replacingOccurrences(of: "\n", with: " "))
        }
        let ko = text("title_ko")
        return DasksCardProgress(id: id, title: ko ?? text("title") ?? id, status: text("status") ?? "", now: text("now"),
                                 pr: text("pr"), result: text("result"), activity: Array(entries))
    }
}

public extension DasksDecisionRequest {
    var answerKey: String { "decision|\(card)|\(revision)|\(DasksTurns.digest(scope))" }
}

public extension DasksRequests {
    static func questions(_ board: URL) -> URLRequest {
        var r = URLRequest(url: board.appendingPathComponent("api/questions"))
        r.timeoutInterval = 20
        r.httpShouldHandleCookies = false
        return r
    }

    static func card(_ board: URL, id: String) -> URLRequest {
        var r = URLRequest(url: board.appendingPathComponent("api/tasks/" + escaped(id)))
        r.timeoutInterval = 20
        r.httpShouldHandleCookies = false
        return r
    }
}
