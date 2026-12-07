import Foundation
import CryptoKit
import UserNotifications

public struct DasksWatch: Codable, Sendable, Equatable {
    public var card: String
    public var turn: UUID
    public var createdAt: Date
    public var reported: [String]
    public init(card: String, turn: UUID, createdAt: Date, reported: [String] = []) {
        self.card = card; self.turn = turn; self.createdAt = createdAt; self.reported = reported
    }
}

public struct DasksWatchState: Codable, Sendable, Equatable {
    public var watches: [DasksWatch]
    public init(watches: [DasksWatch] = []) { self.watches = watches }
}

public enum DasksWatchStoreError: Error, LocalizedError, Equatable {
    case saveFailed, damaged
    public var errorDescription: String? {
        switch self {
        case .saveFailed: "카드 지켜보기를 저장하지 못했어요. 바뀐 것은 없어요."
        case .damaged: "카드 지켜보기 파일(dasks-watches.json)이 손상되어 열지 않았어요."
        }
    }
}

public actor DasksWatchStore {
    static let maxBytes = 1_000_000
    public typealias Writer = @Sendable (Data, URL) throws -> Void

    public nonisolated let file: URL
    private let writer: Writer
    private var current: DasksWatchState
    private var damaged: Bool

    public init(directory: URL, writer: Writer? = nil) {
        file = directory.appendingPathComponent("dasks-watches.json")
        self.writer = writer ?? { data, url in try ProtectedFile.replace(url, with: data, protectionClass: ProtectedFile.untilFirstUnlock) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        switch StoreFileRead.read(file) {
        case .missing: current = DasksWatchState(); damaged = false
        case .unreadable: current = DasksWatchState(); damaged = true
        case .read(let data):
            if data.count <= Self.maxBytes, let decoded = try? JSONDecoder.routines.decode(DasksWatchState.self, from: data) {
                current = decoded; damaged = false
            } else { current = DasksWatchState(); damaged = true }
        }
    }

    public func state() -> DasksWatchState { current }
    public func isDamaged() -> Bool { damaged }

    @discardableResult
    public func apply<T: Sendable>(_ change: @Sendable (inout DasksWatchState) throws -> T) throws -> T {
        guard !damaged else { throw DasksWatchStoreError.damaged }
        var next = current
        let result = try change(&next)
        if next.watches.count > DasksReportBack.maxWatches {
            next.watches = Array(next.watches.sorted { $0.createdAt < $1.createdAt }.suffix(DasksReportBack.maxWatches))
        }
        do { try writer(try JSONEncoder.routines.encode(next), file) } catch { throw DasksWatchStoreError.saveFailed }
        current = next
        return result
    }
}

public enum DasksReportBack {
    public static let maxWatches = 200
    public static let pollInterval: TimeInterval = 60
    public static let notificationOptions: UNAuthorizationOptions = [.alert, .sound, .provisional]

    public enum End: String, Sendable, Equatable {
        case review, done, blocked, cancelled
        public var closes: Bool { self == .done || self == .cancelled }
    }

    public enum DeliveryChannel: Sendable, Equatable {
        case call, conversationOnly, notch, banner
    }

    public static func deliveryChannel(callOpen: Bool, notchOpen: Bool, appActive: Bool) -> DeliveryChannel {
        if callOpen { return .call }
        if notchOpen { return .conversationOnly }
        return appActive ? .notch : .banner
    }

    public struct Report: Sendable, Equatable {
        public let card: String
        public let turn: UUID
        public let end: End
        public let version: Int
        public let text: String
        public let contextLine: String
        public let isUserTurn: Bool
        public let decisionPingOwned: Bool
        public var reportKey: String { DasksReportBack.reportKey(end: end, version: version) }
        public var messageID: UUID { DasksReportBack.messageID(card: card, key: reportKey) }

        public init(card: String, turn: UUID, end: End, version: Int = 0, text: String, contextLine: String = "",
                    isUserTurn: Bool = false, decisionPingOwned: Bool = false) {
            self.card = card; self.turn = turn; self.end = end; self.version = version
            self.text = text; self.contextLine = contextLine
            self.isUserTurn = isUserTurn; self.decisionPingOwned = decisionPingOwned
        }
    }

    public static func reportKey(end: End, version: Int) -> String {
        (!end.closes && version > 0) ? "\(end.rawValue):\(version)" : end.rawValue
    }

    public static func messageID(card: String, end: End) -> UUID {
        messageID(card: card, key: end.rawValue)
    }

    public static func messageID(card: String, key: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("dasks-report|\(card)|\(key)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50; bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    public static func end(of card: DasksCard) -> End? {
        switch card.status {
        case "done": .done
        case "cancelled": .cancelled
        case "blocked", "blocked-on-user": .blocked
        case "review": DasksTurns.isTurn(card) ? .review : nil
        case "todo" where card.specState == "blocked": .blocked
        default: nil
        }
    }

    public static func canonicalPRURL(_ raw: String?) -> String? {
        guard let raw,
              !raw.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "%" || $0.value < 0x20 || $0.value == 0x7F }) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 256,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "github.com",
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil,
              !components.percentEncodedPath.contains("%") else { return nil }
        let parts = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0].isEmpty, parts[3] == "pull" else { return nil }
        let owner = parts[1], repo = parts[2], num = parts[4]
        guard isGitHubSlug(owner), isGitHubSlug(repo), isPRNumber(num) else { return nil }
        return "https://github.com/\(owner)/\(repo)/pull/\(num)"
    }

    private static func isGitHubSlug(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 100, text != ".", text != ".." else { return false }
        return text.unicodeScalars.allSatisfy { s in
            (s >= "A" && s <= "Z") || (s >= "a" && s <= "z") || (s >= "0" && s <= "9")
                || s == "_" || s == "." || s == "-"
        }
    }

    private static func isPRNumber(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 8,
              let first = text.unicodeScalars.first, first >= "1" && first <= "9" else { return false }
        return text.unicodeScalars.allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    public static func decisionPingOwned(_ card: DasksCard, asks: [DasksAsk] = []) -> Bool {
        guard let end = end(of: card), !end.closes else { return false }
        guard let turn = DasksTurns.turns([card], asks: asks).first else { return false }
        return DecisionPing.item(for: turn, now: Date(timeIntervalSince1970: 0)) != nil
    }

    public static func shouldNotifyByReport(_ report: Report, liveTurns: [String: DasksTurn], now: Date = Date()) -> Bool {
        if report.end.closes { return true }
        if report.decisionPingOwned { return false }
        if let liveTurn = liveTurns[report.card],
           liveTurn.boardAsk != nil,
           liveTurn.card.version == report.version,
           end(of: liveTurn.card) == report.end {
            return DecisionPing.item(for: liveTurn, now: now) == nil
        }
        return true
    }

    @discardableResult
    public static func migrateLegacyReported(_ watches: inout [DasksWatch], cards: [DasksCard]) -> Bool {
        let byID = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changed = false
        for index in watches.indices {
            guard let card = byID[watches[index].card], card.version > 0 else { continue }
            for end in [End.blocked, End.review] {
                let bare = end.rawValue
                let versionedPrefix = bare + ":"
                if watches[index].reported.contains(bare),
                   !watches[index].reported.contains(where: { $0.hasPrefix(versionedPrefix) }) {
                    watches[index].reported.removeAll { $0 == bare }
                    watches[index].reported.append(reportKey(end: end, version: card.version))
                    changed = true
                }
            }
        }
        return changed
    }

    public static func plan(_ watches: [DasksWatch], cards: [DasksCard], asks: [DasksAsk] = []) -> [Report] {
        let byID = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return watches.compactMap { watch in
            guard let card = byID[watch.card], let end = end(of: card) else { return nil }
            let key = reportKey(end: end, version: card.version)
            let hasBareLegacy = !end.closes && watch.reported.contains(end.rawValue)
                && !watch.reported.contains(where: { $0.hasPrefix(end.rawValue + ":") })
            guard !watch.reported.contains(key), !hasBareLegacy else { return nil }
            return Report(card: watch.card, turn: watch.turn, end: end, version: card.version,
                          text: line(card, end), contextLine: contextLine(card, end),
                          isUserTurn: DasksTurns.isTurn(card),
                          decisionPingOwned: decisionPingOwned(card, asks: asks))
        }
    }

    public static func banner(_ text: String) -> (title: String, body: String) {
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        return (String(lines.first ?? ""), lines.count > 1 ? String(lines[1]) : "")
    }

    public static func bannerID(for reports: [Report]) -> String {
        let joined = reports.map { "\($0.card)|\($0.reportKey)" }.sorted().joined(separator: ",")
        let digest = String(Data(joined.utf8).sha256Hex.prefix(16))
        return "dasks-report-\(digest)"
    }

    public static func batchNotice(_ reports: [Report]) -> String {
        guard !reports.isEmpty else { return "" }
        if reports.count == 1 { return reports[0].text }
        var lines = ["Dasks 작업 \(reports.count)건 보고"] // copy:voice
        for report in reports.prefix(3) {
            let first = report.text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? report.card
            lines.append("• \(first)")
        }
        if reports.count > 3 { lines.append("외 \(reports.count - 3)건") }
        return lines.joined(separator: "\n")
    }

    public static func contextLine(_ card: DasksCard, _ end: End) -> String {
        let status: String = switch end {
        case .done: "완료"
        case .review: "확인 필요"
        case .blocked: "막힘"
        case .cancelled: "취소"
        }
        let action = DasksTurns.isTurn(card) ? "사용자 확인 필요" : (end == .done ? "자동 완료" : "추가 조치 없음")
        var parts = ["Dasks 카드 \(card.id)", "상태 \(status)", action]
        if let pr = canonicalPRURL(card.pr) {
            parts.append("PR \(pr)")
        }
        return parts.joined(separator: " · ")
    }

    public static func line(_ card: DasksCard, _ end: End) -> String {
        let title = String((card.titleKo ?? card.title).prefix(80))
        let head: String = switch end {
        case .done: "Dasks 카드가 끝났어요: \(title)" // copy:voice
        case .review: "Dasks 카드 확인이 필요해요: \(title)" // copy:voice
        case .blocked: "Dasks 카드가 막혔어요: \(title)" // copy:voice
        case .cancelled: "Dasks 카드가 취소됐어요: \(title)" // copy:voice
        }
        var parts = [head]
        if let result = card.result?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty, !DasksRequests.holdsSecret(result) {
            parts.append(String(result.prefix(300)))
        }
        if let pr = canonicalPRURL(card.pr) { parts.append(pr) }
        if DasksTurns.isTurn(card) {
            let ask = DasksTurns.turnAsk(card).trimmingCharacters(in: .whitespacesAndNewlines)
            if !ask.isEmpty, !DasksRequests.holdsSecret(ask) {
                parts.append("할 일: \(String(ask.prefix(120)))") // copy:voice
            } else {
                parts.append("할 일: 결재함에서 확인") // copy:voice
            }
        } else if end == .done {
            parts.append("할 일: 없음 · 자동 완료") // copy:voice
        }
        return parts.joined(separator: "\n")
    }
}
