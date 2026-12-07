import Foundation
import DarvisCore

extension HostClient {
    public func keepGoing(after id: UUID, generation: Int? = nil) async {
        guard keepGoingEnabled, let record = await store.get(id), record.kind.isCodingAgent, record.keepGoing == nil,
              record.externalAgentSession == nil, record.teamOf == nil, generation.map({ $0 == record.generation }) ?? true else { return }
        let decision = KeepGoing.decide(.init(
            status: record.status, kind: record.kind, agentConversation: record.agentConversation == true,
            waitingOnAlex: record.pendingApproval != nil || record.pendingInput != nil, plan: record.agentPlan ?? [],
            finalText: record.result ?? "", notesSoFar: await keepGoingNotes(before: record),
            steerAfterWaiting: record.steerNotes?.contains(where: { $0.afterDone == true }) == true))
        do {
            switch decision {
            case .stop(let reason):
                guard reason.shownLine != nil else { return }
                if try await store.markKeepGoing(id, mark: KeepGoingMark(stopped: reason)) { notifyChanged() }
            case .continueRun:
                let noteID = UUID()
                guard try await store.markKeepGoing(id, mark: KeepGoingMark(noteID: noteID, startedAt: Date())) else { return }
                var failure: String?, child: UUID?
                do { child = try await submitKeepGoing(record, noteID: noteID).id }
                catch { failure = error.localizedDescription }
                try await store.finishKeepGoing(id, followUp: child, failure: failure)
                notifyChanged()
            }
        } catch { persistenceFaults[id] = error.localizedDescription }
    }

    func keepGoingNotes(before record: TaskRecord) async -> Int {
        var count = 0, current = record, seen: Set<UUID> = [record.id]
        while let parentID = current.parentTaskID, seen.insert(parentID).inserted, let parent = await store.get(parentID),
              let noteID = parent.keepGoing?.noteID, noteID == current.requestID {
            count += 1
            current = parent
        }
        return count
    }

    private func submitKeepGoing(_ parent: TaskRecord, noteID: UUID) async throws -> TaskRecord {
        guard parent.canFollowUp, let thread = parent.threadID, parent.kind == .codex || UUID(uuidString: thread) != nil else {
            throw DarvisError.unsupported("이어서 보낼 세션 없음")
        }
        try validateProject(parent.projectPath, kind: parent.kind)
        var request = TaskRequest(requestID: noteID, kind: parent.kind, prompt: KeepGoing.note, target: parent.target,
                                  projectPath: parent.projectPath, parentTaskID: parent.id)
        request.botReference = parent.botReference
        request.agentMode = parent.agentMode?.rawValue
        let record = try await store.submit(request)
        guard record.status == .queued, !submitted.contains(record.id) else { return record }
        submitted.insert(record.id)
        if withoutStandingRules.contains(parent.id) { withoutStandingRules.insert(record.id) }
        scheduleExecution(record, existingThread: thread)
        return record
    }
}

extension HostClient {
    func noteLocalAsk(_ id: UUID) { localAskIDs.insert(id) }
    func isLocalAsk(_ id: UUID) -> Bool { localAskIDs.contains(id) }
    func localAskRecords() async -> [TaskRecord] {
        var records = await store.all()
        guard !persistenceFaults.isEmpty else { return records }
        for position in records.indices {
            let id = records[position].id
            guard let fault = persistenceFaults[id] else { continue }
            if running[id]?.partialResult != nil, !records[position].status.isTerminal { continue }
            records[position].status = .unknown
            records[position].error = fault
        }
        return records
    }
    public func resumeReceived() async {
        var waiting: [TaskRecord] = [], unspawned: [TaskRecord] = []
        for id in await store.resumableAtLaunch where !submitted.contains(id) {
            guard let record = await store.get(id), record.status == .queued else { continue }
            if record.kind == .conversation { waiting.append(record) }
            else if record.launchPending != nil, record.teamRun?.attack == nil, record.reviewOf == nil, record.teamOf == nil { unspawned.append(record) }
        }
        for record in waiting {
            submitted.insert(record.id)
            conversations[record.id] = scheduleExecution(record)
        }
        for record in unspawned {
            submitted.insert(record.id)
            if await isRoutineChain(record) { withoutStandingRules.insert(record.id) }
            scheduleExecution(record, existingThread: record.launchPending?.thread)
        }
        if !waiting.isEmpty || !unspawned.isEmpty { notifyChanged() }
    }
}
