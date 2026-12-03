import Foundation
import DarvisCore

extension HostClient {
    public func continueRun(_ id: UUID, answer: String?, requestID: UUID) async throws -> TaskRecord {
        try await continueRun(id, answer: answer, requestID: requestID, automatic: false)
    }

    func continueRun(_ id: UUID, answer: String?, requestID: UUID, automatic: Bool) async throws -> TaskRecord {
        try beginMigrationOperation(admission: true)
        defer { migrationOperations -= 1 }
        if let existing = await store.all().first(where: { $0.requestID == requestID }) {
            guard existing.parentTaskID == id else { throw DarvisError.replayConflict }
            return acknowledged(existing)
        }
        let answer = answer?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (answer?.count ?? 0) <= ContinueRun.answerLimit else { throw DarvisError.invalidRequest }
        if let answer, SecretText.refusesCodingSend(answer) { throw DarvisError.unsupported(SecretText.codingRefusal) }
        guard var parent = await store.get(id) else { throw DarvisError.missingTask }
        let question = ContinueRun.restartQuestion(in: parent.progress)
        guard parent.canContinue else { throw DarvisError.unsupported(Self.continueRefusal) }
        guard running[id] == nil, persistenceFaults[id] == nil else { throw DarvisError.unsupported("이전 실행 종료·기록 저장 먼저 확인") }
        try refuseLeftoverWorker(id)
        try refuseTerminalHeld(parent.threadID)
        if parent.kind == .codex, parent.status == .unknown {
            parent = try await recover(id)
            if parent.status == .completed { return parent }
            guard parent.canContinue, parent.status != .unknown else {
                throw DarvisError.unsupported("이전 실행 종료 확인 실패 · 자동 재실행 없음")
            }
        }
        guard let thread = parent.threadID else { throw DarvisError.unsupported(Self.continueRefusal) }
        if parent.kind == .codex, parent.recoveryCheckedAt == nil, let turn = parent.turnID {
            try await refuseUnendedCodexTurn(parent, thread: thread, turn: turn)
        }
        if parent.kind == .claude { try refuseMissingClaudeSession(thread) }
        try validateProject(parent.projectPath, kind: parent.kind)
        var request = TaskRequest(requestID: requestID, kind: parent.kind, prompt: ContinueRun.prompt(question: question, answer: answer),
                                  target: parent.target, projectPath: parent.projectPath, parentTaskID: parent.id)
        request.botReference = parent.botReference
        request.agentMode = parent.agentMode?.rawValue
        try refuseCodingSecret(request)
        try refuseTerminalHeld(thread)
        let record = automatic ? try await store.submitAutoContinue(request, parent: parent.id) : try await store.submit(request, continuingFall: true)
        guard record.status == .queued, !submitted.contains(record.id) else { return acknowledged(record) }
        submitted.insert(record.id)
        if await isRoutineChain(parent) { withoutStandingRules.insert(record.id) }
        scheduleExecution(record, existingThread: thread)
        return acknowledged(record)
    }

    func isRoutineChain(_ record: TaskRecord) async -> Bool {
        var current: TaskRecord? = record, seen = Set<UUID>()
        while let run = current, seen.insert(run.id).inserted {
            if withoutStandingRules.contains(run.id) || run.prompt.hasPrefix(RoutineExecutor.promptPrefix) { return true }
            guard let parentID = run.parentTaskID else { break }
            current = await store.get(parentID)
        }
        return false
    }

    package func asksEveryApproval(_ id: UUID) -> Bool { withoutStandingRules.contains(id) }

    static let continueRefusal = "이어 할 세션 없음 · 새 대화로 맡기기"

    func refuseMissingClaudeSession(_ session: String) throws {
        guard LiveClaudeSessions.transcript(sessionID: session.lowercased(), home: claudeHome) != nil else {
            throw DarvisError.unsupported("Claude 세션 기록 없음 · 새 대화로 맡기기")
        }
    }

    func refuseLeftoverWorker(_ id: UUID) throws {
        guard let workers, workers.recorded.contains(where: { $0.task == id && WorkerLedger.matches($0) }) else { return }
        throw DarvisError.unsupported("이전 실행 아직 종료 안 됨 · 자동 재실행 없음")
    }

    private func refuseUnendedCodexTurn(_ record: TaskRecord, thread: String, turn: String) async throws {
        guard let codexExecutable else { throw DarvisError.unsupported("Codex 실행 파일 없음") }
        let inspector = CodexSession(executable: codexExecutable, project: try await recordedCodingDirectory(record), prompt: "",
                                     logDirectory: logDirectory) { _ in }
        let outcome: CodexRecordedTurn
        do { outcome = try await inspector.readRecordedTurn(thread: thread, turn: turn) }
        catch { throw DarvisError.unsupported("이전 실행 종료 확인 실패 · 자동 재실행 없음") }
        if case .unresolved = outcome { throw DarvisError.unsupported("이전 실행 종료 확인 실패 · 자동 재실행 없음") }
    }

    func resumesFallenThread(_ record: TaskRecord) async -> Bool {
        guard let parentID = record.parentTaskID, let parent = await store.get(parentID) else { return false }
        return parent.status != .completed
    }
}
