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

    public struct Report: Sendable, Equatable {
        public let card: String
        public let turn: UUID
        public let end: End
        public let text: String
        public var messageID: UUID { DasksReportBack.messageID(card: card, end: end) }
    }

    public static func messageID(card: String, end: End) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("dasks-report|\(card)|\(end.rawValue)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50; bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    public static func end(of card: DasksCard) -> End? {
        switch card.status {
        case "done": .done
        case "cancelled": .cancelled
        case "blocked", "blocked-on-user": .blocked
        case "review": (card.pr ?? "").isEmpty ? nil : .review
        case "todo" where card.specState == "blocked": .blocked
        default: nil
        }
    }

    public static func plan(_ watches: [DasksWatch], cards: [DasksCard]) -> [Report] {
        let byID = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return watches.compactMap { watch in
            guard let card = byID[watch.card], let end = end(of: card), !watch.reported.contains(end.rawValue) else { return nil }
            return Report(card: watch.card, turn: watch.turn, end: end, text: line(card, end))
        }
    }

    public static func banner(_ text: String) -> (title: String, body: String) {
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        return (String(lines.first ?? ""), lines.count > 1 ? String(lines[1]) : "")
    }

    public static func line(_ card: DasksCard, _ end: End) -> String {
        let title = String((card.titleKo ?? card.title).prefix(80))
        let head: String = switch end {
        case .done: "Dasks 카드가 끝났어요: \(title)" // copy:voice
        case .review: "Dasks 카드 PR이 올라왔어요: \(title)" // copy:voice
        case .blocked: "Dasks 카드가 막혔어요: \(title)" // copy:voice
        case .cancelled: "Dasks 카드가 취소됐어요: \(title)" // copy:voice
        }
        var parts = [head]
        if let result = card.result?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty, !DasksRequests.holdsSecret(result) {
            parts.append(String(result.prefix(300)))
        }
        if let pr = card.pr, pr.hasPrefix("https://") { parts.append(pr) }
        return parts.joined(separator: "\n")
    }
}
