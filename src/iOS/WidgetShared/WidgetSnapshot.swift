import Foundation

struct WidgetSnapshot: Codable, Equatable {
    static let appGroup = "group.app.darvis.phone"
    static let kind = "DarvisStatusWidget"
    var version = 1
    var computerID: UUID?
    var computerName: String?
    var taskTitle: String?
    var taskStatus: String?
    var lastSyncedAt: Date?
    var connectionAvailable = false
    var usageAgent: String?
    var usagePercent: Int?
    var usageResetsAt: Date?
    var usageReadAt: Date?
    var dasksTurnCount: Int?
    var dasksTurnsReadAt: Date?
    var dasksDoingCount: Int?
    var dasksDoingReadAt: Date?
    var dasksQuotaLine: String?
    var dasksQuotaReadAt: Date?

    static let empty = WidgetSnapshot()

    func dasksSummaryLine(at now: Date) -> String? {
        var parts: [String] = []
        if let turns = dasksTurnCount, turns > 0, let readAt = dasksTurnsReadAt, now.timeIntervalSince(readAt) <= 30 * 60 {
            parts.append("내 차례 \(turns)")
        }
        if let doing = dasksDoingCount, doing > 0, let readAt = dasksDoingReadAt, now.timeIntervalSince(readAt) <= 30 * 60 {
            parts.append("진행 \(doing)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func dasksQuotaDisplayLine(at now: Date) -> String? {
        guard let dasksQuotaLine, !dasksQuotaLine.isEmpty, let readAt = dasksQuotaReadAt,
              now.timeIntervalSince(readAt) <= 30 * 60 else { return nil }
        return dasksQuotaLine
    }

    func dasksLineEnds(after now: Date) -> [Date] {
        var dates: [Date] = []
        if dasksTurnCount != nil, let t = dasksTurnsReadAt { dates.append(t.addingTimeInterval(30 * 60 + 1)) }
        if dasksDoingCount != nil, let t = dasksDoingReadAt { dates.append(t.addingTimeInterval(30 * 60 + 1)) }
        if dasksQuotaLine != nil, let t = dasksQuotaReadAt { dates.append(t.addingTimeInterval(30 * 60 + 1)) }
        return Array(Set(dates.filter { $0 > now })).sorted()
    }

    var hasRealSync: Bool {
        guard let lastSyncedAt else { return false }
        return lastSyncedAt.timeIntervalSince1970 > 86_400
    }

    func statusLabel(at now: Date) -> String {
        guard computerID != nil else { return "Mac 연결 필요" }
        guard let lastSyncedAt, hasRealSync else { return "앱에서 상태 확인" }
        guard connectionAvailable, now.timeIntervalSince(lastSyncedAt) < 15 * 60 else {
            return "앱에서 상태 확인"
        }
        switch taskStatus {
        case "queued": return "기다리는 중"
        case "running": return "일하는 중"
        case "awaitingInput": return "답 기다리는 중"
        case "awaitingApproval": return "허용 기다리는 중"
        case "cancelling": return "멈추는 중"
        case "cancelled": return "멈춤"
        case "completed": return "완료"
        case "failed": return "실패"
        case "unknown": return "상태 확인 필요"
        case nil: return "맡긴 일 없음"
        default: return "앱에서 상태 확인"
        }
    }

    func usageLine(at now: Date) -> String? {
        guard let usageAgent, let usagePercent, (0...1_000).contains(usagePercent), let usageReadAt,
              now.timeIntervalSince(usageReadAt) <= 30 * 60 else { return nil }
        if let usageResetsAt, usageResetsAt <= now { return nil }
        var line = "\(usageAgent) \(usagePercent)% 사용"
        if let usageResetsAt {
            let seconds = min(usageResetsAt.timeIntervalSince(now), 400 * 86_400)
            let reset: String
            if seconds < 3600 { reset = "\(max(1, Int((seconds / 60).rounded(.up))))분 뒤" }
            else if seconds < 48 * 3600 { reset = "\(Int((seconds / 3600).rounded()))시간 뒤" }
            else { reset = "\(Int((seconds / 86_400).rounded()))일 뒤" }
            line += " · \(reset) 리셋"
        }
        return line
    }

    func usageLineEnds(after now: Date) -> [Date] {
        guard usageAgent != nil, let usageReadAt else { return [] }
        return [usageResetsAt, usageReadAt.addingTimeInterval(30 * 60 + 1)].compactMap { $0 }.filter { $0 > now }.sorted()
    }

    func hasSameContent(as other: Self) -> Bool {
        var lhs = self, rhs = other
        lhs.lastSyncedAt = nil; rhs.lastSyncedAt = nil
        return lhs == rhs
    }
}

enum WidgetSnapshotStore {
    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: WidgetSnapshot.appGroup)?
            .appendingPathComponent("widget-status.json")
    }

    static func read() -> WidgetSnapshot {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let value = try? JSONDecoder().decode(WidgetSnapshot.self, from: data),
              value.version == 1 else { return .empty }
        return value
    }

    @discardableResult
    static func write(_ value: WidgetSnapshot) -> Bool {
        guard let fileURL, let data = try? JSONEncoder().encode(value) else { return false }
        do {
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }
}

struct WidgetRoute: Equatable {
    enum Destination: String { case open, compose }
    var destination: Destination
    var computerID: UUID?

    var url: URL {
        var parts = URLComponents()
        parts.scheme = "darvis"; parts.host = "widget"; parts.path = "/" + destination.rawValue
        if let computerID { parts.queryItems = [URLQueryItem(name: "computer", value: computerID.uuidString)] }
        return parts.url!
    }

    init(destination: Destination, computerID: UUID?) {
        self.destination = destination; self.computerID = computerID
    }

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "darvis", parts.host == "widget",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let destination = Destination(rawValue: String(parts.path.dropFirst())),
              parts.path == "/" + destination.rawValue else { return nil }
        let items = parts.queryItems ?? []
        guard items.isEmpty || (items.count == 1 && items[0].name == "computer") else { return nil }
        if let item = items.first {
            guard let raw = item.value, let id = UUID(uuidString: raw) else { return nil }
            computerID = id
        }
        self.destination = destination
    }
}
