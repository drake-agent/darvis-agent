import Foundation

public struct TaskSnapshotPage: Codable, Sendable {
    public let snapshotID: UUID
    public let records: [TaskRecord]
    public let nextCursor: UUID?

    public init(snapshotID: UUID, records: [TaskRecord], nextCursor: UUID?) {
        self.snapshotID = snapshotID
        self.records = records
        self.nextCursor = nextCursor
    }
}

extension RemoteClient {
    func snapshotTasks() async throws -> [TaskRecord] {
        var snapshotID: UUID?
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
            for record in page.records {
                guard recordIDs.insert(record.id).inserted else { throw DarvisError.invalidRequest }
            }
            records += page.records
            guard let next = page.nextCursor else { return records }
            guard !page.records.isEmpty, cursors.insert(next).inserted else { throw DarvisError.invalidRequest }
            cursor = next
        } while true
    }
}
