import Foundation
import DarvisCore

public struct LivePageError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct LivePageBoard: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    public enum Path: Sendable, Equatable { case tasks, asks, card(String) }

    public static let groupLimit = 40
    let board: @Sendable () -> URL
    let transport: Transport

    public init(board: @escaping @Sendable () -> URL = { DasksBoardClient.savedBoard() }, transport: @escaping Transport = LivePageBoard.urlSession) {
        self.board = board; self.transport = transport
    }

    public static let urlSession: Transport = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        return { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
    }()

    public static func request(_ board: URL, _ path: Path) -> URLRequest {
        let url: URL
        switch path {
        case .tasks: url = board.appendingPathComponent("api/tasks")
        case .asks: url = board.appendingPathComponent("api/asks")
        case .card(let id): url = board.appendingPathComponent("api/tasks").appendingPathComponent(id)
        }
        var r = URLRequest(url: url)
        r.httpMethod = "GET"
        r.timeoutInterval = 20
        r.httpShouldHandleCookies = false
        return r
    }

    private func get(_ path: Path) async throws -> (Data, Int) {
        guard DarvisProfile.allowsEstate("live page board") else { throw LivePageError("이 Darvis에서는 Dasks 보드를 쓰지 않아요.") }
        let board = board()
        guard board != DasksRequests.unsetBoard else { throw LivePageError(DasksRequests.unsetText) }
        do {
            let (data, response) = try await transport(Self.request(board, path))
            return (data, response.statusCode)
        } catch let error as LivePageError { throw error }
        catch { throw LivePageError("보드에 닿지 않아요: \(error.localizedDescription)") }
    }

    public func build(_ kind: LivePageKind, now: Date, zone: TimeZone) async throws -> (blocks: [LiveBlock], missing: Bool) {
        switch kind {
        case .note: return ([], false)
        case .dasksBoard:
            return (Self.boardBlocks(try await cards(), now: now, zone: zone), false)
        case .dasksWaiting:
            let all = try await cards()
            let (data, status) = try await get(.asks)
            guard status == 200, let asks = try? DasksTurns.decodeAsks(data) else { throw LivePageError("질문 목록을 읽지 못했어요 (\(status)).") }
            return (Self.waitingBlocks(DasksTurns.turns(all, asks: asks.filter { LivePage.isDarvisCard($0.card) })), false)
        case .dasksCard(let id):
            guard LivePage.isDarvisCard(id) else { throw LivePageError(Self.notDarvis(id)) }
            let (data, status) = try await get(.card(id))
            if status == 404 { return ([LiveBlock(key: "card:\(id):missing", content: .markdown("보드에서 `\(id)` 카드를 찾지 못했어요."))], true) }
            guard status == 200, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw LivePageError("카드를 읽지 못했어요 (\(status)).")
            }
            let card = (object["task"] as? [String: Any]) ?? object
            guard card["id"] as? String == id else { throw LivePageError("보드가 다른 카드를 돌려줬어요.") }
            return (Self.cardBlocks(card, id: id), false)
        }
    }

    public static func notDarvis(_ id: String) -> String { "Darvis 카드(darvis.로 시작)만 페이지로 열 수 있어요: \(id.isEmpty ? "(빈 id)" : id)" }

    private func cards() async throws -> [DasksCard] {
        let (data, status) = try await get(.tasks)
        guard status == 200 else { throw LivePageError("보드가 답하지 않았어요 (\(status)).") }
        guard let all = try? DasksTurns.decodeBoard(data) else { throw LivePageError("보드 답을 읽지 못했어요.") }
        return all.filter { LivePage.isDarvisCard($0.id) }
    }

    public static func title(_ kind: LivePageKind) -> String {
        switch kind {
        case .dasksBoard: "Darvis 보드 오늘"
        case .dasksWaiting: "나를 기다리는 Darvis 카드"
        case .dasksCard(let id): "카드 \(id)"
        case .note: "메모"
        }
    }

    static let groups: [(key: String, heading: String)] = [("doing", "진행 중"), ("review", "리뷰"), ("waiting", "Alex 차례"),
                                                           ("todo", "할 일"), ("blocked", "막힘"), ("done-today", "오늘 끝남"), ("other", "기타")]

    static func group(_ card: DasksCard, today: String, zone: TimeZone) -> String? {
        if DasksTurns.isTurn(card) { return "waiting" }
        switch card.status {
        case "cancelled": return nil
        case "doing", "review", "todo": return card.status
        case "blocked", "blocked-on-spec": return "blocked"
        case "done": return day(card.updated, zone: zone) == today ? "done-today" : nil
        default: return "other"
        }
    }

    static func day(_ stamp: String?, zone: TimeZone) -> String? {
        guard let stamp else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = parser.date(from: stamp) ?? { parser.formatOptions = [.withInternetDateTime]; return parser.date(from: stamp) }()
        guard let date else { return nil }
        return dayFormatter(zone).string(from: date)
    }

    static func dayFormatter(_ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "yyyy-MM-dd"
        return f
    }

    static func line(_ card: DasksCard) -> String {
        "- \(card.displayTitle.replacingOccurrences(of: "\n", with: " ").prefix(160)) (`\(card.id)`)\(card.pr.map { $0.isEmpty ? "" : " · PR \($0)" } ?? "")"
    }

    public static func boardBlocks(_ cards: [DasksCard], now: Date, zone: TimeZone) -> [LiveBlock] {
        let today = dayFormatter(zone).string(from: now)
        let darvis = cards.filter { LivePage.isDarvisCard($0.id) }
        let grouped = Dictionary(grouping: darvis) { group($0, today: today, zone: zone) ?? "-" }
        var rows: [[String]] = []
        var blocks: [LiveBlock] = []
        for (key, heading) in groups {
            let members = (grouped[key] ?? []).sorted { ($0.updated ?? "") > ($1.updated ?? "") || (($0.updated ?? "") == ($1.updated ?? "") && $0.id < $1.id) }
            rows.append([heading, String(members.count)])
            guard !members.isEmpty || key != "other" else { continue }
            var text = "### \(heading) (\(members.count))"
            if members.isEmpty { text += "\n없음" }
            text += members.prefix(groupLimit).map { "\n" + line($0) }.joined()
            if members.count > groupLimit { text += "\n+\(members.count - groupLimit) more" }
            blocks.append(LiveBlock(key: "board:\(key)", content: .markdown(text)))
        }
        return [LiveBlock(key: "board:counts", content: .table(header: ["상태", "카드"], rows: rows))] + blocks
    }

    public static func waitingBlocks(_ turns: [DasksTurn]) -> [LiveBlock] {
        let mine = turns.filter { LivePage.isDarvisCard($0.id) }
        guard !mine.isEmpty else { return [LiveBlock(key: "waiting:none", content: .markdown("지금 Alex를 기다리는 Darvis 카드는 없어요."))] }
        return mine.map { turn in
            var text = "**[\(turn.kind.label)] \(turn.card.displayTitle)** (`\(turn.id)`)\n\(String(turn.askFull.prefix(1_200)))"
            if let ask = turn.boardAsk { text += "\n선택지: " + ask.buttons.map(\.label).joined(separator: " | ") }
            return LiveBlock(key: "waiting:\(turn.id)", content: .markdown(text))
        }
    }

    public static func cardBlocks(_ card: [String: Any], id: String) -> [LiveBlock] {
        func text(_ key: String) -> String { (card[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func cut(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }
        let title = text("title_ko").isEmpty ? text("title") : text("title_ko")
        var blocks = [LiveBlock(key: "card:\(id):title", content: .markdown("## \(cut(title.isEmpty ? id : title, 300))\n`\(id)`")),
                      LiveBlock(key: "card:\(id):status", content: .status(label: "상태", value: text("status")))]
        if !text("pr").isEmpty { blocks.append(LiveBlock(key: "card:\(id):pr", content: .status(label: "PR", value: text("pr")))) }
        if !text("now").isEmpty { blocks.append(LiveBlock(key: "card:\(id):now", content: .status(label: "지금", value: cut(text("now"), 300)))) }
        if !text("result").isEmpty { blocks.append(LiveBlock(key: "card:\(id):result", content: .markdown("### 결과\n" + cut(text("result"), 4_000)))) }
        let handoff: String = {
            if let s = card["handoff"] as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let o = card["handoff"] as? [String: Any] {
                return ["what", "why", "do", "rec", "after", "text"].compactMap { k in (o[k] as? String).map { "\(k): \($0)" } }.joined(separator: "\n")
            }
            return ""
        }()
        if !handoff.isEmpty { blocks.append(LiveBlock(key: "card:\(id):handoff", content: .markdown("### 인계\n" + cut(handoff, 4_000)))) }
        blocks.append(LiveBlock(key: "card:\(id):updated", content: .status(label: "마지막 변경", value: text("updated"))))
        return blocks
    }
}
