import Foundation

public struct PendingLaunch: Codable, Sendable, Equatable {
    public var thread: String?
    public var markedAt: Date
    public init(thread: String?, markedAt: Date = Date()) { self.thread = thread; self.markedAt = markedAt }
}

extension TaskStore {
    public func clearLaunchPending(_ id: UUID, generation: Int) throws {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard records[index].generation == generation, records[index].launchPending != nil else { return }
        var next = records
        next[index].launchPending = nil
        try persist(next)
        records = next
    }

    static func requeueUnspawned(_ records: inout [TaskRecord], now: Date) -> Bool {
        var moved = false
        for index in records.indices {
            guard let mark = records[index].launchPending, records[index].status == .running,
                  [.claude, .codex].contains(records[index].kind), now.timeIntervalSince(mark.markedAt) < resumeWindow else { continue }
            records[index].status = .queued
            records[index].provider = nil
            records[index].generation += 1
            records[index].updatedAt = now
            moved = true
        }
        return moved
    }

    static func unspawnedLaunch(_ record: TaskRecord) -> Bool {
        record.status == .queued && record.launchPending != nil && [.claude, .codex].contains(record.kind)
    }
}
