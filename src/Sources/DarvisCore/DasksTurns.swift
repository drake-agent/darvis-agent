import Foundation

public struct DasksCard: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let titleKo: String?
    public let status: String
    public let needsUser: String?
    public let needsUserOK: Bool
    public let awaiting: String?
    public let pr: String?
    public let prDraft: Bool
    public let prSummary: String?
    public let result: String?
    public let body: String?
    public let hasAlexAsk: Bool
    public let version: Int
    public let updated: String?
    public let now: String?
    public let nowState: String?
    public let claimedBy: String?
    public let specState: String?
    public let decisionRequest: DasksDecisionRequest?
    public var goal: String? = nil
    public var project: String? = nil

    /// `status` as a person reads it (a canvas card node); a status the board adds later shows as it came.
    public static func statusWord(_ status: String) -> String {
        switch status {
        case "todo": return StatusWord.waiting
        case "doing": return StatusWord.working
        case "review": return "리뷰 중"
        case "done": return StatusWord.done
        case "cancelled": return "취소됨"
        case "blocked": return "막힘"
        case "blocked-on-user": return "결정 필요"
        default: return status
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, status, awaiting, pr, result, body, version, updated, now
        case titleKo = "title_ko", needsUser = "needs_user", needsUserOK = "needs_user_ok", prDraft = "pr_draft", draft
        case prSummary = "pr_summary", alexAsk = "alex_ask", decisionRequest = "decision_request"
        case nowState = "now_state", claimedBy = "claimed_by", specState = "spec_state", goal, project
    }

    public init(id: String, title: String, titleKo: String? = nil, status: String, needsUser: String? = nil,
                needsUserOK: Bool = false, awaiting: String? = nil, pr: String? = nil, prDraft: Bool = false,
                prSummary: String? = nil, result: String? = nil, body: String? = nil, hasAlexAsk: Bool = false,
                version: Int = 0, updated: String? = nil, now: String? = nil, nowState: String? = nil,
                claimedBy: String? = nil, specState: String? = nil, decisionRequest: DasksDecisionRequest? = nil) {
        self.id = id; self.title = title; self.titleKo = titleKo; self.status = status; self.needsUser = needsUser
        self.needsUserOK = needsUserOK; self.awaiting = awaiting; self.pr = pr; self.prDraft = prDraft; self.prSummary = prSummary
        self.result = result; self.body = body; self.hasAlexAsk = hasAlexAsk; self.version = version; self.updated = updated
        self.now = now; self.nowState = nowState; self.claimedBy = claimedBy; self.specState = specState
        self.decisionRequest = decisionRequest
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decode(String.self, forKey: .title)) ?? id
        titleKo = Self.text(c, .titleKo)
        status = (try? c.decode(String.self, forKey: .status)) ?? ""
        needsUser = Self.text(c, .needsUser)
        needsUserOK = (try? c.decode(Bool.self, forKey: .needsUserOK)) == true
        awaiting = Self.text(c, .awaiting)
        pr = Self.text(c, .pr)
        prDraft = (try? c.decode(Bool.self, forKey: .prDraft)) == true || (try? c.decode(Bool.self, forKey: .draft)) == true
        prSummary = Self.text(c, .prSummary)
        result = Self.text(c, .result)
        body = Self.text(c, .body)
        if c.contains(.alexAsk), (try? c.decodeNil(forKey: .alexAsk)) == false {
            hasAlexAsk = (try? c.decode(Bool.self, forKey: .alexAsk)) ?? (try? c.decode(String.self, forKey: .alexAsk)).map { !$0.isEmpty } ?? true
        } else {
            hasAlexAsk = false
        }
        version = (try? c.decode(Int.self, forKey: .version)) ?? 0
        updated = Self.text(c, .updated)
        now = Self.text(c, .now)
        nowState = Self.text(c, .nowState)
        claimedBy = Self.text(c, .claimedBy)
        specState = Self.text(c, .specState)
        decisionRequest = try? c.decode(DasksDecisionRequest.self, forKey: .decisionRequest)
        goal = Self.text(c, .goal)
        project = Self.text(c, .project)
    }

    private static func text(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> String? {
        guard let s = try? c.decode(String.self, forKey: key) else { return nil }
        return s
    }

    public var displayTitle: String {
        let ko = titleKo?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ko.isEmpty ? title : ko
    }

    public var app: String { id.split(separator: ".", maxSplits: 1).first.map(String.init) ?? id }
}

public struct DasksDecisionRequest: Decodable, Sendable, Equatable {
    public let card: String
    public let revision: Int
    public let scope: String
    public let offered: [String]?

    enum CodingKeys: String, CodingKey { case card, revision, scope, offered = "choices" }

    public init(card: String, revision: Int, scope: String, offered: [String]? = nil) {
        self.card = card; self.revision = revision; self.scope = scope; self.offered = offered
    }

    public var choices: [DasksChoice] {
        if let offered {
            let listed = offered.compactMap { DasksChoice(rawValue: $0) }
            if !listed.isEmpty { return listed }
        }
        let line = scope.split(separator: "\n").first { $0.hasPrefix("asks:") }.map(String.init) ?? ""
        let found = DasksChoice.allCases.filter { line.range(of: $0.rawValue, options: .caseInsensitive) != nil }
        return found.isEmpty ? [.approve, .reject] : found
    }
}

public struct DasksAsk: Decodable, Sendable, Equatable {
    public struct Option: Decodable, Sendable, Equatable {
        public let key: String
        public let text: String
        public let effect: String?
        public init(key: String, text: String, effect: String? = nil) { self.key = key; self.text = text; self.effect = effect }
    }
    public struct Rec: Decodable, Sendable, Equatable {
        public let key: String
        public let why: String?
        public init(key: String, why: String? = nil) { self.key = key; self.why = why }
    }
    public struct Request: Decodable, Sendable, Equatable {
        public let card: String
        public let ask: String
        public let revision: Int
        public let scope: String
        public let choices: [String]
        public init(card: String, ask: String, revision: Int, scope: String, choices: [String]) {
            self.card = card; self.ask = ask; self.revision = revision; self.scope = scope; self.choices = choices
        }
    }
    public let card: String
    public let text: String
    public let options: [Option]
    public let rec: Rec?
    public let request: Request

    public init(card: String, text: String, options: [Option], rec: Rec?, request: Request) {
        self.card = card; self.text = text; self.options = options; self.rec = rec; self.request = request
    }

    public struct Button: Sendable, Equatable, Hashable {
        public let key: String
        public let label: String
    }

    public var buttons: [Button] {
        request.choices.map { key in
            if let option = options.first(where: { $0.key == key }) { return Button(key: key, label: "\(key) · \(option.text)") }
            return Button(key: key, label: key == "none" ? "둘 다 아님" : key)
        }
    }
}

public enum DasksChoice: String, CaseIterable, Sendable, Codable {
    case approve, reject, retry

    public var label: String {
        switch self {
        case .approve: "허용"
        case .reject: "거절"
        case .retry: "다시 하기"
        }
    }
}

public enum DasksTurnKind: String, CaseIterable, Sendable {
    case decide, approve, run

    public var label: String {
        switch self {
        case .decide: "결정"
        case .approve: "승인"
        case .run: "직접 할 일"
        }
    }
}

public struct DasksTurn: Sendable, Equatable, Identifiable {
    public let card: DasksCard
    public let kind: DasksTurnKind
    public let ask: String
    public let askFull: String
    public let boardAsk: DasksAsk?
    public var id: String { card.id }

    public init(card: DasksCard, kind: DasksTurnKind, ask: String, askFull: String, boardAsk: DasksAsk? = nil) {
        self.card = card; self.kind = kind; self.ask = ask; self.askFull = askFull; self.boardAsk = boardAsk
    }

    public var answerKey: String {
        if let a = boardAsk { return "ask|\(a.request.card)|\(a.request.ask)|\(a.request.revision)|\(DasksTurns.digest(a.request.scope))" }
        if let d = decision { return d.answerKey }
        return "note|\(card.id)|\(DasksTurns.digest(askFull))"
    }

    public var decision: DasksDecisionRequest? {
        guard let request = card.decisionRequest, request.card == card.id, request.revision == card.version else { return nil }
        return request
    }
}

public enum DasksTurns {
    public static func waitsOnUser(_ x: DasksCard) -> Bool {
        x.needsUserOK || x.awaiting == "user" || !(x.needsUser ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func hasOpenUserPr(_ x: DasksCard) -> Bool {
        let pr = (x.pr ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard pr.range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) != nil, !x.prDraft else { return false }
        let blob = "\(pr) \(x.prSummary ?? "")"
        return blob.range(of: #"\[draft\]|\bdraft\s+pr\b"#, options: [.regularExpression, .caseInsensitive]) == nil
    }

    public static func isTurn(_ x: DasksCard) -> Bool {
        x.status == "blocked-on-user" || (x.status == "review" && hasOpenUserPr(x) && waitsOnUser(x))
            || (x.status == "review" && x.decisionRequest != nil
                && (x.pr ?? "").trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) != nil)
    }

    public static func checkKind(_ needsUser: String?) -> DasksTurnKind {
        let s = needsUser ?? ""
        if s.range(of: #"승인|허락|허용|확인\s*받|\bapprov|\bOK\b|\ballow\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return .approve }
        if s.range(of: #"`[^`]+`|실행하|실행해|터미널|명령|보내|보낸다|요청하|복사해|붙여|설치하세요|\brun\b|\bssh\b|\bbash\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil { return .run }
        return .decide
    }

    public static func turnKind(_ x: DasksCard) -> DasksTurnKind {
        if x.hasAlexAsk { return .decide }
        if x.status == "review" { return .approve }
        return checkKind(x.needsUser)
    }

    public static func glanceRows(_ x: DasksCard) -> [(String, String)] {
        let body = x.body ?? ""
        guard let start = body.range(of: "## 한눈에\n") else { return [] }
        let rest = body[start.upperBound...]
        let block = rest.range(of: "\n## ").map { rest[..<$0.lowerBound] } ?? rest
        var rows: [(String, String)] = []
        for raw in block.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let colon = line.firstIndex(of: ":"), line.distance(from: line.startIndex, to: colon) <= 10, colon != line.startIndex {
                let key = String(line[..<colon])
                if key != "순위" { rows.append((key, line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))) }
            } else if !line.isEmpty, !rows.isEmpty {
                rows[rows.count - 1].1 += " " + line
            }
        }
        return rows
    }

    public static func turnAsk(_ x: DasksCard) -> String {
        let glance = glanceRows(x).first { $0.0 == "할 일" }?.1.trimmingCharacters(in: .whitespaces) ?? ""
        if x.status == "review" {
            if !glance.isEmpty { return glance }
            let summary = (x.prSummary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !summary.isEmpty { return summary }
            return firstLine(x.result)
        }
        let need = (x.needsUser ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return need.isEmpty ? glance : need
    }

    public static func firstLine(_ s: String?) -> String {
        (s ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    }

    public static func turns(_ cards: [DasksCard], asks: [DasksAsk] = [], answered: Set<String> = []) -> [DasksTurn] {
        let order: [DasksTurnKind: Int] = [.approve: 0, .decide: 1, .run: 2]
        let byCard = Dictionary(asks.map { ($0.card, $0) }, uniquingKeysWith: { first, _ in first })
        return cards.filter { isTurn($0) || byCard[$0.id] != nil }.map { card in
            if let boardAsk = byCard[card.id] {
                let full = boardAsk.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let ask = firstLine(full)
                return DasksTurn(card: card, kind: .decide, ask: ask.isEmpty ? card.displayTitle : ask,
                                 askFull: full.isEmpty ? card.displayTitle : full, boardAsk: boardAsk)
            }
            let full = turnAsk(card)
            let ask = firstLine(full)
            return DasksTurn(card: card, kind: turnKind(card), ask: ask.isEmpty ? card.displayTitle : ask,
                             askFull: full.isEmpty ? card.displayTitle : full)
        }.filter { !answered.contains($0.answerKey) }.sorted { a, b in
            let ka = order[a.kind] ?? 9, kb = order[b.kind] ?? 9
            if ka != kb { return ka < kb }
            if (a.card.updated ?? "") != (b.card.updated ?? "") { return (a.card.updated ?? "") < (b.card.updated ?? "") }
            return a.id < b.id
        }
    }

    public static func decodeAsks(_ data: Data) throws -> [DasksAsk] {
        struct Lossy: Decodable { let ask: DasksAsk?; init(from decoder: Decoder) throws { ask = try? DasksAsk(from: decoder) } }
        struct Doc: Decodable { let items: [Lossy] }
        return try JSONDecoder().decode(Doc.self, from: data).items.compactMap(\.ask)
    }

    public static func digest(_ s: String) -> String { String(StableHash.fnv1a(s), radix: 16) }

    public static func doingCards(_ cards: [DasksCard]) -> [DasksDoingCard] {
        cards.filter { $0.status == "doing" }
            .sorted { a, b in
                if (a.updated ?? "") != (b.updated ?? "") { return (a.updated ?? "") > (b.updated ?? "") }
                return a.id < b.id
            }
            .map {
                DasksDoingCard(id: $0.id, title: $0.displayTitle, app: $0.app, now: $0.now, nowState: $0.nowState,
                               claimedBy: $0.claimedBy, version: $0.version, updated: $0.updated)
            }
    }

    public static func decodeBoard(_ data: Data) throws -> [DasksCard] {
        struct Lossy: Decodable { let card: DasksCard?; init(from decoder: Decoder) throws { card = try? DasksCard(from: decoder) } }
        struct Wrapped: Decodable { let tasks: [Lossy] }
        if let list = try? JSONDecoder().decode([Lossy].self, from: data) { return list.compactMap(\.card) }
        return try JSONDecoder().decode(Wrapped.self, from: data).tasks.compactMap(\.card)
    }
}

public enum DasksTap: Sendable, Equatable {
    case decide(DasksDecisionRequest, DasksChoice, comment: String?)
    case answerAsk(DasksAsk.Request, choice: String, comment: String?)
    case answer(card: String, version: Int, text: String)

    public var card: String {
        switch self {
        case .decide(let request, _, _): request.card
        case .answerAsk(let request, _, _): request.card
        case .answer(let card, _, _): card
        }
    }
}

public struct DasksDraft: Sendable, Equatable {
    public static let toolName = "dasks_create_card"
    public let project: String
    public let title: String
    public let body: String
    public private(set) var milestone: String?
    public private(set) var boardProject: String?

    public init(project: String, title: String, body: String) throws(DasksBoardError) {
        let project = project.trimmingCharacters(in: .whitespaces).lowercased()
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DasksRequests.isAppID(project) else { throw .badText("프로젝트 id가 올바르지 않아요.") }
        guard !title.isEmpty, title.utf16.count <= 200, title.rangeOfCharacter(from: .newlines) == nil, Self.plain(title, newlines: false) else {
            throw .badText("제목은 한 줄, 200자 이하로 써 주세요.")
        }
        guard body.utf16.count <= 3_000, Self.plain(body, newlines: true) else { throw .badText("내용은 3,000자 이하로 써 주세요.") }
        self.project = project; self.title = title; self.body = body
        guard ![shown, title + "\n" + body, title + " " + body, title + body].contains(where: DasksRequests.holdsSecret),
              !Self.splitCredential(title, body), !Self.splitCredential(body, title) else {
            throw .badText(DasksRequests.secretRefusal)
        }
    }

    public func filed(milestone: String?, project name: String?) throws(DasksBoardError) -> DasksDraft {
        var out = self
        if let milestone = milestone?.trimmingCharacters(in: .whitespaces), !milestone.isEmpty {
            guard milestone.hasPrefix(project + ".m"), milestone.range(of: #"^[a-z][a-z0-9]{0,23}\.m[a-z0-9-]*$"#, options: .regularExpression) != nil else {
                throw .badText("마일스톤 id가 올바르지 않아요.")
            }
            out.milestone = milestone
        }
        if let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            guard name.count <= 60, name.rangeOfCharacter(from: .newlines) == nil, Self.plain(name, newlines: false),
                  !DasksRequests.holdsSecret(name) else { throw .badText("작은 프로젝트 이름은 한 줄, 60자 이하로 써 주세요.") }
            out.boardProject = name
        }
        return out
    }

    static func splitCredential(_ named: String, _ other: String) -> Bool {
        guard named.range(of: SecretText.keyNamePattern, options: .regularExpression) != nil
        else { return false }
        return other.split(whereSeparator: { $0.isWhitespace }).contains { word in
            let run = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`()[]{}<>,;"))
            guard run.count >= 16, !run.contains("://") else { return false }
            let mixed = run.contains(where: \.isUppercase) && run.contains(where: \.isLowercase) && run.contains(where: \.isNumber)
            return mixed || (run.count >= 32 && run.allSatisfy(\.isHexDigit))
        }
    }

    public var shown: String {
        "Dasks 카드 만들기\n프로젝트: \(project)\n제목: \(title)\n" + (body.isEmpty ? "내용: 없음" : "내용:\n\(body)")
    }

    static func plain(_ text: String, newlines: Bool) -> Bool {
        !text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (CharacterSet.controlCharacters.contains(scalar) && !(newlines && (v == 9 || v == 10)))
                || (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) || [0x061C, 0x200E, 0x200F].contains(v)
        }
    }
}

public enum DasksCreated: Sendable, Equatable {
    case created(String), replayed(String), idea(String)

    public var id: String {
        switch self {
        case .created(let id), .replayed(let id), .idea(let id): id
        }
    }

    public var isIdea: Bool { if case .idea = self { true } else { false } }

    public var line: String {
        switch self {
        case .created(let id): "카드를 만들었어요: \(id)"
        case .replayed(let id): "이미 만든 카드예요: \(id)"
        case .idea(let id): "할 일이 꽉 차서 아이디어로 넣었어요: \(id)"
        }
    }
}

public enum DasksBoardError: Error, Equatable, Sendable {
    case notLoggedIn
    case changed(String)
    case refused(Int, String)
    case badText(String)
    case offline(String)

    public var message: String {
        switch self {
        case .notLoggedIn: "Dasks 로그인이 필요해요."
        case .changed(let why): "카드가 그새 바뀌었어요. 다시 불러올게요. (\(why))"
        case .refused(let code, let why): "보드가 받지 않았어요 (\(code)): \(why)"
        case .badText(let why): why
        case .offline(let why): "보드에 닿지 않아요: \(why)"
        }
    }
}

public enum DasksRequests {
    public static let unsetBoard = URL(string: "http://dasks-board.invalid")!
    public static let unsetText = "Dasks 보드 주소 없음 · 설정 → 컴퓨터"
    public static let cookieName = "dasks_session"
    public static let csrfHeader = "x-dasks-csrf"

    public static func origin(_ board: URL) -> String {
        var c = URLComponents()
        c.scheme = board.scheme; c.host = board.host; c.port = board.port
        return c.url?.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? board.absoluteString
    }

    public static func cardPage(_ board: URL, card: String) -> URL? {
        guard var c = URLComponents(url: board, resolvingAgainstBaseURL: false) else { return nil }
        c.path = c.path.isEmpty ? "/" : c.path
        c.query = nil
        c.fragment = "/card/" + card
        return c.url
    }

    public static func tasks(_ board: URL) -> URLRequest {
        var r = URLRequest(url: board.appendingPathComponent("api/tasks"))
        r.timeoutInterval = 20
        return r
    }

    public static func isAppID(_ app: String) -> Bool {
        (1...40).contains(app.count) && app.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    public static func status(_ board: URL, app: String?) -> URLRequest {
        let path = app.map { "api/status/\($0)" } ?? "api/status"
        var c = URLComponents(url: board.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "format", value: "text")]
        var r = URLRequest(url: c.url!)
        r.timeoutInterval = 20
        r.httpShouldHandleCookies = false
        return r
    }

    public static func ready(_ board: URL, app: String?) -> URLRequest {
        var c = URLComponents(url: board.appendingPathComponent("api/ready"), resolvingAgainstBaseURL: false)!
        if let app { c.queryItems = [URLQueryItem(name: "goal", value: app)] }
        var r = URLRequest(url: c.url!)
        r.timeoutInterval = 20
        r.httpShouldHandleCookies = false
        return r
    }

    private static func post(_ board: URL, _ path: String) -> URLRequest {
        var r = URLRequest(url: board.appendingPathComponent(path))
        r.httpMethod = "POST"
        r.timeoutInterval = 20
        r.httpShouldHandleCookies = false
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(origin(board), forHTTPHeaderField: "Origin")
        return r
    }

    public static func login(_ board: URL, passphrase: String) -> URLRequest {
        var r = post(board, "api/session")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["method": "passphrase", "passphrase": passphrase])
        return r
    }

    public static func write(_ board: URL, tap: DasksTap, session: String, csrf: String) throws(DasksBoardError) -> URLRequest {
        let path: String
        let body: [String: Any]
        switch tap {
        case .decide(let request, let choice, let comment):
            guard request.choices.contains(choice) else { throw .badText("이 카드는 \(choice.label)를 받지 않아요.") }
            path = "api/decisions"
            body = try adding(comment, to: ["card": request.card, "revision": request.revision, "scope": request.scope, "choice": choice.rawValue])
        case .answerAsk(let request, let choice, let comment):
            guard request.choices.contains(choice) else { throw .badText("이 질문은 \(choice)를 받지 않아요.") }
            path = "api/asks/" + escaped(request.card) + "/answer"
            body = try adding(comment, to: ["ask": request.ask, "revision": request.revision, "scope": request.scope, "choice": choice])
        case .answer(let card, let version, let text):
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw .badText("답이 비어 있어요.") }
            guard text.count <= 2_000 else { throw .badText("답은 2,000자 이하로 써 주세요.") }
            guard !holdsSecret(text) else { throw .badText(secretRefusal) }
            path = "api/tasks/" + escaped(card)
            body = ["note": "Alex (Darvis): \(text)", "expected_version": version]
        }
        return signed(board, path, body: body, session: session, csrf: csrf)
    }

    public static func create(_ board: URL, draft: DasksDraft, session: String, csrf: String) -> URLRequest {
        var body: [String: Any] = ["goal": draft.project, "title": draft.title, "body": draft.body]
        if let milestone = draft.milestone { body["milestone"] = milestone }
        if let project = draft.boardProject { body["project"] = project }
        return signed(board, "api/tasks", body: body, session: session, csrf: csrf)
    }

    public static func message(_ board: URL, card: String, requestID: String, text: String, session: String, csrf: String) throws(DasksBoardError) -> URLRequest {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 8_000 else { throw .badText("카드 메시지가 비었거나 너무 길어요.") }
        guard !holdsSecret(text) else { throw .badText(secretRefusal) }
        guard requestID.range(of: #"^[A-Za-z0-9._:-]{8,64}$"#, options: .regularExpression) != nil else { throw .badText("요청 id가 올바르지 않아요.") }
        return signed(board, "api/tasks/" + escaped(card) + "/messages", body: ["request_id": requestID, "kind": "fyi", "text": text], session: session, csrf: csrf)
    }

    public static func board(_ board: URL) -> URLRequest {
        var r = URLRequest(url: board.appendingPathComponent("api/board"))
        r.timeoutInterval = 30
        r.httpShouldHandleCookies = false
        return r
    }

    static func signed(_ board: URL, _ path: String, body: [String: Any], session: String, csrf: String) -> URLRequest {
        var r = post(board, path)
        r.setValue("\(cookieName)=\(session)", forHTTPHeaderField: "Cookie")
        r.setValue(csrf, forHTTPHeaderField: csrfHeader)
        r.setValue("user", forHTTPHeaderField: "X-Goalboard-Actor")
        r.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return r
    }

    public static func live(_ board: URL, card: String) -> URLRequest {
        var r = URLRequest(url: board.appendingPathComponent("api/tasks/" + escaped(card) + "/live"))
        r.timeoutInterval = 20
        r.httpShouldHandleCookies = false
        return r
    }

    public static func stats(_ board: URL) -> URLRequest {
        var r = URLRequest(url: board.appendingPathComponent("api/stats"))
        r.timeoutInterval = 20
        r.httpShouldHandleCookies = false
        return r
    }

    public static func events(_ board: URL) -> URLRequest {
        var r = URLRequest(url: board.appendingPathComponent("api/events"))
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        r.timeoutInterval = 300
        r.httpShouldHandleCookies = false
        return r
    }

    private static func adding(_ comment: String?, to body: [String: Any]) throws(DasksBoardError) -> [String: Any] {
        guard let comment = comment?.trimmingCharacters(in: .whitespacesAndNewlines), !comment.isEmpty else { return body }
        guard !holdsSecret(comment) else { throw .badText(secretRefusal) }
        guard commentOK(comment) else { throw .badText("메모는 한 줄, 500자 이하, < > 없이 써 주세요.") }
        return body.merging(["comment": comment]) { _, new in new }
    }

    public static func asks(_ board: URL) -> URLRequest {
        var r = URLRequest(url: board.appendingPathComponent("api/asks"))
        r.timeoutInterval = 20
        return r
    }

    static func escaped(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
    }

    public static func holdsSecret(_ text: String) -> Bool {
        SecretText.containsCredentials(text) || SecretText.scrub(text) != text
    }

    public static let secretRefusal = "인증키나 비밀번호로 보이는 내용은 보드에 쓰지 않아요. 지운 뒤 다시 써 주세요."

    public static func commentOK(_ s: String) -> Bool {
        s.count <= 500 && !s.contains("<") && !s.contains(">") && !s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    public static func session(fromSetCookie header: String?) -> String? {
        guard let header else { return nil }
        for part in header.split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces)
            if kv.hasPrefix(cookieName + "=") { let v = String(kv.dropFirst(cookieName.count + 1)); return v.isEmpty ? nil : v }
        }
        return nil
    }
}

public struct DasksGoal: Decodable, Sendable, Equatable {
    public struct Milestone: Decodable, Sendable, Equatable {
        public let id: String
        public let status: String?
        public init(id: String, status: String?) { self.id = id; self.status = status }
    }
    public let id: String
    public let repo: String?
    public let versionTarget: String?
    public let milestones: [Milestone]

    enum CodingKeys: String, CodingKey { case id, repo, milestones, versionTarget = "version_target" }

    public init(id: String, repo: String?, versionTarget: String? = nil, milestones: [Milestone]) {
        self.id = id; self.repo = repo; self.versionTarget = versionTarget; self.milestones = milestones
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        repo = try? c.decode(String.self, forKey: .repo)
        versionTarget = try? c.decode(String.self, forKey: .versionTarget)
        milestones = (try? c.decode([Lossy<Milestone>].self, forKey: .milestones))?.compactMap(\.value) ?? []
    }

    public var activeMilestone: String? {
        if let target = versionTarget, milestones.contains(where: { $0.id == target }) { return target }
        return (milestones.first { $0.status == "active" } ?? milestones.first)?.id
    }

    public static func goal(remote: String?, folder: String, in goals: [DasksGoal]) -> DasksGoal? {
        if let remote = remote.flatMap(Self.repoName), let goal = goals.first(where: { $0.repo.flatMap(Self.repoName) == remote }) { return goal }
        let name = URL(fileURLWithPath: folder).lastPathComponent.lowercased()
        return goals.first { $0.id == name }
    }

    public static func repoName(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: #"\.git$"#, with: "", options: .regularExpression)
        guard let match = trimmed.range(of: #"([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$"#, options: .regularExpression) else { return nil }
        return String(trimmed[match]).lowercased()
    }

    public static func decode(_ data: Data) throws -> [DasksGoal] {
        struct Doc: Decodable { let goals: [Lossy<DasksGoal>] }
        return try JSONDecoder().decode(Doc.self, from: data).goals.compactMap(\.value)
    }
}

struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
