import Foundation

public struct TaskSnapshotPage: Codable, Sendable {
    public let snapshotID: UUID
    public let records: [TaskRecord]
    public let nextCursor: UUID?
    public let revision: UInt64?

    public init(snapshotID: UUID, records: [TaskRecord], nextCursor: UUID?, revision: UInt64? = nil) {
        self.snapshotID = snapshotID
        self.records = records
        self.nextCursor = nextCursor
        self.revision = revision
    }
}

public struct TaskDeltaReply: Codable, Sendable {
    public let revision: UInt64
    public let unchanged: Bool
    public let fullRequired: Bool
    public let upserted: [TaskRecord]
    public let removed: [UUID]

    public init(revision: UInt64, unchanged: Bool = false, fullRequired: Bool = false,
                upserted: [TaskRecord] = [], removed: [UUID] = []) {
        self.revision = revision
        self.unchanged = unchanged
        self.fullRequired = fullRequired
        self.upserted = upserted
        self.removed = removed
    }
}

public enum TaskSyncResult: Sendable {
    case unchanged(revision: UInt64)
    case delta(revision: UInt64, upserted: [TaskRecord], removed: [UUID])
    case full(revision: UInt64?, records: [TaskRecord])
}

extension RemoteClient {
    func snapshotTasksWithRevision() async throws -> (records: [TaskRecord], revision: UInt64?) {
        var snapshotID: UUID?
        var snapshotRevision: UInt64?
        var cursor: UUID?
        var cursors: Set<UUID> = []
        var recordIDs: Set<UUID> = []
        var records: [TaskRecord] = []
        repeat {
            try Task.checkCancellation()
            guard case .taskSnapshot(let page) = try await call(.taskSnapshot(cursor: cursor)),
                  snapshotID == nil || snapshotID == page.snapshotID,
                  records.count + page.records.count <= 2_000 else { throw DarvisError.invalidRequest }
            snapshotID = page.snapshotID
            if snapshotRevision == nil { snapshotRevision = page.revision }
            for record in page.records {
                guard recordIDs.insert(record.id).inserted else { throw DarvisError.invalidRequest }
            }
            records += page.records
            guard let next = page.nextCursor else { return (records, snapshotRevision) }
            guard !page.records.isEmpty, cursors.insert(next).inserted else { throw DarvisError.invalidRequest }
            cursor = next
        } while true
    }

    func snapshotTasks() async throws -> [TaskRecord] {
        try await snapshotTasksWithRevision().records
    }

    public func syncTasks(sinceRevision: UInt64?) async throws -> TaskSyncResult {
        let host = try await cachedInfo()
        if host.supportsTaskDelta == true, let sinceRevision {
            guard case .taskDelta(let reply) = try await call(.taskDelta(sinceRevision: sinceRevision)) else {
                throw DarvisError.invalidRequest
            }
            if reply.unchanged {
                return .unchanged(revision: reply.revision)
            }
            if !reply.fullRequired {
                return .delta(revision: reply.revision, upserted: reply.upserted, removed: reply.removed)
            }
        }
        if host.supportsTaskSnapshot == true {
            let (records, revision) = try await snapshotTasksWithRevision()
            return .full(revision: revision, records: records)
        }
        let records = try await listTasksLegacy(host: host)
        return .full(revision: nil, records: records)
    }
}
