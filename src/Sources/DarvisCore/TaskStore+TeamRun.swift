import Foundation

extension TaskStore {
    @discardableResult
    public func markTeamRun(_ id: UUID, step: TeamRunLink.Step, expected: TeamRunState.Phase?, to phase: TeamRunState.Phase,
                            cases: String? = nil, reason: String? = nil) throws -> TaskRecord? {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard records[index].teamRun?.phase(step) == expected else { return nil }
        guard (cases?.utf8.count ?? 0) <= 8_000, (reason?.utf8.count ?? 0) <= 1_000 else {
            throw DarvisError.invalidRequest
        }
        var next = records
        var team = next[index].teamRun ?? TeamRunState()
        team.set(step, phase)
        if let cases { team.cases = cases }
        if let reason { team.reason = reason }
        team.updatedAt = Date()
        next[index].teamRun = team
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return next[index]
    }

    @discardableResult
    public func skipQueuedTeamStep(build: UUID, step: TeamRunLink.Step, helper: UUID, generation: Int, reason: String) throws -> Bool {
        guard reason.utf8.count <= 1_000 else { throw DarvisError.invalidRequest }
        guard let buildIdx = records.firstIndex(where: { $0.id == build }),
              records[buildIdx].teamRun?.phase(step) == .pending,
              let helperIdx = records.firstIndex(where: { $0.id == helper }),
              records[helperIdx].status == .queued, records[helperIdx].generation == generation else { return false }
        let now = Date()
        var next = records
        var team = next[buildIdx].teamRun ?? TeamRunState()
        team.set(step, .failed)
        team.reason = reason
        team.updatedAt = now
        next[buildIdx].teamRun = team
        next[buildIdx].updatedAt = now
        next[helperIdx].status = .cancelled
        next[helperIdx].error = reason
        next[helperIdx].launchPending = nil
        next[helperIdx].updatedAt = now
        try persist(next)
        records = next
        return true
    }

    public func teamTask(of build: UUID, step: TeamRunLink.Step) -> TaskRecord? {
        let request = TeamRun.requestID(for: build, step: step)
        return records.first { $0.requestID == request && $0.teamOf?.build == build }
    }
}
