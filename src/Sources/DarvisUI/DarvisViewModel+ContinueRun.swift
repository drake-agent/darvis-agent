import Foundation
import DarvisCore

extension DarvisViewModel {
    public func recover(task: TaskRecord) {
        guard task.canCheckRecovery, recoveringTaskID == nil, reachesMac, let client else { return }
        runRecovery(task.id) { try await client.recover(task.id) }
    }

    public func offersContinue(_ task: TaskRecord) -> Bool {
        (isDemo || supportsContinueRun) && task.canContinue && CodexTaskThreads.isLatest(task.id, in: tasks, kind: task.kind)
            && !waitsToContinue(task)
    }

    public func waitsToContinue(_ task: TaskRecord) -> Bool {
        (isDemo || supportsAutoContinue) && AutoContinue.waits(task, in: tasks)
    }

    public func autoContinueEnded(_ task: TaskRecord) -> Bool {
        (isDemo || supportsAutoContinue) && task.usageLimitResetAt != nil && task.canContinue
            && (task.autoContinueCancelled == true || task.autoContinueFailure != nil)
            && CodexTaskThreads.isLatest(task.id, in: tasks, kind: task.kind)
    }

    public func cancelAutoContinue(task: TaskRecord) {
        guard waitsToContinue(task), cancellingAutoContinueID == nil, reachesMac, let client else { return }
        let requestID = autoContinueCancelRequests[task.id] ?? UUID()
        autoContinueCancelRequests[task.id] = requestID
        cancellingAutoContinueID = task.id
        errorMessage = nil
        let generation = connectionGeneration
        Task { [weak self] in
            defer { if generation == self?.connectionGeneration { self?.cancellingAutoContinueID = nil } }
            do {
                let record = try await client.cancelAutoContinue(task.id, requestID: requestID)
                guard let self, generation == self.connectionGeneration else { return }
                self.autoContinueCancelRequests[task.id] = nil
                self.replaceTask(record)
                self.refresh()
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    public func continueRun(task: TaskRecord, answer: String = "") {
        guard offersContinue(task), continuingTaskID == nil, reachesMac, let client else { return }
        let answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard answer.count <= ContinueRun.answerLimit else { errorMessage = "답 길이 초과 · 줄여서 보내기"; return }
        let requestID = continueRequests[task.id].flatMap { $0.answer == answer ? $0.requestID : nil } ?? UUID()
        continueRequests[task.id] = (answer, requestID)
        continuingTaskID = task.id
        errorMessage = nil
        let generation = connectionGeneration
        Task { [weak self] in
            defer { if generation == self?.connectionGeneration { self?.continuingTaskID = nil } }
            do {
                let record = try await client.continueRun(task.id, answer: answer.isEmpty ? nil : answer, requestID: requestID)
                guard let self, generation == self.connectionGeneration else { return }
                self.continueRequests[task.id] = nil
                self.upsertTask(record)
                if record.id != task.id { self.observeResult(record) }
                self.refresh()
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func runRecovery(_ taskID: UUID, _ call: @escaping @Sendable () async throws -> TaskRecord) {
        recoveringTaskID = taskID
        errorMessage = nil
        let generation = connectionGeneration
        Task { [weak self] in
            defer { if generation == self?.connectionGeneration { self?.recoveringTaskID = nil } }
            do {
                let record = try await call()
                guard let self, generation == self.connectionGeneration else { return }
                self.replaceTask(record)
                self.refresh()
            } catch {
                guard let self, generation == self.connectionGeneration else { return }
                self.errorMessage = error.localizedDescription
            }
        }
    }
}
