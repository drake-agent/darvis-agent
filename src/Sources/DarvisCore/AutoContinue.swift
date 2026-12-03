import Foundation
import CryptoKit

public enum AutoContinue {
    public static let grace: TimeInterval = 120
    public static let perPass = 2

    public static func dueAt(_ record: TaskRecord) -> Date? { record.usageLimitResetAt?.addingTimeInterval(grace) }

    public static func waits(_ record: TaskRecord, in records: [TaskRecord]) -> Bool {
        guard record.waitsToContinue, CodexTaskThreads.isLatest(record.id, in: records, kind: record.kind) else { return false }
        if let parentID = record.parentTaskID, let parentReset = records.first(where: { $0.id == parentID })?.usageLimitResetAt,
           let reset = record.usageLimitResetAt, reset <= parentReset { return false }
        return true
    }

    public static func due(_ records: [TaskRecord], now: Date, usage: PlanUsageSnapshot, limit: Int = perPass) -> [TaskRecord] {
        records.filter { record in
            guard waits(record, in: records), let due = dueAt(record), now >= due else { return false }
            return UsageGauge.skipReason(usage, agent: record.kind == .claude ? .claude : .codex, now: now) == nil
        }
        .sorted { ($0.usageLimitResetAt ?? .distantPast, $0.createdAt) < ($1.usageLimitResetAt ?? .distantPast, $1.createdAt) }
        .prefix(max(0, limit)).map { $0 }
    }

    public static let overdueAfter: TimeInterval = 24 * 60 * 60
    public static let overdueReason = "한도 풀리고 24시간 지남"

    public static func overdue(_ records: [TaskRecord], now: Date) -> [TaskRecord] {
        records.filter { record in
            guard let due = dueAt(record), now >= due.addingTimeInterval(overdueAfter) else { return false }
            return waits(record, in: records)
        }
    }

    public static func requestID(for id: UUID) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(("darvis.auto-continue:" + id.uuidString).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    public static func line(_ record: TaskRecord, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let due = dueAt(record) else { return "이어 하기" }
        return UsageLimitStop.timeText(due, now: now, calendar: calendar) + "에 이어 하기"
    }

    public static let cancelTitle = "이어 하기 취소"
    public static let cancelledLine = "자동 이어 하기 취소됨"
    public static func failureLine(_ reason: String) -> String { "자동 이어 하기 실패 · " + reason }
    public static let unsupported = "이 Mac은 이어 하기 취소 미지원 · Mac 앱 업데이트 필요"
    static let failureLimit = 200

    public static func failureReason(_ text: String) -> String {
        let line = SecretText.scrub(text).split(separator: "\n").first.map(String.init) ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > failureLimit ? String(trimmed.prefix(failureLimit)) + "…" : trimmed
    }
}

extension TaskRecord {
    public var waitsToContinue: Bool {
        usageLimitResetAt != nil && [.failed, .unknown].contains(status) && autoContinueCancelled != true
            && autoContinueFailure == nil && canContinue
    }
}
