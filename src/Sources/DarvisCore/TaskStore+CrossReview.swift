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

    @discardableResult
    public func skipQueuedCrossReview(build: UUID, review: UUID, generation: Int, reason: String) throws -> Bool {
        guard reason.utf8.count <= 1_000 else { throw DarvisError.invalidRequest }
        guard let buildIdx = records.firstIndex(where: { $0.id == build }),
              records[buildIdx].crossReview?.state == .pending,
              let revIdx = records.firstIndex(where: { $0.id == review }),
              records[revIdx].status == .queued, records[revIdx].generation == generation else { return false }
        let now = Date()
        var next = records
        next[buildIdx].crossReview = CrossReviewState(state: .notRun, reason: reason, updatedAt: now)
        next[buildIdx].updatedAt = now
        next[revIdx].status = .cancelled
        next[revIdx].error = reason
        next[revIdx].launchPending = nil
        next[revIdx].updatedAt = now
        try persist(next)
        records = next
        return true
    }

    public func crossReviewTask(of build: UUID) -> TaskRecord? {
        let request = CrossReview.requestID(for: build)
        return records.first { $0.requestID == request && $0.reviewOf == build }
    }

    public struct CachedCrossReview: Sendable, Equatable {
        public let buildID: UUID
        public let state: CrossReviewState.State
        public let reviewTaskID: UUID?
        public let partial: Bool?
    }

    public func cachedCrossReview(reviewer: CodingAgent, diffHash: String, excluding buildID: UUID) -> CachedCrossReview? {
        guard !diffHash.isEmpty else { return nil }
        for record in records.reversed() where record.id != buildID {
            guard record.kind.isCodingAgent,
                  CrossReview.reviewer(of: record.kind) == reviewer,
                  record.teamRun?.recheck == nil,
                  let review = record.crossReview,
                  review.diffHash == diffHash,
                  review.state == .clean || review.state == .findings else { continue }
            if review.state == .findings {
                guard let reviewID = review.reviewTaskID,
                      let reviewTask = records.first(where: { $0.id == reviewID }),
                      !(reviewTask.result ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            }
            return CachedCrossReview(buildID: review.cachedFrom ?? record.id,
                                     state: review.state,
                                     reviewTaskID: review.reviewTaskID,
                                     partial: review.partial)
        }
        return nil
    }
}
