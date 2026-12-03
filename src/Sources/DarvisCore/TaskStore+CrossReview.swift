import Foundation

extension TaskStore {
    @discardableResult
    public func setBuildStart(_ id: UUID, generation: Int, start: BuildStart) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let current = records[index]
        guard current.generation == generation, current.kind.isCodingAgent, !current.status.isTerminal, current.buildStart == nil else { return false }
        guard start.directory.utf8.count <= 4096, start.head.utf8.count <= 128, start.dirty.count <= 5_000,
              start.dirty.reduce(0, { $0 + $1.utf8.count }) <= 1_000_000 else { throw DarvisError.invalidRequest }
        var next = records
        next[index].buildStart = start
        try persist(next)
        records = next
        return true
    }

    @discardableResult
    public func markCrossReview(_ id: UUID, expected: CrossReviewState.State?, state: CrossReviewState) throws -> TaskRecord? {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard records[index].crossReview?.state == expected, (state.reason?.utf8.count ?? 0) <= 1_000 else { return nil }
        var next = records
        next[index].crossReview = state
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return next[index]
    }

    public func crossReviewTask(of build: UUID) -> TaskRecord? {
        let request = CrossReview.requestID(for: build)
        return records.first { $0.requestID == request && $0.reviewOf == build }
    }
}
