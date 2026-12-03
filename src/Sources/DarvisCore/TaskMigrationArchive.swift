import Foundation
import CryptoKit

package enum MigrationPreparationFailure: Error { case busy, frozen, sourceChanged }

public struct TaskMigrationArchive: Sendable {
    public enum Failure: Error { case tooLarge, tooManyRecords, duplicateTaskID, duplicateRequestID, invalidGeneration }
    public struct Issue: Equatable, Sendable {
        public enum Kind: Sendable { case missingParent, parentBotMismatch, parentCycle }
        public let taskID: UUID
        public let kind: Kind
    }
    public let sourceData: Data
    public let sourceSHA256: String
    public let records: [TaskRecord]
    public let issues: [Issue]
    public let requiresReconciliation: [UUID]

    public init(data: Data) throws {
        guard data.count <= 32_000_000 else { throw Failure.tooLarge }
        let records = try JSONDecoder().decode([TaskRecord].self, from: data)
        guard records.count <= 2_000 else { throw Failure.tooManyRecords }
        guard Set(records.map(\.id)).count == records.count else { throw Failure.duplicateTaskID }
        guard Set(records.map(\.requestID)).count == records.count else { throw Failure.duplicateRequestID }
        guard records.allSatisfy({ $0.generation >= 0 }) else { throw Failure.invalidGeneration }
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        var issues: [Issue] = []
        for record in records {
            guard let parentID = record.parentTaskID else { continue }
            guard let parent = byID[parentID] else {
                issues.append(.init(taskID: record.id, kind: .missingParent)); continue
            }
            if parent.botReference != record.botReference {
                issues.append(.init(taskID: record.id, kind: .parentBotMismatch))
            }
        }
        var visited: Set<UUID> = []
        for record in records where !visited.contains(record.id) {
            var path: [UUID] = []
            var positions: [UUID: Int] = [:]
            var current: UUID? = record.id
            while let id = current, let node = byID[id], !visited.contains(id) {
                if let start = positions[id] {
                    issues += path[start...].map { Issue(taskID: $0, kind: .parentCycle) }
                    break
                }
                positions[id] = path.count
                path.append(id)
                current = node.parentTaskID
            }
            visited.formUnion(path)
        }
        self.sourceData = data
        self.sourceSHA256 = data.sha256Hex
        self.records = records
        self.issues = issues
        self.requiresReconciliation = records.filter { !$0.status.isTerminal || $0.status == .unknown }.map(\.id)
    }
}
