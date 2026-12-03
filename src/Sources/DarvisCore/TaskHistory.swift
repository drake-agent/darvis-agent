import Foundation

public struct TaskHistoryEntry: Identifiable, Sendable, Equatable {
    public var latest: TaskRecord
    public var count: Int
    public var id: UUID { latest.id }
}

public struct TaskHistory: Sendable, Equatable {
    public static let window: TimeInterval = 7 * 24 * 60 * 60
    public var continuing: [TaskHistoryEntry] = []
    public var attention: [TaskHistoryEntry] = []
    public var today: [TaskHistoryEntry] = []
    public var week: [TaskHistoryEntry] = []
    public var older: [TaskHistoryEntry] = []

    public var isEmpty: Bool { continuing.isEmpty && attention.isEmpty && today.isEmpty && week.isEmpty && older.isEmpty }

    public init(records: [TaskRecord], all: [TaskRecord]? = nil, now: Date = Date(), calendar: Calendar = .current) {
        for entry in Self.chains(records) {
            let record = entry.latest
            if AutoContinue.waits(record, in: all ?? records) { continuing.append(entry) }
            else if Self.needsUser(record) { attention.append(entry) }
            else if calendar.isDate(record.updatedAt, inSameDayAs: now) { today.append(entry) }
            else if now.timeIntervalSince(record.updatedAt) < Self.window { week.append(entry) }
            else { older.append(entry) }
        }
    }

    public var ordered: [TaskHistoryEntry] { continuing + attention + today + week + older }

    public static func neighbor(of id: UUID?, offset: Int, in records: [TaskRecord], now: Date = Date(),
                                calendar: Calendar = .current) -> UUID? {
        guard let id, offset != 0 else { return nil }
        let keys = TaskChain.keys(in: records)
        guard let key = keys[id] else { return nil }
        let entries = TaskHistory(records: records, now: now, calendar: calendar).ordered
        guard let index = entries.firstIndex(where: { keys[$0.latest.id] == key }),
              entries.indices.contains(index + offset) else { return nil }
        return entries[index + offset].latest.id
    }

    public static func needsUser(_ record: TaskRecord) -> Bool {
        (record.status == .awaitingApproval && record.pendingApproval != nil) || (record.status == .awaitingInput && record.pendingInput != nil)
    }

    static func chains(_ records: [TaskRecord]) -> [TaskHistoryEntry] {
        let keys = TaskChain.keys(in: records)
        var groups: [String: TaskHistoryEntry] = [:]
        func shows(_ record: TaskRecord, over current: TaskRecord) -> Bool {
            let waiting = needsUser(record), currentWaiting = needsUser(current)
            if waiting != currentWaiting { return waiting }
            return (record.createdAt, record.updatedAt) > (current.createdAt, current.updatedAt)
        }
        for record in records {
            let key = keys[record.id] ?? "task:" + record.id.uuidString
            if var entry = groups[key] {
                entry.count += 1
                if shows(record, over: entry.latest) { entry.latest = record }
                groups[key] = entry
            } else {
                groups[key] = TaskHistoryEntry(latest: record, count: 1)
            }
        }
        return groups.values.sorted {
            if $0.latest.updatedAt != $1.latest.updatedAt { return $0.latest.updatedAt > $1.latest.updatedAt }
            return $0.latest.id.uuidString > $1.latest.id.uuidString
        }
    }
}
