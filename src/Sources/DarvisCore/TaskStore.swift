import Foundation
import CryptoKit
import Darwin

public actor TaskStore {
    private let file: URL
    private let permissions: mode_t
    var records: [TaskRecord] {
        didSet { mutationVersion &+= 1 }
    }
    private var mutationVersion: UInt64 = 0
    public func version() -> UInt64 { mutationVersion }
    private var storedBytes: Int
    private var persistCache = TaskStorePersistCache()
    private let lock: Lock?
    public struct Locked: Error, LocalizedError {
        public var errorDescription: String? { "다른 Darvis가 이미 작업 목록을 열고 있어요. 먼저 그 Darvis를 끝내 주세요." }
    }
    var migrationFrozen = false
    private let approvalKey = SymmetricKey(size: .bits256)
    private var clock: @Sendable () -> Date = { Date() }
    public func setClock(_ clock: @escaping @Sendable () -> Date) { self.clock = clock }
    private var persistedSourceExists: Bool
    public init(directory: URL, permissions: mode_t = 0o600, exclusive: Bool = false, stoppedWorkers: Set<UUID> = []) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        file = directory.appendingPathComponent("tasks.json")
        self.permissions = permissions
        lock = exclusive ? try Lock(directory.appendingPathComponent("tasks.json.lock")) : nil
        let source = StoreFileRead.read(file)
        if case .unreadable = source { throw DarvisError.transport("작업 기록 열기 실패 · 읽을 수 없음") }
        persistedSourceExists = { if case .read = source { return true }; return false }()
        if case .read(let data) = source {
            guard data.count <= 32_000_000 else { throw DarvisError.transport("작업 기록 열기 실패 · 파일 너무 큼") }
            records = try JSONDecoder().decode([TaskRecord].self, from: data)
            storedBytes = data.count
        } else { records = []; storedBytes = 0 }
        guard Set(records.map(\.id)).count == records.count, Set(records.map(\.requestID)).count == records.count else {
            throw DarvisError.transport("작업 기록 손상 · 기존 파일 보존됨")
        }
        let loaded = records
        var recovered = false
        for index in records.indices where records[index].codexSummary?.state == .preparing {
            records[index].codexSummary = .init(state: .unavailable, note: "앱이 다시 시작되어 요약이 중단됐어요. 답변 원문은 보존했습니다.")
            recovered = true
        }
        for index in records.indices {
            guard let notes = records[index].steerNotes, notes.contains(where: { $0.sentAt == nil && $0.failure == nil }) else { continue }
            records[index].steerNotes = notes.map { note in
                var note = note
                guard note.sentAt == nil && note.failure == nil else { return note }
                note.failure = note.afterDone != true || note.deliveryStartedAt != nil ? SteerNote.unconfirmed : SteerNote.afterDoneRestart
                return note
            }
            recovered = true
        }
        var undelivered = Set<UUID>()
        for index in records.indices {
            guard let history = records[index].approvalHistory,
                  history.contains(where: { $0.sentAt == nil && $0.unconfirmed != true && $0.lapsed != true }) else { continue }
            records[index].approvalHistory = history.map { exchange in
                var exchange = exchange
                if exchange.sentAt == nil && exchange.lapsed != true { exchange.unconfirmed = true }
                return exchange
            }
            undelivered.insert(records[index].id)
            recovered = true
        }
        if Self.dropUnsentAutoContinues(&records) { recovered = true }
        let now = Date()
        if Self.requeueUnspawned(&records, now: now) { recovered = true }
        resumableAtLaunch = records.filter { Self.resumesAfterRestart($0, now: now) }.map(\.id)
        for index in records.indices where !records[index].status.isTerminal && !resumableAtLaunch.contains(records[index].id) {
            let beforeAccept = records[index].isAwaitingAccept
            let openQuestion = records[index].pendingInput.map { $0.questions.map(\.question).joined(separator: " / ") }
            records[index].workPlan?.interrupt()
            records[index].status = Self.unsentContinuation(records[index]) ? .cancelled : .unknown
            records[index].pendingInput = nil
            records[index].pendingApproval = nil
            records[index].generation += 1
            records[index].progress = records[index].status == .cancelled ? Self.unsentContinuationLine : Self.restartLine(beforeAccept: beforeAccept, question: openQuestion,
                                                       workerStopped: stoppedWorkers.contains(records[index].id))
            records[index].updatedAt = Date()
            recovered = true
        }
        for index in records.indices where undelivered.contains(records[index].id) {
            records[index].progress += " " + CodexApprovalExchange.mayHaveBeenDelivered
        }
        if recovered {
            let data = try persistCache.encodeArray(records)
            storedBytes = try Self.writeFile(data, to: file, permissions: permissions)
            TaskTrace.committed(old: loaded, new: records, source: "store.restart")
        }
        if let archived = Self.archive(records, storedBytes: storedBytes, file: file, permissions: permissions, now: Date(), cache: &persistCache) {
            records = archived.records
            storedBytes = archived.bytes
            persistCache.prune(keeping: records)
        }
    }
    private final class Lock: Sendable {
        private let descriptor: Int32
        init(_ url: URL) throws {
            descriptor = open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw DarvisError.transport("작업 목록 잠금 파일 열기 실패") }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); throw Locked() }
        }
        deinit { close(descriptor) }
    }
    public static let restartQuestionPrefix = "재시작 전 질문 · "

    public static func restartQuestionLine(_ questions: String) -> String {
        let text = SecretText.scrub(questions.trimmingCharacters(in: .whitespacesAndNewlines))
        return restartQuestionPrefix + (text.count > 300 ? String(text.prefix(300)) + "…" : text) + restartQuestionHints[0]
    }

    public static let resumeWindow: TimeInterval = 60 * 60

    public private(set) var resumableAtLaunch: [UUID] = []

    public static func resumesAfterRestart(_ record: TaskRecord, now: Date) -> Bool {
        if unspawnedLaunch(record) { return true }
        if record.status == .queued, record.kind.isCodingAgent, record.teamRun?.attack != nil, record.createdAt <= now { return true }
        return record.status == .queued && (record.kind == .conversation || record.reviewOf != nil || record.teamOf != nil) && record.workPlan == nil
            && record.resumable == true && (record.reviewOf != nil || record.teamOf != nil || now.timeIntervalSince(record.createdAt) < resumeWindow)
            && record.createdAt <= now
    }

    public func all() -> [TaskRecord] { records.sorted { $0.createdAt < $1.createdAt } }
    package nonisolated var persistenceDirectory: URL { file.deletingLastPathComponent() }
    public func migrationArchive() throws -> TaskMigrationArchive {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try TaskMigrationArchive(data: encoder.encode(records.map(SecretText.forStore)))
    }

    public static func settledForMigration(_ record: TaskRecord) -> Bool {
        record.pendingInput == nil && record.pendingApproval == nil && record.codexSummary?.state != .preparing
            && !(record.inputHistory ?? []).contains(where: { $0.sentAt == nil && $0.lapsed != true })
            && !(record.approvalHistory ?? []).contains(where: { $0.sentAt == nil && $0.lapsed != true })
    }

    package func withMigrationArchive<T: Sendable>(
        _ operation: @Sendable (TaskMigrationArchive) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        let archive = try persistedMigrationArchive()
        guard archive.requiresReconciliation.isEmpty, records.allSatisfy(Self.settledForMigration) else { throw MigrationPreparationFailure.busy }
        migrationFrozen = true
        defer { migrationFrozen = false }
        let result = try await operation(archive)
        try Task.checkCancellation()
        guard try persistedMigrationArchive().sourceData == archive.sourceData else { throw MigrationPreparationFailure.sourceChanged }
        return result
    }
    private func persistedMigrationArchive() throws -> TaskMigrationArchive {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if descriptor < 0 {
            guard errno == ENOENT, !persistedSourceExists, records.isEmpty else { throw MigrationPreparationFailure.sourceChanged }
            return try migrationArchive()
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= 32_000_000 else { throw MigrationPreparationFailure.sourceChanged }
        let archive = try TaskMigrationArchive(data: handle.read(upToCount: 32_000_001) ?? Data())
        guard archive.records == records.map(SecretText.forStore) else { throw MigrationPreparationFailure.sourceChanged }
        return archive
    }
    public func get(_ id: UUID) -> TaskRecord? { records.first { $0.id == id } }
    public func connectAgentSession(_ session: AgentSession) throws -> TaskRecord {
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        guard session.kind.isCodingAgent, UUID(uuidString: session.threadID) != nil,
              session.unavailableReason == nil else { throw DarvisError.invalidRequest }
        archiveIfNeeded()
        guard records.count < 2000 else { throw DarvisError.invalidRequest }
        let matching = records.filter { $0.kind == session.kind && $0.threadID?.lowercased() == session.threadID.lowercased() }
        if let existing = matching.sorted(by: { $0.createdAt > $1.createdAt }).first {
            guard existing.canFollowUp, existing.agentConversation == true else {
                throw DarvisError.unsupported("이미 Darvis 작업 목록에 있는 대화")
            }
            var selected = existing
            selected.externalAgentSession = session
            var next = records
            next[next.firstIndex(where: { $0.id == existing.id })!] = selected
            try persist(next); records = next
            return selected
        }
        var record = TaskRecord(kind: session.kind, title: session.title, prompt: session.title,
                                target: session.kind.agentTitle, status: .completed,
                                progress: "기존 대화를 선택했어요. 다음 질문부터 이어서 보내요", threadID: session.threadID)
        record.agentConversation = true; record.externalAgentSession = session
        let next = records + [record]
        try persist(next); records = next
        return record
    }
    public func submit(_ request: TaskRequest, continuingFall: Bool = false) throws -> TaskRecord {
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        guard request.kind != .workPlan || request.workPlan != nil else { throw DarvisError.invalidRequest }
        guard !request.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              request.prompt.utf8.count <= 64_000, request.target.utf8.count <= 1024,
              (request.projectPath?.utf8.count ?? 0) <= 4096 else { throw DarvisError.invalidRequest }
        guard request.agentMode.map({ AgentMode(rawValue: $0) != nil }) ?? true, request.compare == nil || request.dispatchedBy != nil, request.canvasBox.map({ request.dispatchedBy != nil && CanvasDiagram.validID($0) }) ?? true else { throw DarvisError.invalidRequest }
        if let existing = records.first(where: { $0.requestID == request.requestID }) {
            guard existing.kind == request.kind, existing.prompt == request.prompt, existing.target == request.target,
                  existing.projectPath == request.projectPath, existing.parentTaskID == request.parentTaskID,
                  existing.botReference == request.botReference, existing.botContext == request.botContext,
                  existing.browserAction == request.browserAction, existing.pageURL == request.pageURL,
                  existing.appControl == request.appControl,
                  existing.agentConversation == request.agentConversation,
                  existing.agentMode == AgentMode.stored(request.agentMode), existing.dispatchedBy == request.dispatchedBy, existing.reviewOf == request.reviewOf, existing.reviewDiffHash == request.reviewDiffHash, existing.teamOf == request.teamOf, existing.acpWorker == request.acpWorker, existing.compare == request.compare, existing.codingVariant == request.codingVariant, existing.traceOf == request.traceOf, existing.canvasBox == request.canvasBox,
                  existing.workPlanStep == request.workPlanStep, existing.codexPrompt == request.codexPrompt,
                  (existing.attachments ?? []) == (request.attachments ?? []),
                  existing.workPlan?.plan == request.workPlan else { throw DarvisError.replayConflict }
            return existing
        }
        archiveIfNeeded(keeping: request.parentTaskID)
        if !request.kind.isCodingAgent, let parentID = request.parentTaskID,
           !records.contains(where: { $0.id == parentID }) { throw DarvisError.missingTask }
        if let parentID = request.parentTaskID, let parent = records.first(where: { $0.id == parentID }),
           parent.botReference != request.botReference { throw DarvisError.invalidRequest }
        if request.kind.isCodingAgent, let parentID = request.parentTaskID {
            let refusal = "더 최근 작업 있음 또는 아직 진행 중 · 최신 작업 고르기"
            guard let parent = records.first(where: { $0.id == parentID }),
                  parent.kind == request.kind, parent.projectPath == request.projectPath,
                  parent.agentConversation == request.agentConversation else { throw DarvisError.unsupported(refusal) }
            let latest = CodexTaskThreads.isLatest(parentID, in: records, kind: request.kind)
            guard parent.canFollowUp || continuingFall && parent.canContinue, latest else {
                throw !latest || !parent.status.isTerminal ? DarvisError.followUpRefused(refusal) : DarvisError.unsupported(refusal)
            }
        }
        guard records.count < 2000 else { throw DarvisError.transport("작업 기록 한도 도달 · 새 작업 저장 안 함") }
        var record = TaskRecord(requestID: request.requestID, kind: request.kind,
                                title: String(BotAssignment.withoutPreamble(request.prompt).prefix(48)), prompt: request.prompt, target: request.target,
                                projectPath: request.projectPath, messages: [.init(role: .user, text: request.prompt)])
        record.parentTaskID = request.parentTaskID
        if continuingFall { record.threadID = records.first { $0.id == request.parentTaskID }?.threadID }
        record.botReference = request.botReference
        record.resumable = request.resumable
        record.botContext = request.botContext
        record.agentMode = AgentMode.stored(request.agentMode); record.dispatchedBy = request.dispatchedBy; record.reviewOf = request.reviewOf; record.reviewDiffHash = request.reviewDiffHash; record.teamOf = request.teamOf; record.acpWorker = request.acpWorker; record.compare = request.compare; record.codingVariant = request.codingVariant; record.traceOf = request.traceOf; record.canvasBox = request.canvasBox
        record.workPlanStep = request.workPlanStep; record.agentConversation = request.agentConversation
        if let parentID = request.parentTaskID {
            record.externalAgentSession = records.first(where: { $0.id == parentID })?.externalAgentSession
        }
        if let attachments = request.attachments, !attachments.isEmpty {
            try PointingAttachment.validate(attachments)
            record.attachments = attachments
        }
        record.browserAction = request.browserAction
        record.appControl = request.appControl
        record.pageURL = request.pageURL
        if let plan = request.workPlan {
            try plan.validate()
            guard request.kind == .workPlan, request.prompt == plan.goal else { throw DarvisError.invalidRequest }
            record.workPlan = WorkPlanState(plan: plan)
        }
        if request.kind == .mission {
            guard let goal = MissionCommand.parse(request.prompt) else { throw DarvisError.invalidRequest }
            record.title = String(goal.prefix(48))
        }
        if let draft = request.codexPrompt {
            try draft.validate()
            guard request.kind.isCodingAgent, draft.text == request.prompt else { throw DarvisError.invalidRequest }
            record.codexPrompt = draft
            record.title = String(BotAssignment.withoutPreamble(draft.original).prefix(48))
            record.messages[0].text = draft.original
        }
        let next = records + [record]
        try persist(next)
        records = next
        return record
    }
    public func appendNote(_ id: UUID, text: String, messageID: UUID = UUID()) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].kind == .conversation else { return false }
        guard !text.isEmpty, text.utf8.count <= 4_000 else { throw DarvisError.invalidRequest }
        if records[index].messages.contains(where: { $0.id == messageID }) { return true }
        var next = records
        next[index].messages.append(.init(id: messageID, role: .system, text: text))
        try persist(next)
        records = next
        return true
    }
    @discardableResult
    public func update(_ id: UUID, generation: Int, status: TaskStatus, progress: String? = nil, result: String? = nil,
                       error: String? = nil, message: ConversationMessage? = nil, threadID: String? = nil, turnID: String? = nil, page: WebPageContent? = nil,
                       research: ResearchResult? = nil, mission: MissionState? = nil, answeredBy: AnswerSource? = nil,
                       provider: ProviderRun? = nil, launchPending: PendingLaunch? = nil) throws -> TaskRecord {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let current = records[index]
        guard current.generation == generation else { throw DarvisError.staleGeneration }
        guard !current.status.isTerminal else { throw DarvisError.invalidTransition }
        if current.status == .cancelling && ![.cancelled, .unknown, .failed].contains(status) { throw DarvisError.invalidTransition }
        guard status != .queued else { throw DarvisError.invalidTransition }
        guard (result?.utf8.count ?? 0) <= 1_000_000, (message?.text.utf8.count ?? 0) <= 1_000_000 else { throw DarvisError.invalidRequest }
        var next = records
        next[index].status = status
        if status.isTerminal { next[index].pendingInput = nil; next[index].pendingApproval = nil }
        next[index].updatedAt = Date()
        if let progress { next[index].progress = progress }
        if let result { next[index].result = result }
        if let error { next[index].error = error }
        if let message { next[index].messages.append(message) }
        if let threadID { next[index].threadID = threadID }
        if let turnID { next[index].turnID = turnID }
        if let answeredBy {
            guard current.kind == .conversation, answeredBy.model.count <= 16, (answeredBy.requested?.count ?? 0) <= 16 else { throw DarvisError.invalidRequest }
            next[index].answeredBy = answeredBy
        }
        if let provider {
            guard current.kind.isCodingAgent else { throw DarvisError.invalidRequest }
            next[index].provider = provider
        }
        if let launchPending { guard [.claude, .codex].contains(current.kind) else { throw DarvisError.invalidRequest }; next[index].launchPending = launchPending }
        if let page {
            guard page.text.utf8.count <= 64_000, page.title.utf8.count <= 1024 else { throw DarvisError.invalidRequest }
            next[index].page = page
        }
        if let research {
            guard current.kind == .research, try JSONEncoder().encode(research).count <= 240_000 else { throw DarvisError.invalidRequest }
            next[index].research = research
        }
        if let mission {
            guard current.kind == .mission else { throw DarvisError.invalidRequest }
            try mission.validate()
            next[index].mission = mission
        }
        try persist(next)
        records = next
        return next[index]
    }

    @discardableResult
    public func setBrief(_ id: UUID, generation: Int, brief: AgentBriefRecord, progress: String? = nil) throws -> TaskRecord {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let current = records[index]
        guard current.generation == generation, current.kind.isCodingAgent, !current.status.isTerminal else { throw DarvisError.staleGeneration }
        guard brief.text.utf8.count <= 24_000, brief.original.utf8.count <= 64_000 else { throw DarvisError.invalidRequest }
        var next = records
        next[index].brief = brief
        if let progress { next[index].progress = progress }
        next[index].updatedAt = Date()
        try persist(next); records = next
        return next[index]
    }

    @discardableResult
    public func updateWorkPlan(_ id: UUID, generation: Int, state: WorkPlanState) throws -> TaskRecord {
        try state.validate()
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let current = records[index]
        guard current.generation == generation, current.kind == .workPlan,
              !current.status.isTerminal, current.status != .cancelling,
              current.workPlan?.plan == state.plan else { throw DarvisError.staleGeneration }
        var next = records
        next[index].workPlan = state
        next[index].progress = state.progress
        next[index].updatedAt = Date()
        try persist(next); records = next
        return next[index]
    }

    public func resumeWorkPlan(_ id: UUID, generation: Int) throws -> TaskRecord {
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        guard generation >= 0, generation < Int.max - 1 else { throw DarvisError.invalidRequest }
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].kind == .workPlan else { throw DarvisError.missingTask }
        let current = records[index]
        if current.generation == generation + 1, ![TaskStatus.cancelling, .cancelled].contains(current.status) { return current }
        guard current.generation == generation, [.failed, .cancelled, .unknown].contains(current.status),
              var state = current.workPlan else { throw DarvisError.staleGeneration }
        try state.prepareToResume()
        var next = records
        next[index].workPlan = state
        next[index].generation += 1
        next[index].status = .queued
        next[index].pendingApproval = nil
        next[index].error = nil
        next[index].result = nil
        next[index].progress = "완료한 결과를 확인하고 남은 작업을 이어갑니다"
        next[index].updatedAt = Date()
        try persist(next); records = next
        return next[index]
    }

    @discardableResult
    public func updateMission(_ id: UUID, generation: Int, progress: String? = nil,
                              _ mutate: @Sendable (inout MissionState) -> Void) throws -> TaskRecord {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let current = records[index]
        guard current.generation == generation else { throw DarvisError.staleGeneration }
        guard !current.status.isTerminal, current.status != .cancelling, current.kind == .mission,
              var mission = current.mission else { throw DarvisError.invalidTransition }
        mutate(&mission)
        try mission.validate()
        guard (progress?.utf8.count ?? 0) <= 16_000 else { throw DarvisError.invalidRequest }
        var next = records
        next[index].mission = mission
        if let progress { next[index].progress = progress }
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return next[index]
    }
    public func cancel(_ id: UUID) throws -> TaskRecord {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        if records[index].status.isTerminal {
            if records[index].kind.isCodingAgent, records[index].keepGoing == nil || Self.stopEndsWait(records[index], in: records) {
                var next = records
                if next[index].keepGoing == nil { next[index].keepGoing = KeepGoingMark(stopped: .stoppedByAlex) }
                if Self.stopEndsWait(next[index], in: next) { next[index].autoContinueCancelled = true }
                try persist(next)
                records = next
            }
            return records[index]
        }
        if records[index].status == .cancelling { return records[index] }
        var next = records
        next[index].generation += 1
        next[index].workPlan?.interrupt()
        next[index].status = .cancelling
        next[index].pendingInput = nil
        next[index].progress = "새 동작을 막고 중단을 확인하고 있어요"
        next[index].pendingApproval = nil
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return next[index]
    }

    @discardableResult
    public func finishExecution(_ id: UUID, generation: Int, status: TaskStatus, result: String? = nil, error: String? = nil,
                                plan: [AgentPlanItem]? = nil, narration: String? = nil, outcome: AgentOutcome? = nil,
                                receipt: (WorkReceipt, [AgentStep])? = nil, usageLimitResetAt: Date? = nil) throws -> TaskRecord {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let current = records[index]
        guard !current.status.isTerminal else { return current }
        guard [.completed, .cancelled, .failed, .unknown].contains(status) else { throw DarvisError.invalidTransition }
        let cancelledDuringExecution = current.status == .cancelling && current.generation == generation + 1
        guard current.generation == generation || cancelledDuringExecution else { throw DarvisError.staleGeneration }
        guard (result?.utf8.count ?? 0) <= 1_000_000 else { throw DarvisError.invalidRequest }
        var next = records
        next[index].status = status
        next[index].pendingInput = nil
        next[index].pendingApproval = nil
        next[index].updatedAt = Date()
        switch status {
        case .completed:
            next[index].progress = cancelledDuringExecution ? "중단 요청과 겹쳐 작업이 완료됐어요. 결과를 보존했습니다." : "결과가 도착했어요"
        case .cancelled: next[index].progress = "실행기의 중단 응답을 확인했어요"
        case .failed: next[index].progress = "작업을 완료하지 못했어요"
        default: next[index].progress = "실행 결과를 확인해야 해요"
        }
        if status == .completed, let outcome {
            next[index].agentOutcome = outcome
            if outcome == .failed { next[index].progress = AgentOutcome.failedProgress }
        }
        if let result {
            next[index].result = result
            if status == .completed { next[index].messages.append(.init(role: .assistant, text: result)) }
        }
        if let error { next[index].error = error }
        if let plan { next[index].agentPlan = plan }; if let narration { next[index].narration = narration }
        if let receipt { WorkReceipt.attach(receipt.0, steps: receipt.1, to: &next[index]) }
        next[index].usageLimitResetAt = current.status == .cancelling ? nil : usageLimitResetAt
        try persist(next)
        records = next
        return next[index]
    }

    public func awaitInput(_ id: UUID, generation: Int, input: CodexInputRequest) throws {
        try input.validate()
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let record = records[index]
        guard record.generation == generation, record.kind == .codex, record.status == .running,
              record.pendingInput == nil, record.pendingApproval == nil, (record.inputHistory?.count ?? 0) < 200 else { throw DarvisError.invalidTransition }
        var next = records
        next[index].status = .awaitingInput
        next[index].pendingInput = input
        next[index].progress = input.isBlocking ? "Codex가 답변을 기다리고 있어요" : "Codex가 작업하면서 질문을 보냈어요"
        next[index].updatedAt = Date()
        try persist(next)
        records = next
    }

    public func resolveInput(_ id: UUID, inputID: UUID) throws {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].pendingInput?.id == inputID else { return }
        var next = records
        next[index].pendingInput = nil
        if next[index].status == .awaitingInput {
            next[index].status = .running
            next[index].progress = "질문이 종료됐어요. Codex의 다음 응답을 기다립니다."
        }
        next[index].updatedAt = Date()
        try persist(next)
        records = next
    }

    public func claimAnswer(_ id: UUID, generation: Int, submission: CodexInputSubmission) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let record = records[index]
        if let previous = record.inputHistory?.first(where: { $0.submission.requestID == submission.requestID }) {
            guard previous.submission == submission else { throw DarvisError.replayConflict }
            if previous.lapsed == true { throw DarvisError.approvalLapsed }
            return false
        }
        guard record.generation == generation, record.status == .awaitingInput,
              let input = record.pendingInput, input.id == submission.inputID, input.expiresAt > Date() else {
            throw DarvisError.unsupported("이미 답했거나 끝난 질문 · 최신 작업 확인")
        }
        try input.validate(answers: submission.answers)
        var next = records
        next[index].inputHistory = (record.inputHistory ?? []) + [.init(question: input, submission: submission)]
        next[index].pendingInput = nil
        next[index].status = .running
        next[index].progress = "답변을 접수했어요. Codex에 전달하고 있어요."
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return true
    }

    public func markAnswerLapsed(_ id: UUID, requestID: UUID) throws {
        guard let index = records.firstIndex(where: { $0.id == id }),
              let answerIndex = records[index].inputHistory?.firstIndex(where: { $0.submission.requestID == requestID }) else {
            throw DarvisError.missingTask
        }
        guard records[index].inputHistory?[answerIndex].sentAt == nil else { return }
        var next = records
        next[index].inputHistory?[answerIndex].lapsed = true
        next[index].updatedAt = clock()
        try persist(next)
        records = next
    }

    public func markAnswerSent(_ id: UUID, requestID: UUID) throws {
        guard let index = records.firstIndex(where: { $0.id == id }),
              let answerIndex = records[index].inputHistory?.firstIndex(where: { $0.submission.requestID == requestID }) else {
            throw DarvisError.missingTask
        }
        var next = records
        next[index].inputHistory?[answerIndex].sentAt = Date()
        next[index].updatedAt = Date()
        try persist(next)
        records = next
    }

    public func awaitApproval(_ id: UUID, generation: Int, approval: CodexApprovalRequest) throws {
        try approval.validate()
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let record = records[index]
        guard record.generation == generation,
              record.kind.isCodingAgent || (record.kind == .browser && record.browserAction?.operation == .interact)
                || ([.conversation, .workPlan, .readChromeTab].contains(record.kind) && approval.kind == .browser), record.status == .running,
              record.pendingInput == nil, record.pendingApproval == nil else { throw DarvisError.invalidTransition }
        var stamped = approval
        stamped.proposalDigest = try approval.proposalDigest(key: approvalKey)
        var next = records
        next[index].pendingApproval = stamped
        next[index].status = .awaitingApproval
        next[index].progress = "이번 동작의 허용 여부를 기다리고 있어요"
        next[index].updatedAt = Date()
        try persist(next)
        records = next
    }

    public func resolveApproval(_ id: UUID, approvalID: UUID) throws {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].pendingApproval?.id == approvalID else { return }
        var next = records
        next[index].pendingApproval = nil
        if next[index].status == .awaitingApproval {
            next[index].status = .running
            next[index].progress = "실행 확인 요청이 종료됐어요. 다음 응답을 기다립니다."
        }
        next[index].updatedAt = Date()
        try persist(next)
        records = next
    }

    public func recordAutomaticApproval(_ id: UUID, generation: Int, approval: CodexApprovalRequest,
                                        decision: CodexApprovalDecision, note: String, basis: AutomaticBasis? = nil) throws {
        try recordAutomaticApproval(id, generation: generation, approval: approval,
                                    dispatched: .init(approvalID: approval.id, decision: decision), note: note, basis: basis)
    }

    public func recordAutomaticApproval(_ id: UUID, generation: Int, approval: CodexApprovalRequest,
                                        dispatched: CodexApprovalSubmission, note: String, basis: AutomaticBasis?) throws {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard dispatched.approvalID == approval.id else { throw DarvisError.invalidRequest }
        let record = records[index]
        guard record.generation == generation, !record.status.isTerminal else { throw DarvisError.invalidTransition }
        var next = records
        next[index].approvalHistory = Self.appendingApproval(CodexApprovalExchange(
            approval: approval, submission: dispatched,
            sentAt: Date(), automatic: true, basis: basis, note: note), to: record.approvalHistory)
        next[index].updatedAt = Date()
        try persist(next)
        records = next
    }

    public static let approvalHistoryLimit = 200

    static func appendingApproval(_ exchange: CodexApprovalExchange, to history: [CodexApprovalExchange]?) -> [CodexApprovalExchange] {
        var history = (history ?? []) + [exchange]
        while history.count > approvalHistoryLimit, let oldest = history.dropLast().firstIndex(where: { $0.sentAt != nil || $0.lapsed == true }) {
            history.remove(at: oldest)
        }
        return history
    }

    public static let unstampedDecision = "앱 업데이트 필요 · 새 앱에서 다시 결정"

    public func claimApproval(_ id: UUID, generation: Int, submission: CodexApprovalSubmission) throws -> Bool {
        guard let stamp = submission.proposalSHA256, !stamp.isEmpty else { throw DarvisError.unsupported(Self.unstampedDecision) }
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let record = records[index]
        let approval: CodexApprovalRequest
        switch ApprovalDecide.claim(record, generation: generation, submission: submission, now: clock()) {
        case .replay: return false
        case .replayLapsed: throw DarvisError.approvalLapsed
        case .conflict: throw DarvisError.replayConflict
        case .closed: throw DarvisError.unsupported("이미 결정했거나 끝난 확인 · 최신 작업 확인")
        case .open(let pending): approval = pending
        }
        guard stamp == (try approval.proposalDigest(key: approvalKey)) else { throw DarvisError.replayConflict }
        var next = records
        next[index].approvalHistory = Self.appendingApproval(.init(approval: approval, submission: submission), to: record.approvalHistory)
        next[index].pendingApproval = nil
        next[index].status = .running
        next[index].progress = "\(submission.decision.title) 결정을 전달하고 있어요. 실행 완료는 아직 확인하지 않았습니다."
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return true
    }

    public func claimSteer(_ id: UUID, generation: Int, note: SteerNote) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let record = records[index]
        if let previous = record.steerNotes?.first(where: { $0.id == note.id }) {
            guard previous.text == note.text, previous.afterDone != true else { throw DarvisError.replayConflict }
            return false
        }
        guard record.generation == generation, record.canSteer, (record.steerNotes?.count ?? 0) < SteerNote.maxPerTask else {
            throw DarvisError.unsupported("지금은 한마디 보내기 불가 · 최신 작업 확인")
        }
        var next = records
        next[index].steerNotes = (record.steerNotes ?? []) + [note]
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return true
    }

    public func finishSteer(_ id: UUID, noteID: UUID, failure: String?) throws {
        guard let index = records.firstIndex(where: { $0.id == id }),
              let noteIndex = records[index].steerNotes?.firstIndex(where: { $0.id == noteID }) else { throw DarvisError.missingTask }
        var next = records
        if let failure { next[index].steerNotes?[noteIndex].failure = failure }
        else { next[index].steerNotes?[noteIndex].sentAt = Date() }
        next[index].updatedAt = Date()
        try persist(next)
        records = next
    }

    public func claimSteerAfter(_ id: UUID, note: SteerNote) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let record = records[index]
        if let previous = record.steerNotes?.first(where: { $0.id == note.id }) {
            guard previous.text == note.text, previous.afterDone == true else { throw DarvisError.replayConflict }
            return false
        }
        guard record.canSteerAfter, (record.steerNotes?.count ?? 0) < SteerNote.maxPerTask else {
            throw DarvisError.unsupported(SteerNote.afterDoneUnavailable)
        }
        guard record.steerNotes?.contains(where: \.isWaiting) != true else { throw DarvisError.unsupported(SteerNote.afterDoneTaken) }
        var next = records
        var stored = note
        stored.afterDone = true
        next[index].steerNotes = (record.steerNotes ?? []) + [stored]
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return true
    }

    public func startSteerAfter(_ id: UUID, noteID: UUID) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }),
              let noteIndex = records[index].steerNotes?.firstIndex(where: { $0.id == noteID }) else { throw DarvisError.missingTask }
        let note = records[index].steerNotes![noteIndex]
        guard note.isWaiting, note.deliveryStartedAt == nil else { return false }
        var next = records
        next[index].steerNotes?[noteIndex].deliveryStartedAt = Date()
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return true
    }

    public func finishSteerAfter(_ id: UUID, noteID: UUID, followUp: UUID?, failure: String?) throws {
        guard let index = records.firstIndex(where: { $0.id == id }),
              let noteIndex = records[index].steerNotes?.firstIndex(where: { $0.id == noteID }) else { throw DarvisError.missingTask }
        guard records[index].steerNotes![noteIndex].isWaiting else { return }
        var next = records
        let now = Date()
        if let followUp {
            next[index].steerNotes?[noteIndex].sentAt = now
            next[index].steerNotes?[noteIndex].followUpTaskID = followUp
        } else {
            next[index].steerNotes?[noteIndex].failure = failure ?? SteerNote.afterDoneDropped
        }
        next[index].updatedAt = now
        try persist(next)
        records = next
    }

    public func markKeepGoing(_ id: UUID, mark: KeepGoingMark) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard records[index].keepGoing == nil, records[index].status.isTerminal else { return false }
        var next = records
        next[index].keepGoing = mark
        if let line = mark.stopped?.shownLine { next[index].progress = line }
        next[index].updatedAt = Date()
        try persist(next)
        records = next
        return true
    }

    public func finishKeepGoing(_ id: UUID, followUp: UUID?, failure: String?) throws {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard var mark = records[index].keepGoing, mark.noteID != nil, mark.sentAt == nil, mark.failure == nil else { return }
        var next = records
        let now = Date()
        if let followUp {
            mark.sentAt = now
            mark.followUpTaskID = followUp
        } else {
            mark.failure = failure ?? KeepGoing.Reason.sendFailed.rawValue
            mark.stopped = .sendFailed
            next[index].progress = KeepGoing.Reason.sendFailed.shownLine ?? next[index].progress
        }
        next[index].keepGoing = mark
        next[index].updatedAt = now
        try persist(next)
        records = next
    }

    public func markApprovalLapsed(_ id: UUID, requestID: UUID) throws {
        guard let index = records.firstIndex(where: { $0.id == id }),
              let decisionIndex = records[index].approvalHistory?.firstIndex(where: { $0.submission.requestID == requestID }) else { throw DarvisError.missingTask }
        guard records[index].approvalHistory?[decisionIndex].sentAt == nil else { return }
        var next = records
        next[index].approvalHistory?[decisionIndex].lapsed = true
        next[index].approvalHistory?[decisionIndex].note = CodexApprovalExchange.lapsedNote
        if next[index].status == .running, next[index].pendingApproval == nil {
            next[index].progress = CodexApprovalExchange.lapsedNote + " 다음 응답을 기다립니다."
        }
        next[index].updatedAt = clock()
        try persist(next)
        records = next
    }

    public func markApprovalSent(_ id: UUID, requestID: UUID, note: String? = nil) throws {
        guard let index = records.firstIndex(where: { $0.id == id }),
              let decisionIndex = records[index].approvalHistory?.firstIndex(where: { $0.submission.requestID == requestID }) else { throw DarvisError.missingTask }
        var next = records
        next[index].approvalHistory?[decisionIndex].sentAt = Date()
        if let note { next[index].approvalHistory?[decisionIndex].note = note }
        next[index].updatedAt = Date()
        try persist(next)
        records = next
    }

    public func recover(_ id: UUID, generation: Int, status: TaskStatus, note: String,
                        result: String? = nil, error: String? = nil, outcome: AgentOutcome? = nil) throws -> TaskRecord {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard records[index].generation == generation, records[index].canCheckRecovery,
              [.completed, .cancelled, .failed, .unknown].contains(status) else { throw DarvisError.invalidTransition }
        guard (result?.utf8.count ?? 0) <= 1_000_000, (error?.utf8.count ?? 0) <= 16_000, note.utf8.count <= 16_000 else { throw DarvisError.invalidRequest }
        var next = records
        next[index].status = status
        next[index].pendingInput = nil
        let progress = records[index].progress
        let question = progress.range(of: Self.restartQuestionPrefix).map { String(progress[$0.lowerBound...]) }
        let line = status == .completed && outcome == .failed ? AgentOutcome.failedProgress : note
        next[index].progress = question.map { line + "\n" + $0 } ?? line
        if status == .completed, let outcome { next[index].agentOutcome = outcome }
        next[index].updatedAt = Date()
        next[index].recoveryCheckedAt = next[index].updatedAt
        next[index].pendingApproval = nil
        next[index].error = error
        if let result { next[index].result = result }
        if status == .completed, let result, !result.isEmpty {
            next[index].messages.append(.init(role: .assistant, text: result))
        }
        try persist(next)
        records = next
        return next[index]
    }

    func persist(_ next: [TaskRecord]) throws {
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        let data = try persistCache.encodeArray(next)
        storedBytes = try Self.writeFile(data, to: file, permissions: permissions)
        persistedSourceExists = true
        persistCache.prune(keeping: next)
        persistCount += 1
        TaskTrace.committed(old: records, new: next)
    }
    public private(set) var persistCount = 0
    @discardableResult
    private static func writeFile(_ data: Data, to file: URL, permissions: mode_t) throws -> Int {
        guard data.count <= 32_000_000 else { throw DarvisError.transport("작업 기록 저장 한도 초과") }
        try ProtectedFile.replace(file, with: data, permissions: permissions)
        return data.count
    }
    @discardableResult
    private static func persist(_ records: [TaskRecord], to file: URL, permissions: mode_t) throws -> Int {
        var cache = TaskStorePersistCache()
        return try writeFile(cache.encodeArray(records), to: file, permissions: permissions)
    }

    static let archiveHighWater = 1800
    static let archiveHighBytes = 24_000_000
    static let archiveLowWater = 1500
    static let archiveLowBytes = 16_000_000
    static let archiveMinimumAge: TimeInterval = 24 * 60 * 60

    private func archiveIfNeeded(keeping: UUID? = nil, now: Date = Date()) {
        guard !migrationFrozen, let archived = Self.archive(records, storedBytes: storedBytes, file: file, permissions: permissions,
                                          keeping: keeping, now: now, cache: &persistCache) else { return }
        records = archived.records
        storedBytes = archived.bytes
        persistCache.prune(keeping: records)
    }

    private static func archive(_ records: [TaskRecord], storedBytes: Int, file: URL, permissions: mode_t,
                                keeping: UUID? = nil, now: Date, cache: inout TaskStorePersistCache) -> (records: [TaskRecord], bytes: Int)? {
        guard records.count >= archiveHighWater || storedBytes >= archiveHighBytes else { return nil }
        let keyByID = TaskChain.keys(in: records)
        let keys = records.map { keyByID[$0.id] ?? "task:" + $0.id.uuidString }
        var chains: [String: [Int]] = [:]
        for (index, key) in keys.enumerated() { chains[key, default: []].append(index) }
        var referenced = Set<String>()
        for (index, record) in records.enumerated() {
            guard let parentID = record.parentTaskID, let parentKey = keyByID[parentID], parentKey != keys[index] else { continue }
            referenced.insert(parentKey)
        }
        if let keeping, let key = keyByID[keeping] { referenced.insert(key) }
        for (index, record) in records.enumerated() where AutoContinue.waits(record, in: records) { referenced.insert(keys[index]) }
        let cutoff = now.addingTimeInterval(-archiveMinimumAge)
        let eligible = chains.compactMap { key, members -> (key: String, newest: Date, members: [Int])? in
            guard !referenced.contains(key) else { return nil }
            var newest = Date.distantPast
            for index in members {
                let record = records[index]
                guard [.completed, .cancelled, .failed].contains(record.status),
                      record.pendingApproval == nil, record.pendingInput == nil else { return nil }
                newest = max(newest, record.updatedAt)
            }
            return newest <= cutoff ? (key, newest, members) : nil
        }.sorted { $0.newest != $1.newest ? $0.newest < $1.newest : $0.key < $1.key }
        guard !eligible.isEmpty else { return nil }

        var remainingCount = records.count
        var remainingBytes = storedBytes
        var moving = Set<Int>()
        for chain in eligible {
            guard remainingCount > archiveLowWater || remainingBytes > archiveLowBytes else { break }
            for index in chain.members {
                remainingBytes -= cache.encodedSize(for: records[index]) + 1
            }
            remainingCount -= chain.members.count
            moving.formUnion(chain.members)
        }
        let moved = records.indices.filter { moving.contains($0) }.map { records[$0] }
        let remaining = records.indices.filter { !moving.contains($0) }.map { records[$0] }

        let directory = file.deletingLastPathComponent().appendingPathComponent("tasks-archive")
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(identifier: "UTC")
        stamp.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let archive = directory.appendingPathComponent(
            "tasks-archive-\(stamp.string(from: now))-\(UUID().uuidString.lowercased().prefix(8)).json")
        var created = false
        do {
            if (try? FileManager.default.attributesOfItem(atPath: directory.path)) == nil {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                created = true
            }
            try ProtectedFile.replace(archive, with: cache.encodeArray(moved), permissions: 0o600)
        } catch {
            if created { try? FileManager.default.removeItem(at: directory) }
            return nil
        }
        do {
            let bytes = try writeFile(cache.encodeArray(remaining), to: file, permissions: permissions)
            TaskTrace.committed(old: records, new: remaining, source: "store.archive")
            return (remaining, bytes)
        } catch {
            return nil
        }
    }
}
