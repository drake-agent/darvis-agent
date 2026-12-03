import Foundation

extension TaskStore {
    public func cancelAutoContinue(_ id: UUID) throws -> TaskRecord {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard records[index].usageLimitResetAt != nil else { throw DarvisError.unsupported("자동 이어 하기 없음") }
        guard records[index].autoContinueCancelled != true else { return records[index] }
        guard !records.contains(where: { $0.parentTaskID == id }) else { throw DarvisError.unsupported("이미 이어 하는 중 · 멈추기로 중단") }
        var next = records
        next[index].autoContinueCancelled = true
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return next[index]
    }

    static func stopEndsWait(_ record: TaskRecord, in records: [TaskRecord]) -> Bool {
        record.usageLimitResetAt != nil && record.autoContinueCancelled != true && !records.contains { $0.parentTaskID == record.id }
    }

    public func submitAutoContinue(_ request: TaskRequest, parent id: UUID) throws -> TaskRecord {
        if records.contains(where: { $0.requestID == request.requestID }) { return try submit(request, continuingFall: true) }
        guard let parent = records.first(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard parent.autoContinueCancelled != true else { throw DarvisError.unsupported(AutoContinue.cancelledLine) }
        return try submit(request, continuingFall: true)
    }

    public func failAutoContinue(_ id: UUID, reason: String) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard records[index].autoContinueFailure == nil, records[index].autoContinueCancelled != true else { return false }
        var next = records
        next[index].autoContinueFailure = reason.isEmpty ? "이유 없음" : reason
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return true
    }

    static func dropUnsentAutoContinues(_ records: inout [TaskRecord]) -> Bool {
        var parents = Set<UUID>()
        records.removeAll { record in
            guard unsentContinuation(record), let parent = record.parentTaskID,
                  record.requestID == AutoContinue.requestID(for: parent) else { return false }
            parents.insert(parent)
            return true
        }
        for index in records.indices where parents.contains(records[index].id) { records[index].autoContinueStored = true }
        return !parents.isEmpty
    }
}
