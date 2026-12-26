import Foundation
import AppKit
import DarvisCore

public actor HostClient: DarvisClient {
    private enum MigrationPhase { case open, draining, snapshot }
    private var migrationPhase = MigrationPhase.open
    var migrationOperations = 0
    private var migrationExecutions = 0
    var migrationCallbacks = 0
    var migrationFetches = 0
    private var steerAfterHandovers = 0
    package var migrationDraining: Bool { migrationPhase != .open }

    func beginMigrationOperation(admission: Bool) throws {
        guard migrationPhase == .open || (!admission && migrationPhase == .draining) else {
            throw DarvisError.unsupported("작업 기록 준비하는 중 · 잠시 뒤 다시")
        }
        migrationOperations += 1
    }

    @discardableResult func scheduleExecution(_ record: TaskRecord, existingThread: String? = nil) -> Task<Void, Never> {
        migrationExecutions += 1
        return Task {
            await execute(record, existingThread: existingThread)
            migrationExecutions -= 1
        }
    }

    func migrationFetchFinished() { migrationFetches -= 1 }
    func migrationCallbackFinished() { migrationCallbacks -= 1 }

    private var migrationRuntimeIdle: Bool {
        migrationOperations == 0 && migrationExecutions == 0 && migrationCallbacks == 0 && migrationFetches == 0
            && running.values.allSatisfy { $0.codex == nil && $0.claude == nil && $0.chrome == nil } && steerGates.isEmpty
            && conversations.isEmpty && researchFetches.isEmpty && reads.isEmpty && summaries.isEmpty
            && recoveries.isEmpty && missionAgents.isEmpty && activeMissionRequest == nil && activeWorkPlanRequest == nil
            && steerAfterWaiting.isEmpty && steerAfterHandovers == 0
    }

    package func withMigrationDrain<T: Sendable>(timeout: Duration = .seconds(30),
        ready: @Sendable () async -> Bool = { true },
        operation: @Sendable (TaskStore) async throws -> T
    ) async throws -> T {
        guard migrationPhase == .open, steerAfterHandovers == 0 else { throw MigrationPreparationFailure.frozen }
        guard timeout > .zero, timeout <= .seconds(300) else { throw DarvisError.invalidRequest }
        try Task.checkCancellation()
        migrationPhase = .draining
        defer { migrationPhase = .open }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            try Task.checkCancellation()
            guard persistenceFaults.isEmpty else { throw MigrationPreparationFailure.busy }
            if migrationRuntimeIdle, await ready(), migrationRuntimeIdle {
                try Task.checkCancellation()
                guard persistenceFaults.isEmpty, ContinuousClock.now < deadline else { throw MigrationPreparationFailure.busy }
                migrationPhase = .snapshot
                return try await operation(store)
            }
            guard ContinuousClock.now < deadline else { throw MigrationPreparationFailure.busy }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private let taskSnapshots = TaskListSnapshots()
    private var liveOverlayVersion: UInt64 = 0
    private var lastDeltaStamp: (storeVersion: UInt64, liveVersion: UInt64, revision: UInt64)?

    public func taskSnapshot(cursor: UUID?) async throws -> TaskSnapshotPage {
        if let cursor { return try await taskSnapshots.next(cursor) }
        let storeVersion = await store.version()
        let liveVersion = liveOverlayVersion
        let page = try await taskSnapshots.start(listTasks())
        if running.isEmpty, let rev = page.revision, liveOverlayVersion == liveVersion, await store.version() == storeVersion {
            lastDeltaStamp = (storeVersion, liveVersion, rev)
        } else {
            lastDeltaStamp = nil
        }
        return page
    }
    public func taskDelta(sinceRevision: UInt64?) async throws -> TaskDeltaReply {
        if running.isEmpty, let since = sinceRevision, let stamp = lastDeltaStamp,
           since == stamp.revision, liveOverlayVersion == stamp.liveVersion,
           await store.version() == stamp.storeVersion {
            return TaskDeltaReply(revision: stamp.revision, unchanged: true)
        }
        let storeVersion = await store.version()
        let liveVersion = liveOverlayVersion
        let reply = try await taskSnapshots.delta(listTasks(), sinceRevision: sinceRevision)
        if running.isEmpty, !reply.fullRequired, liveOverlayVersion == liveVersion, await store.version() == storeVersion {
            lastDeltaStamp = (storeVersion, liveVersion, reply.revision)
        } else {
            lastDeltaStamp = nil
        }
        return reply
    }
    let store: TaskStore
    let codexExecutable: URL?
    let claudeExecutable: URL?
    let rules: ApprovalRules?
    let logDirectory: URL
    let workers: WorkerLedger?
    let codexInactivityTimeout: Int
    let codexInterruptGrace: Int
    let sessionClock: SessionClock
    let codexLaunchOverride: CodexLaunch?
    let keepGoingEnabled: Bool
    var teamRunEnabled: (@Sendable () -> Bool)?
    package func setTeamRun(_ read: (@Sendable () -> Bool)?) { teamRunEnabled = read }
    var planUsage: @Sendable () -> PlanUsageSnapshot = { .empty }
    var usageNow: @Sendable () -> Date = { Date() }
    package func setPlanUsage(_ read: @escaping @Sendable () -> PlanUsageSnapshot,
                              now: @escaping @Sendable () -> Date = { Date() }) {
        planUsage = read; usageNow = now
    }
    var teamReleased: Set<UUID> = []
    let claudeApprovalWindow: Duration
    var claudeSteerHold: Duration = .seconds(120)
    package func setClaudeSteerHold(_ hold: Duration) { claudeSteerHold = hold }
    var claudeHome = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    public func setClaudeHome(_ home: URL) { claudeHome = home }
    let chromeTabConfirmationWindow: TimeInterval
    private var allowedProjects: Set<String>
    var submitted: Set<UUID> = []
    var autoContinuePassing = false
    var withoutStandingRules: Set<UUID> = []
    var spokenRequests: Set<UUID> = []
    var submittedAt: [UUID: ContinuousClock.Instant] = [:]
    var startEngines: [UUID: ConversationEngine] = [:]
    var turnPicks: [UUID: ConversationTurnPick] = [:]
    var turnEngines: [UUID: ConversationEngine] = [:]
    var localAskIDs: Set<UUID> = []
    var running: [UUID: RunningTask] = [:] { didSet { liveOverlayVersion &+= 1 } }
    private var recoveries: [UUID: Task<TaskRecord, Error>] = [:]
    private var steerGates: [UUID: (task: UUID, gate: AppLaunchGate)] = [:]
    var sessionFileGrants: [UUID: ObjectIdentifier] = [:]
    var launchGates: [UUID: AppLaunchGate] = [:]
    var stoppedRuns: [UUID: AnyObject] = [:]
    var persistenceFaults: [UUID: String] = [:] { didSet { liveOverlayVersion &+= 1 } }
    var steerAfterWaiting: Set<UUID> = []
    var reads: [UUID: Task<Void, Never>] = [:]
    let conversation: LocalConversation
    var conversations: [UUID: Task<Void, Never>] = [:]
    var liveSteps: [UUID: [AgentStep]] = [:] { didSet { liveOverlayVersion &+= 1 } }
    var liveStepOrder: [UUID] = []
    var liveStepSummaries: [UUID: AgentStepSummary] = [:] { didSet { liveOverlayVersion &+= 1 } }
    var loggedSteps: [UUID: [AgentStep]] = [:]
    var livePlans: [UUID: [AgentPlanItem]] = [:] { didSet { liveOverlayVersion &+= 1 } }
    var liveNarrations: [UUID: String] = [:] { didSet { liveOverlayVersion &+= 1 } }
    private var liveConversationSteps: [UUID: [ConversationStep]] = [:] { didSet { liveOverlayVersion &+= 1 } }
    private var liveConversationPlans: [UUID: ConversationPlan] = [:] { didSet { liveOverlayVersion &+= 1 } }
    private var liveWorkOrder: [UUID] = []
    var conversationStanding: [UUID: Set<String>] = [:]
    private var changeListeners: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var lastChange = Date.distantPast
    private var deferredChange: Task<Void, Never>?
    var conversationApprovals: [UUID: (id: UUID, continuation: CheckedContinuation<ConversationConfirmation, Error>)] = [:]
    var handedOffDecisions: Set<HandedOffDecision> = []
    struct HandedOffDecision: Hashable { let task: UUID; let approval: UUID }
    var conversationSpokenDecision: [UUID: Bool] = [:]
    var wholeDraftAccepted: [UUID: [UUID]] = [:]
    var dispatchReserved: Set<UUID> = []
    var compareCleaning: Set<UUID> = []
    var acpWorkerList: @Sendable () -> [ACPWorker] = { ACPWorkers.all() }
    var fanInChecking = false
    var fanInAgain = false
    var onContextNote: (@Sendable (UUID) async -> Void)?
    public func setContextNoteListener(_ listener: (@Sendable (UUID) async -> Void)?) { onContextNote = listener }
    var compareWriter: CompareWriter?
    let irreversible: IrreversibleGate
    var afterApprovalClaimed: (@Sendable () async -> Void)?
    let chromePortName: String
    let pageNetwork: PublicNetwork
    let research: LocalResearch
    var researchFetches: [UUID: Task<Void, Never>] = [:]
    let codexWriting: CodexWriting
    var summaries: [UUID: Task<Void, Never>] = [:]
    private struct DraftJob {
        enum State {
            case preparing(Task<Void, Never>)
            case ready(CodexPromptDraft)
            case cancelled
        }
        let text: String
        let project: String
        let parent: UUID?
        let created = ContinuousClock.now
        var state: State
    }
    private var draftJobs: [UUID: DraftJob] = [:]
    let missionBudgets: MissionBudgets
    let missionBrowser: (@Sendable () async -> MissionBrowserChoice)?
    var missionAgents: [UUID: MissionAgent] = [:]
    var activeMissionRequest: UUID?
    let chromeActivation: any MissionBrowserActivating
    var missionShots: [UUID: MissionShot] = [:]
    var missionShotStarted: [UUID: Date] = [:]
    private let briefWriter: AgentBrief.Writer?
    private let screenContext: (@Sendable () async -> (frontmost: String?, chromeURL: String?))?
    let moment: MomentContext?
    var activeWorkPlanRequest: UUID?
    var instructionStarting: Set<UUID> = []
    var instructionWatches: [UUID: InstructionSnapshot] = [:]
    var instructionComparing: Set<UUID> = []
    var instructionWindows = InstructionWindows()
    var instructionChanges: [UUID: [InstructionChange]] = [:] { didSet { liveOverlayVersion &+= 1 } }
    var instructionChangesLoaded = false
    static let missionStoppedResult = "임무를 멈췄어요. 여기까지 찾은 내용은 표에 남아 있어요."
    public init(store: TaskStore, codexExecutable: URL?, allowedProjects: [URL], chromePortName: String = ChromeTabReader.portName,
                pageNetwork: PublicNetwork = .live,
                research: LocalResearch = .init(), codexWriting: CodexWriting = .init(), claudeExecutable: URL? = nil,
                conversation: LocalConversation = .init(), approvalDirectory: URL,
                codexInactivityTimeout: Int = 600, codexInterruptGrace: Int = 10,
                missionBudgets: MissionBudgets = .init(), missionBrowser: (@Sendable () async -> MissionBrowserChoice)? = nil,
                chromeActivation: any MissionBrowserActivating = ChromeActivation(),
                briefWriter: AgentBrief.Writer? = nil,
                screenContext: (@Sendable () async -> (frontmost: String?, chromeURL: String?))? = nil,
                moment: MomentContext? = nil, keepGoing: Bool = true,
                claudeApprovalWindow: Duration = .seconds(600), chromeTabConfirmationWindow: TimeInterval = 60,
                workers: WorkerLedger? = nil, teamRun: (@Sendable () -> Bool)? = nil,
                planUsage: @escaping @Sendable () -> PlanUsageSnapshot = { .empty },
                sessionClock: SessionClock = .live,
                codexLaunchOverride: CodexLaunch? = nil) {
        self.store = store; self.codexExecutable = codexExecutable
        self.sessionClock = sessionClock
        self.codexLaunchOverride = codexLaunchOverride
        self.claudeExecutable = claudeExecutable
        self.chromePortName = chromePortName
        self.pageNetwork = pageNetwork
        self.research = research
        self.codexWriting = codexWriting
        self.conversation = conversation
        self.rules = try? ApprovalRules(directory: approvalDirectory)
        self.logDirectory = approvalDirectory
        self.workers = workers
        self.irreversible = IrreversibleGate(directory: approvalDirectory)
        IrreversibleGate.active = irreversible
        self.codexInactivityTimeout = codexInactivityTimeout
        self.codexInterruptGrace = codexInterruptGrace
        self.missionBudgets = missionBudgets
        self.missionBrowser = missionBrowser
        self.chromeActivation = chromeActivation
        self.briefWriter = briefWriter
        self.screenContext = screenContext
        self.moment = moment
        self.keepGoingEnabled = keepGoing
        self.teamRunEnabled = teamRun
        self.planUsage = planUsage
        self.claudeApprovalWindow = claudeApprovalWindow
        self.chromeTabConfirmationWindow = chromeTabConfirmationWindow
        self.allowedProjects = Set(allowedProjects.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
    }
    func workerTag(_ record: TaskRecord) -> WorkerTag? {
        workers.map { WorkerTag(ledger: $0, task: record.id, generation: record.generation) }
    }
    public func allowedProjectPaths() -> [String] { allowedProjects.sorted() }
    public func selectProject(_ directory: URL) {
        allowedProjects = [directory.resolvingSymlinksInPath().standardizedFileURL.path]
    }
    public func listAgentSessions(_ kind: TaskKind) async throws -> [AgentSession] {
        let result: [AgentSession]
        if kind == .claude {
            guard claudeExecutable != nil else { throw DarvisError.unsupported("Claude Code CLI 없음") }
            result = try await Task.detached { try ClaudeDesktopSessions().list() }.value
        } else if kind == .codex { result = try await catalogCodex().storedSessions() }
        else { throw DarvisError.invalidRequest }
        let records = await store.all()
        return result.map { session in
            var value = session
            if records.contains(where: { $0.kind == kind && ($0.threadID ?? $0.externalAgentSession?.threadID) == session.threadID && !$0.status.isTerminal }) {
                value.unavailableReason = "Darvis에서 답변 중이에요. 완료 후 다시 선택해 주세요."
            }
            return value
        }
    }

    public func connectAgentSession(_ kind: TaskKind, threadID: String) async throws -> TaskRecord {
        try beginMigrationOperation(admission: true)
        defer { migrationOperations -= 1 }
        let session = try await resolveAgentSession(kind, threadID: threadID)
        let record = try await store.connectAgentSession(session)
        notifyChanged()
        return record
    }

    private func catalogCodex() throws -> CodexSession {
        guard let codexExecutable else { throw DarvisError.unsupported("Codex CLI 없음") }
        return CodexSession(executable: codexExecutable, project: FileManager.default.homeDirectoryForCurrentUser,
                            prompt: "", conversationOnly: true, logDirectory: logDirectory) { _ in }
    }

    private func resolveAgentSession(_ kind: TaskKind, threadID: String) async throws -> AgentSession {
        guard UUID(uuidString: threadID) != nil else { throw DarvisError.invalidRequest }
        let records = await store.all()
        guard !records.contains(where: { $0.kind == kind && ($0.threadID ?? $0.externalAgentSession?.threadID) == threadID && !$0.status.isTerminal }) else {
            throw DarvisError.unsupported("Darvis에서 답하는 중인 대화 · 답 끝난 뒤 보내기")
        }
        if kind == .claude { return try await Task.detached { try ClaudeDesktopSessions().resolve(threadID) }.value }
        guard kind == .codex, let session = try await catalogCodex().storedSessions(threadID: threadID).first else { throw DarvisError.invalidRequest }
        return session
    }

    private func validateExternalParent(_ request: TaskRequest) async throws {
        if await store.all().contains(where: { $0.requestID == request.requestID }) {
            _ = try await store.submit(request)
            return
        }
        guard let id = request.parentTaskID, let parent = await store.get(id), let saved = parent.externalAgentSession else { return }
        guard request.agentConversation == true, saved.kind == request.kind, saved.threadID == parent.threadID else { throw DarvisError.invalidRequest }
        let current = try await resolveAgentSession(saved.kind, threadID: saved.threadID)
        guard current.directory == saved.directory else { throw DarvisError.unsupported("대화 폴더 바뀜 · 대화 목록에서 다시 고르기") }
    }
    public func approvalRules() async -> [ApprovalRule] { await rules?.all() ?? [] }
    package func seedApprovalRule(_ request: CodexApprovalRequest, project: String) async throws {
        guard let rules else { throw DarvisError.unsupported("자동 허용 규칙 파일 열기 실패") }
        try await rules.add(request, project: project)
    }
    public func removeApprovalRule(_ id: UUID) async throws { try await rules?.remove(id) }
    public func addApprovalRule(kind: CodexApprovalKind, command: String?, folder: URL) async throws {
        guard let rules else { throw DarvisError.unsupported("자동 허용 규칙 파일 열기 실패") }
        try await rules.addManual(kind: kind, command: command, folder: folder)
    }
    public func connectionInfo() -> HostInfo {
        var info = HostInfo(name: Host.current().localizedName ?? "Mac", projectPath: allowedProjects.sorted().first, supportsConversation: true, supportsMission: true, supportsWorkPlan: true, supportsBotReference: true,
                            supportsTaskSnapshot: true)
        info.supportsSteer = true
        info.supportsSteerAfterDone = true
        info.supportsContinueRun = true
        info.supportsAutoContinue = true
        info.supportsTurnEngine = true
        info.supportsConversationPick = true
        info.wakeMAC = HostSharing.wakeMAC()
        return info
    }
    public func hostInfo() async throws -> HostInfo? { connectionInfo() }
    public func listTasks() async throws -> [TaskRecord] {
        var records = await store.all()
        for position in records.indices {
            if !records[position].status.isTerminal { records[position].activity = nil }
            records[position].steps = nil
            records[position].stepSummary = nil
            if records[position].kind == .conversation {
                records[position].conversationSteps = nil
                records[position].conversationPlan = nil
            }
        }
        let index = TaskIndex(records.map(\.id))
        if !instructionChangesLoaded {
            instructionChangesLoaded = true
            let saved = InstructionChangeStore(directory: logDirectory).load(keeping: Set(records.map(\.id)))
            instructionChanges.merge(saved) { current, _ in current }
        }
        for (id, rows) in instructionChanges { if let position = index.position(of: id) { records[position].instructionChanges = rows } }
        for (id, steps) in liveSteps { if let position = index.position(of: id) { records[position].steps = steps } }
        for (id, summary) in liveStepSummaries { if let position = index.position(of: id) { records[position].stepSummary = summary } }
        for (id, plan) in livePlans { if let position = index.position(of: id) { records[position].agentPlan = plan } }
        for (id, narration) in liveNarrations { if let position = index.position(of: id) { records[position].narration = narration } }
        for (id, steps) in liveConversationSteps {
            if let position = index.position(of: id), records[position].kind == .conversation { records[position].conversationSteps = steps }
        }
        for (id, plan) in liveConversationPlans {
            if let position = index.position(of: id), records[position].kind == .conversation { records[position].conversationPlan = plan }
        }
        for (id, task) in running {
            guard let position = index.position(of: id), !records[position].status.isTerminal else { continue }
            if let time = task.unpersistedTextTime, time > records[position].updatedAt { records[position].updatedAt = time }
            if let activity = task.activity { records[position].activity = activity }
            guard let partial = task.partialResult else { continue }
            records[position].result = partial
            records[position].progress = "답변하고 있어요"
        }
        for (id, fault) in persistenceFaults {
            guard let position = index.position(of: id) else { continue }
            if running[id]?.partialResult != nil, !records[position].status.isTerminal { continue }
            records[position].status = .unknown
            records[position].error = fault
            records[position].progress = "상태 저장 실패로 실행 결과를 확인해야 해요"
        }
        return records
    }
    public nonisolated func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let id = UUID()
            Task { await self.addChangeListener(id, continuation) }
            continuation.onTermination = { _ in Task { await self.removeChangeListener(id) } }
        }
    }
    private func addChangeListener(_ id: UUID, _ continuation: AsyncStream<Void>.Continuation) {
        changeListeners[id] = continuation
    }
    private func removeChangeListener(_ id: UUID) { changeListeners.removeValue(forKey: id) }
    func notifyChanged() {
        requestFanInCheck()
        if !steerAfterWaiting.isEmpty {
            migrationCallbacks += 1
            Task { await self.deliverSteerAfter(); await self.migrationCallbackFinished() }
        }
        if deferredChange != nil { return }
        if Date().timeIntervalSince(lastChange) >= 0.1 {
            lastChange = Date()
            for listener in changeListeners.values { listener.yield() }
            return
        }
        deferredChange = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            await self?.flushChange()
        }
    }
    private func flushChange() {
        deferredChange = nil
        lastChange = Date()
        for listener in changeListeners.values { listener.yield() }
    }
    func conversationActivity(_ tool: String, record: TaskRecord) async {
        guard let chip = ToolActivity.chip(forTool: tool), running[record.id]?.activity != chip,
              let current = await store.get(record.id), !current.status.isTerminal else { return }
        withRunning(record.id) { $0.activity = chip }
        notifyChanged()
    }

    private func noteWork(_ id: UUID) {
        liveWorkOrder.removeAll { $0 == id }
        liveWorkOrder.append(id)
        while liveWorkOrder.count > 20 {
            let old = liveWorkOrder.removeFirst()
            liveConversationSteps.removeValue(forKey: old); liveConversationPlans.removeValue(forKey: old)
        }
    }

    func workPlan(_ title: String, steps: [AgentPlanItem], record: TaskRecord) {
        let previous = liveConversationPlans[record.id]
        let merged = AgentPlan.merge(steps, previous: previous?.steps)
        liveConversationPlans[record.id] = ConversationPlan(title: title, steps: merged, startedAt: previous?.startedAt ?? Date())
        noteWork(record.id)
        notifyChanged()
    }

    func workStarted(_ step: ConversationStep, record: TaskRecord) {
        var steps = liveConversationSteps[record.id] ?? []
        steps.append(step)
        if steps.count > 40 { steps.removeFirst(steps.count - 40) }
        liveConversationSteps[record.id] = steps
        noteWork(record.id)
        notifyChanged()
    }

    func workFinished(_ id: UUID, line: String, success: Bool, image: Data?, record: TaskRecord) {
        guard var steps = liveConversationSteps[record.id], let index = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[index].result = line
        steps[index].state = success ? .done : .failed
        if let image, let thumbnail = ConversationWork.thumbnail(image) {
            for other in steps.indices { steps[other].thumbnail = nil }
            steps[index].thumbnail = thumbnail
        }
        liveConversationSteps[record.id] = steps
        notifyChanged()
    }

    func workDecision(_ approval: CodexApprovalRequest, decision: CodexApprovalDecision, record id: UUID) {
        guard liveConversationSteps[id] != nil || liveConversationPlans[id] != nil || approval.cwd == CallApproval.screenTarget else { return }
        let target = approval.command.map { ConversationWork.redacted($0, limit: 60) } ?? ""
        var steps = liveConversationSteps[id] ?? []
        steps.append(ConversationStep(tool: "approval", verb: "확인", target: target, result: ConversationWork.decisionLine(decision),
                                      state: decision == .decline ? .failed : .done))
        liveConversationSteps[id] = steps
        noteWork(id)
    }

    func conversationProgress(_ text: String, record: TaskRecord) async {
        guard let current = await store.get(record.id), !current.status.isTerminal else { return }
        withRunning(record.id) { $0.partialResult = text }
        notifyChanged()
    }

    func showCodexPreview(_ text: String, id: UUID) {
        guard running[id]?.partialResult != text else { return }
        withRunning(id) { $0.partialResult = text }
        notifyChanged()
    }

    package func previewCodexAnswer(_ text: String, id: UUID) {
        showCodexPreview(text, id: id)
    }
    public func submit(_ request: TaskRequest) async throws -> TaskRecord {
        guard request.dispatchedBy == nil, request.workPlanStep == nil, request.codingVariant == nil, request.traceOf == nil else { throw DarvisError.invalidRequest }
        return acknowledged(try await accept(request))
    }

    public func submit(_ request: TaskRequest, standingRules: Bool) async throws -> TaskRecord {
        guard request.dispatchedBy == nil, request.workPlanStep == nil, request.codingVariant == nil, request.traceOf == nil, standingRules || ([.conversation, .codex].contains(request.kind) && request.agentConversation != true) else {
            throw DarvisError.invalidRequest
        }
        return acknowledged(try await accept(request, standingRules: standingRules))
    }

    func acknowledged(_ record: TaskRecord) -> TaskRecord {
        TraceRecorder.shared.record(.init(trace: record.id, kind: .acceptAck, source: "host", generation: record.generation,
                                          status: record.status.rawValue, request: record.requestID, name: record.kind.rawValue))
        return record
    }

    func accept(_ request: TaskRequest, standingRules: Bool = true) async throws -> TaskRecord {
        let receivedAt = ContinuousClock.now
        try beginMigrationOperation(admission: true)
        defer { migrationOperations -= 1 }
        try refuseCodingSecret(request)
        guard request.kind == .workPlan || request.workPlan == nil else { throw DarvisError.invalidRequest }
        guard request.kind == .appControl || request.appControl == nil else { throw DarvisError.invalidRequest }
        guard request.agentConversation != true || request.kind.isCodingAgent, request.reviewOf == nil, request.reviewDiffHash == nil else { throw DarvisError.invalidRequest }
        guard request.botContext.map({ request.kind == .conversation && BotAssignment.acceptsContext($0) }) ?? true else {
            throw DarvisError.invalidRequest
        }
        let startEngine = request.conversationEngine.flatMap(ConversationEngine.init(rawValue:))
        guard request.conversationEngine == nil || (request.kind == .conversation && startEngine != nil) else { throw DarvisError.invalidRequest }
        guard request.conversationPick.map({ request.kind == .conversation && $0.isValid }) ?? true else { throw DarvisError.invalidRequest }
        let turnEngine = try Self.namedTurnEngine(request.turnEngine, kind: request.kind, prompt: request.prompt, attachments: request.attachments)
        try Self.validateAgentMode(request)
        if request.kind == .claude { return try await submitClaude(request) }
        if request.kind == .acp { return try await submitACP(request) }
        if request.kind == .codex, request.agentConversation == true { return try await acceptCodex(request) }
        let timing = CommandTiming.shared.begin(.hostAcceptance, requestID: request.requestID)
        defer { timing.finish(.failed) }
        guard request.parentTaskID == nil else { throw DarvisError.invalidRequest }
        guard request.kind == .conversation || (request.attachments ?? []).isEmpty else { throw DarvisError.invalidRequest }
        guard request.kind == .codex || request.codexPrompt == nil else { throw DarvisError.invalidRequest }
        guard request.kind == .readPage || request.pageURL == nil else { throw DarvisError.invalidRequest }
        switch request.kind {
        case .workPlan:
            guard let plan = request.workPlan, request.prompt == plan.goal, request.target == "Darvis",
                  request.browserAction == nil, request.appControl == nil else { throw DarvisError.invalidRequest }
            try plan.validate()
            if !plan.codingSteps.isEmpty {
                if let issue = plan.codingIssue { throw DarvisError.unsupported(issue) }
                var folder = plan
                folder.projectPath = request.projectPath
                try checkPlanFolder(folder)
            }
            let existingWorkPlan = await store.all().contains(where: { $0.requestID == request.requestID })
            guard activeWorkPlanRequest == nil || activeWorkPlanRequest == request.requestID || existingWorkPlan else {
                throw DarvisError.unsupported("다른 작업 묶음 진행 중 · 끝난 뒤 시작")
            }
            guard !SecretText.containsCredentials(plan.goal + "\n" + plan.steps.map(\.instruction).joined(separator: "\n")) else {
                throw DarvisError.unsupported("인증키·비밀번호로 보이는 내용 있음 · 지운 뒤 시작")
            }
        case .conversation:
            guard request.browserAction == nil, request.projectPath == nil, request.target == "Darvis" else { throw DarvisError.invalidRequest }
            try LocalConversation.validate(request.prompt)
            try validateAttachments(request.attachments)
        case .claude, .acp: throw DarvisError.invalidRequest
        case .launchApp:
            guard request.browserAction == nil, request.projectPath == nil, Self.bundleID(for: request.target) != nil else { throw DarvisError.unsupported("지원 앱 아님 · 메모·Safari·Chrome·Codex·계산기·Finder 등") }
            guard try LaunchableApp.parse(request.prompt)?.rawValue == request.target else { throw DarvisError.invalidRequest }
        case .appControl:
            guard request.browserAction == nil, request.projectPath == nil,
                  let action = request.appControl, try AppControlCommand.parse(request.prompt) == action,
                  request.target == (action.app?.rawValue ?? "Mac 앱") else { throw DarvisError.invalidRequest }
        case .calculate:
            guard request.browserAction == nil, request.projectPath == nil, request.target == "Darvis 계산",
                  try CalculationCommand.parse(request.prompt) != nil else { throw DarvisError.invalidRequest }
        case .browser:
            guard let action = request.browserAction, request.projectPath == nil,
                  request.target == action.browser.title, try BrowserCommand.parse(request.prompt) == action else { throw DarvisError.invalidRequest }
            if action.operation != .interact { _ = try action.destinationURL() }
        case .codex:
            guard request.browserAction == nil else { throw DarvisError.invalidRequest }
            try validateProject(request.projectPath)
        case .readPage:
            guard request.browserAction == nil, request.projectPath == nil, request.target == "공개 웹",
                  let url = request.pageURL, try WebReadCommand.parse(request.prompt) == url else { throw DarvisError.invalidRequest }
            _ = try WebReadCommand.validatedURL(url.absoluteString)
        case .readChromeTab:
            guard request.browserAction == nil, request.projectPath == nil, request.target == "Chrome",
                  ChromeTabCommand.matches(request.prompt) else { throw DarvisError.invalidRequest }
        case .research:
            guard request.browserAction == nil, request.pageURL == nil, request.projectPath == nil, request.target == "공개 웹",
                  try ResearchCommand.parse(request.prompt) != nil else { throw DarvisError.invalidRequest }
        case .mission:
            guard request.browserAction == nil, request.projectPath == nil, request.target == "Chrome",
                  let goal = MissionCommand.parse(request.prompt) else { throw DarvisError.invalidRequest }
            guard !SecretText.refusesCodingSend(goal), !SecretText.refusesCodingSend(request.prompt) else {
                throw DarvisError.unsupported("인증키나 비밀번호로 보이는 내용이 있어 임무를 시작하지 않았어요. 해당 부분을 지우고 다시 요청해 주세요.") // copy:prompt
            }
        }
        var request = Self.withoutEditedSecret(request)
        if request.kind == .workPlan {
            if request.workPlan?.codingSteps.isEmpty == false { request.workPlan?.projectPath = request.projectPath }
            else { request.projectPath = nil; request.workPlan?.projectPath = nil }
        }
        request.resumable = request.kind == .conversation && standingRules && startEngine == nil && turnEngine == nil && request.botReference == nil
            && request.botContext == nil && request.workPlan == nil ? true : nil
        var reservedMission = false
        let reservedWorkPlan = request.kind == .workPlan && activeWorkPlanRequest == nil
        if reservedWorkPlan { activeWorkPlanRequest = request.requestID }
        if request.kind == .mission {
            if activeMissionRequest == nil { activeMissionRequest = request.requestID; reservedMission = true }
            else if activeMissionRequest != request.requestID, !(await store.all().contains { $0.requestID == request.requestID }) {
                throw DarvisError.unsupported("다른 임무가 진행 중이에요. 끝나거나 중단한 뒤 다시 요청해 주세요.") // copy:prompt
            }
        }
        let record: TaskRecord
        do { record = try await store.submit(request) }
        catch { if reservedMission { activeMissionRequest = nil }; if reservedWorkPlan { activeWorkPlanRequest = nil }; throw error }
        if !standingRules { withoutStandingRules.insert(record.id) }
        if [.conversation, .mission].contains(record.kind) { notifyChanged() }
        guard record.status == .queued, !submitted.contains(record.id) else {
            if reservedMission, activeMissionRequest == request.requestID { activeMissionRequest = nil }
            if reservedWorkPlan { activeWorkPlanRequest = nil }
            timing.finish(.reused)
            return record
        }
        submitted.insert(record.id)
        if record.kind == .conversation, request.spoken == true { spokenRequests.insert(record.requestID) }
        if record.kind == .conversation, standingRules { submittedAt[record.requestID] = receivedAt }
        if record.kind == .conversation, let startEngine { startEngines[record.requestID] = startEngine }
        if record.kind == .conversation, let turnEngine { turnEngines[record.requestID] = turnEngine }
        if record.kind == .conversation, let pick = request.conversationPick { turnPicks[record.requestID] = pick }
        if [.launchApp, .browser, .appControl].contains(record.kind) { launchGates[record.id] = AppLaunchGate() }
        let task = scheduleExecution(record)
        if [.readPage, .readChromeTab].contains(record.kind) { reads[record.id] = task }
        if [.conversation, .workPlan].contains(record.kind) { conversations[record.id] = task }
        timing.finish(.succeeded)
        return record
    }
    public func prepareCodexPrompt(_ text: String, projectPath: String, parentTaskID: UUID?, requestID: UUID) async throws -> CodexPromptDraft? {
        try beginMigrationOperation(admission: true)
        defer { migrationOperations -= 1 }
        try validateProject(projectPath)
        _ = try await codexParentThread(parentTaskID, projectPath: projectPath)
        try CodexPromptDraft(original: text, text: text).validate()
        for (id, job) in draftJobs where ContinuousClock.now - job.created > .seconds(600) {
            if case .preparing(let task) = job.state { task.cancel() }
            draftJobs.removeValue(forKey: id)
        }
        if let job = draftJobs[requestID] {
            guard job.text == text, job.project == projectPath, job.parent == parentTaskID else { throw DarvisError.replayConflict }
            switch job.state {
            case .preparing: return nil
            case .ready(let draft): return draft
            case .cancelled: throw DarvisError.unsupported("취소된 프롬프트 · 새로 준비하기")
            }
        }
        guard draftJobs.count < 32 else { throw DarvisError.unsupported("준비 중인 프롬프트 한도 초과 · 잠시 뒤 다시") }
        guard researchFetches.isEmpty else {
            return .init(original: text, text: text, note: "로컬 모델이 검색 중이라 원문을 준비했어요. 확인하고 보낼 수 있어요.")
        }
        migrationFetches += 1
        let task = Task { [weak self, codexWriting] in
            do {
                let draft = try await codexWriting.prepare(text)
                try Task.checkCancellation()
                await self?.draftFinished(requestID, draft: draft)
            } catch { await self?.draftFinished(requestID, draft: .init(original: text, text: text, note: "프롬프트 준비가 중단되어 원문을 표시해요.")) }
            await self?.migrationFetchFinished()
        }
        draftJobs[requestID] = DraftJob(text: text, project: projectPath, parent: parentTaskID, state: .preparing(task))
        return nil
    }
    private func draftFinished(_ id: UUID, draft: CodexPromptDraft) {
        guard case .preparing = draftJobs[id]?.state else { return }
        draftJobs[id]?.state = .ready(draft)
    }
    public func cancelCodexPrompt(_ requestID: UUID) async throws {
        if case .preparing(let task) = draftJobs[requestID]?.state { task.cancel() }
        draftJobs[requestID]?.state = .cancelled
    }

    public func submitCodex(_ request: TaskRequest) async throws -> TaskRecord {
        guard request.dispatchedBy == nil, request.workPlanStep == nil, request.codingVariant == nil, request.traceOf == nil else { throw DarvisError.invalidRequest }
        return acknowledged(try await acceptCodex(request))
    }

    func acceptCodex(_ request: TaskRequest) async throws -> TaskRecord {
        try beginMigrationOperation(admission: true)
        defer { migrationOperations -= 1 }
        try refuseCodingSecret(request)
        let received = try await withParentMode(request)
        let receivedSize = try JSONEncoder().encode(received).count
        let request = Self.withoutEditedSecret(received)
        try await validateExternalParent(request)
        guard request.kind == .codex, request.target == CodingAgent.codex.title, request.browserAction == nil, request.pageURL == nil, request.appControl == nil, request.reviewOf == nil, request.reviewDiffHash == nil,
              let draft = request.codexPrompt, draft.text == request.prompt,
              receivedSize <= 60_000 else { throw DarvisError.invalidRequest }
        try draft.validate()
        try validateAgentRequest(request)
        try validateAttachments(request.attachments)
        let thread = try await codexParentThread(request.parentTaskID, projectPath: request.projectPath ?? "")
        let record = try await store.submit(request)
        guard record.status == .queued, !submitted.contains(record.id) else { return record }
        submitted.insert(record.id)
        scheduleExecution(record, existingThread: thread)
        return record
    }

    private static func validateAgentMode(_ request: TaskRequest) throws {
        guard let raw = request.agentMode else { return }
        guard AgentMode(rawValue: raw) != nil, request.kind.isCodingAgent, request.agentConversation != true else { throw DarvisError.invalidRequest }
    }

    private func withParentMode(_ request: TaskRequest) async throws -> TaskRequest {
        try Self.validateAgentMode(request)
        guard let id = request.parentTaskID, let parent = await store.get(id), parent.kind == request.kind else { return request }
        guard let raw = request.agentMode else {
            var inherited = request
            inherited.agentMode = parent.agentMode?.rawValue
            return inherited
        }
        guard AgentMode.stored(raw) == parent.agentMode else { throw DarvisError.unsupported("다른 모드는 새 대화로 보내기") }
        return request
    }

    private func codexParentThread(_ id: UUID?, projectPath: String) async throws -> String? {
        guard let id else { return nil }
        guard let parent = await store.get(id), parent.kind == .codex, parent.canFollowUp,
              (parent.projectPath ?? "") == projectPath, let thread = parent.threadID else {
            throw DarvisError.unsupported("이어서 보낼 Codex 작업 없음 · 프로젝트·완료 상태 확인")
        }
        return thread
    }

    private func submitClaude(_ request: TaskRequest) async throws -> TaskRecord {
        let received = try await withParentMode(request)
        let receivedSize = try JSONEncoder().encode(received).count
        let request = Self.withoutEditedSecret(received)
        try await validateExternalParent(request)
        guard request.target == CodingAgent.claude.title, request.browserAction == nil, request.pageURL == nil,
              let draft = request.codexPrompt, draft.text == request.prompt,
              receivedSize <= 60_000 else { throw DarvisError.invalidRequest }
        try draft.validate()
        try validateAgentRequest(request)
        try validateAttachments(request.attachments)
        var thread: String?
        if let id = request.parentTaskID {
            guard let parent = await store.get(id), parent.kind == .claude, parent.canFollowUp,
                  parent.projectPath == request.projectPath, let session = parent.threadID, UUID(uuidString: session) != nil else {
                throw DarvisError.unsupported("이어서 보낼 Claude Code 작업 없음 · 완료 상태·프로젝트 확인")
            }
            thread = session
        }
        let record = try await store.submit(request)
        guard record.status == .queued, !submitted.contains(record.id) else { return record }
        submitted.insert(record.id)
        scheduleExecution(record, existingThread: thread)
        return record
    }

    public func openCodexThread(_ id: UUID) async throws -> TaskRecord {
        guard let record = await store.get(id), record.kind == .codex, let thread = record.threadID else { throw DarvisError.missingTask }
        if record.agentConversation != true { try validateProject(record.projectPath) }
        let destination = try Self.codexThreadURL(thread)
        try await Self.openCodexURL(destination)
        return record
    }

    public static func codexThreadURL(_ thread: String) throws -> URL {
        guard UUID(uuidString: thread) != nil, let url = URL(string: "codex://threads/\(thread)") else { throw DarvisError.invalidRequest }
        return url
    }

    @MainActor private static func openCodexURL(_ destination: URL) async throws {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: LaunchableApp.codex.bundleID) else {
            throw DarvisError.unsupported("Codex 앱 없음")
        }
        let config = NSWorkspace.OpenConfiguration(); config.activates = true
        let _: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.open([destination], withApplicationAt: app, configuration: config) { opened, error in
                if let error { continuation.resume(throwing: error) }
                else if let opened { continuation.resume(returning: opened) }
                else { continuation.resume(throwing: DarvisError.transport("Codex 세션 열기 실패")) }
            }
        }
    }
    public func cancel(_ id: UUID) async throws -> TaskRecord {
        try beginMigrationOperation(admission: false)
        defer { migrationOperations -= 1 }
        let preventedLaunch = launchGates[id]?.cancel() ?? false
        _ = running[id]?.inputGate?.gate.cancel()
        _ = running[id]?.approvalGate?.gate.cancel()
        if let run = running[id]?.claude.map({ $0 as AnyObject }) ?? running[id]?.codex.map({ $0 as AnyObject })
            ?? running[id]?.acp.map({ $0 as AnyObject }) {
            stoppedRuns[id] = run
        }
        for (_, pending) in steerGates where pending.task == id { _ = pending.gate.cancel() }
        TraceRecorder.shared.record(.init(trace: id, kind: .cancel, source: "host"))
        if let delay = TimingFaults.shared.delay("host.cancel", task: id) { try? await Task.sleep(for: delay) }
        if let hold = TimingFaults.shared.hold("host.cancel.processed") { await hold(id) }
        let record = try await store.cancel(id)
        if record.kind == .conversation { withRunning(id) { $0.partialResult = nil }; notifyChanged() }
        withRunning(id) { $0.activity = nil }
        guard record.status == .cancelling else { return record }
        if [.conversation, .workPlan].contains(record.kind) {
            if let pending = conversationApprovals[id] { settleConversationApproval(id, approvalID: pending.id, .failure(CancellationError())) }
            if record.kind == .workPlan { await cancelPlanCoding(id) }
            let execution = conversations[id]
            execution?.cancel()
            await execution?.value
            if record.kind == .workPlan { await cancelPlanCoding(id) }
            guard let current = await store.get(id), current.generation == record.generation,
                  current.status == .cancelling else { return await store.get(id) ?? record }
            _ = try await store.update(id, generation: record.generation, status: .cancelled, progress: record.kind == .workPlan ? "작업 묶음을 중단했어요. 완료한 결과는 남아 있습니다" : "대화 답변을 중단했어요")
            notifyChanged()
        } else if let fetching = researchFetches.removeValue(forKey: id) {
            fetching.cancel()
            _ = try await store.update(id, generation: record.generation, status: .cancelled, progress: "검색과 로컬 비교를 중단했어요")
        } else if record.kind == .research {
            _ = try await store.update(id, generation: record.generation, status: .cancelled, progress: "검색을 시작하기 전에 중단했어요")
        } else if [.readPage, .readChromeTab].contains(record.kind) {
            if let pending = conversationApprovals[id] { settleConversationApproval(id, approvalID: pending.id, .failure(CancellationError())) }
            reads[id]?.cancel()
            _ = try await store.update(id, generation: record.generation, status: .cancelled, progress: "페이지 읽기를 중단했어요")
        } else if record.kind == .calculate {
            _ = try await store.update(id, generation: record.generation, status: .cancelled, progress: "계산을 중단했어요")
        } else if record.kind == .mission {
            await missionAgents[id]?.cancel()
            _ = try await store.update(id, generation: record.generation, status: .cancelled, progress: "임무를 중단했어요",
                                       result: Self.missionStoppedResult)
            notifyChanged()
        } else if let session = running[id]?.chrome {
            await session.cancel()
        } else if record.kind == .claude {
            if let session = running[id]?.claude { await session.cancel() }
            else {
                _ = try await store.update(id, generation: record.generation, status: .cancelled, progress: "Claude Code를 시작하기 전에 중단했어요")
                finishInstructionWatch(id)
            }
        } else if record.kind == .acp {
            if let session = running[id]?.acp { await session.cancel() }
            else {
                _ = try await store.update(id, generation: record.generation, status: .cancelled, progress: "ACP 에이전트를 시작하기 전에 중단했어요")
                finishInstructionWatch(id)
            }
        } else if let session = running[id]?.codex { await session.cancel() }
        else {
            _ = try await store.update(id, generation: record.generation, status: preventedLaunch ? .cancelled : .unknown,
                                       progress: preventedLaunch ? "앱을 열기 전에 중단했어요" : "중단 요청을 기록했어요. 이미 실행된 동작은 되돌리지 않았습니다.")
            finishInstructionWatch(id)
        }
        if record.kind.isCodingAgent { await recordWorkReceiptAfterEnd(id) }
        if steerAfterWaiting.contains(id) { await deliverSteerAfter() }; await crossReviewAfter(id)
        return await store.get(id) ?? record
    }
    public func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        try await followUp(id, text: text, requestID: requestID, spoken: false)
    }
    public func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool) async throws -> TaskRecord {
        try await followUp(id, text: text, requestID: requestID, spoken: spoken, attachments: [])
    }
    public func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool, attachments: [PointingAttachment]) async throws -> TaskRecord {
        acknowledged(try await acceptFollowUp(id, text: text, requestID: requestID, spoken: spoken, attachments: attachments))
    }
    public func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool, attachments: [PointingAttachment],
                         turnEngine: ConversationEngine?) async throws -> TaskRecord {
        acknowledged(try await acceptFollowUp(id, text: text, requestID: requestID, spoken: spoken, attachments: attachments,
                                              turnEngine: turnEngine))
    }

    public func followUp(_ id: UUID, text: String, requestID: UUID, pick: ConversationTurnPick) async throws -> TaskRecord {
        acknowledged(try await acceptFollowUp(id, text: text, requestID: requestID, spoken: false, attachments: [], pick: pick))
    }

    static func namedTurnEngine(_ raw: String?, kind: TaskKind, prompt: String, attachments: [PointingAttachment]?) throws -> ConversationEngine? {
        guard let raw else { return nil }
        guard kind == .conversation, let engine = ConversationEngine(rawValue: raw), engine.answersNamedTurn else { throw DarvisError.invalidRequest }
        guard !SecretText.refusesCodingSend(prompt, paths: (attachments ?? []).map(\.path)) else {
            throw DarvisError.unsupported(SecretText.codingRefusal)
        }
        return engine
    }

    private func acceptFollowUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool, attachments: [PointingAttachment],
                                handover: Bool = false, turnEngine: ConversationEngine? = nil,
                                pick: ConversationTurnPick? = nil) async throws -> TaskRecord {
        let receivedAt = ContinuousClock.now
        try beginMigrationOperation(admission: !handover)
        defer { migrationOperations -= 1 }
        guard let previous = await store.get(id) else { throw DarvisError.missingTask }
        guard attachments.isEmpty || previous.kind == .conversation else { throw DarvisError.invalidRequest }
        let named = try Self.namedTurnEngine(turnEngine?.rawValue, kind: previous.kind, prompt: text, attachments: attachments)
        guard pick.map({ previous.kind == .conversation && $0.isValid }) ?? true else { throw DarvisError.invalidRequest }
        guard previous.kind != .claude else { throw DarvisError.unsupported("Claude Code 지시는 프롬프트 확인창에서 보내기") }
        guard previous.kind != .mission else { throw DarvisError.unsupported("임무는 새 임무로 맡기기") }
        if previous.kind == .conversation {
            guard previous.canFollowUp else { throw DarvisError.unsupported("대화 답 끝난 뒤 이어서 보내기") }
            try LocalConversation.validate(text)
            try validateAttachments(attachments)
            var request = TaskRequest(requestID: requestID, kind: .conversation, prompt: text, target: "Darvis", parentTaskID: id)
            request.botReference = previous.botReference
            if let context = previous.botContext, !text.hasPrefix(context) { request.botContext = context }
            if !attachments.isEmpty { request.attachments = attachments }
            let record = try await store.submit(request)
            notifyChanged()
            guard record.status == .queued, !submitted.contains(record.id) else { return record }
            submitted.insert(record.id)
            if spoken { spokenRequests.insert(record.requestID) }
            submittedAt[record.requestID] = receivedAt
            if let named { turnEngines[record.requestID] = named }
            if let pick { turnPicks[record.requestID] = pick }
            conversations[record.id] = scheduleExecution(record)
            return record
        }
        if previous.kind == .research {
            guard previous.canFollowUp, let report = previous.research else { throw DarvisError.unsupported("근거 확인한 답 완료 뒤 이어서 묻기") }
            _ = try ResearchCommand.followUpText(text)
            let action = try ResearchOpenCommand.parse(text, report: report)
            var request = TaskRequest(requestID: requestID, kind: action == nil ? .research : .browser,
                                      prompt: text, target: action?.browser.title ?? "공개 웹", parentTaskID: id, browserAction: action)
            request.botReference = previous.botReference
            let record = try await store.submit(request)
            guard record.status == .queued, !submitted.contains(record.id) else { return record }
            submitted.insert(record.id)
            if action != nil { launchGates[record.id] = AppLaunchGate() }
            scheduleExecution(record)
            return record
        }
        guard previous.canFollowUp else {
            let refusal = "Codex 작업 끝난 뒤 추가 지시 보내기"
            throw previous.status.isTerminal ? DarvisError.unsupported(refusal) : DarvisError.followUpRefused(refusal)
        }
        guard let thread = previous.threadID else { throw DarvisError.unsupported("Codex 작업 끝난 뒤 추가 지시 보내기") }
        try validateProject(previous.projectPath)
        var request = TaskRequest(requestID: requestID, kind: .codex, prompt: text, target: previous.target, projectPath: previous.projectPath, parentTaskID: id)
        request.botReference = previous.botReference
        request = try await withParentMode(request)
        try refuseCodingSecret(request)
        let record = try await store.submit(request)
        guard record.status == .queued, !submitted.contains(record.id) else { return record }
        submitted.insert(record.id)
        scheduleExecution(record, existingThread: thread)
        return record
    }
    public func answer(_ id: UUID, submission: CodexInputSubmission) async throws -> TaskRecord {
        try beginMigrationOperation(admission: false)
        defer { migrationOperations -= 1 }
        guard !submission.answers.values.contains(where: { SecretText.refusesCodingSend($0) }) else {
            throw DarvisError.unsupported(SecretText.codingRefusal)
        }
        guard let current = await store.get(id) else { throw DarvisError.missingTask }
        if let previous = current.inputHistory?.first(where: { $0.submission.requestID == submission.requestID }) {
            guard previous.submission == submission else { throw DarvisError.replayConflict }
            if previous.lapsed == true { throw DarvisError.approvalLapsed }
            return current
        }
        guard let session = running[id]?.codex, let inputGate = running[id]?.inputGate, inputGate.id == submission.inputID else {
            throw DarvisError.unsupported("이 질문 연결 끊김 · 작업 상태 확인")
        }
        guard try await store.claimAnswer(id, generation: current.generation, submission: submission) else {
            return await store.get(id) ?? current
        }
        do { try await session.answer(submission, gate: inputGate.gate) }
        catch DarvisError.approvalLapsed {
            do { try await store.markAnswerLapsed(id, requestID: submission.requestID) }
            catch { persistenceFaults[id] = "답변을 보내지 않았지만 기록을 갱신하지 못했어요." }
            dropGate(\.inputGate, for: id, ifStill: submission.inputID)
            throw DarvisError.approvalLapsed
        }
        catch {
            await session.cancel()
            throw error
        }
        do { try await store.markAnswerSent(id, requestID: submission.requestID) }
        catch { persistenceFaults[id] = "답변을 보냈지만 기록을 갱신하지 못했어요. 자동 재전송하지 않습니다."; throw error }
        dropGate(\.inputGate, for: id, ifStill: submission.inputID)
        return await store.get(id) ?? current
    }

    public nonisolated var acceptsWholeDraft: Bool { true }

    public static let wholeDraftOnly = "이 확인은 Mac 화면의 확인 카드에서만 허용할 수 있어요. 거절은 여기서도 돼요."

    public static let maskedOnMac = "폰에서 숨긴 내용이 있는 확인은 Mac에서만 허용할 수 있어요. 거절은 여기서도 돼요."

    public func decideApproval(_ id: UUID, submission: CodexApprovalSubmission) async throws -> TaskRecord {
        try beginMigrationOperation(admission: false)
        defer { migrationOperations -= 1 }
        guard let current = await store.get(id) else { throw DarvisError.missingTask }
        if let previous = current.approvalHistory?.first(where: { $0.submission.requestID == submission.requestID }) {
            guard previous.submission == submission else { throw DarvisError.replayConflict }
            if previous.lapsed == true { throw DarvisError.approvalLapsed }
            return current
        }
        guard running[id]?.codex != nil || running[id]?.claude != nil || running[id]?.chrome != nil || running[id]?.acp != nil
                || conversationApprovals[id] != nil,
              let gate = running[id]?.approvalGate, gate.id == submission.approvalID else {
            throw DarvisError.unsupported("이 실행 확인 연결 끊김")
        }
        if submission.decision != .decline, current.pendingApproval?.acceptsOnlyWholeDraft == true,
           submission.wholeDraft != true || submission.spoken == true {
            throw DarvisError.unsupported(Self.wholeDraftOnly)
        }
        if submission.decision != .decline, current.pendingApproval?.diffCut == true {
            throw DarvisError.unsupported(CodexFileChange.cutRefusal)
        }
        if submission.fromPairedDevice == true, submission.decision != .decline,
           current.pendingApproval.map(PhoneTaskFilter.approvalWasMasked) ?? true {
            throw DarvisError.unsupported(Self.maskedOnMac)
        }
        if submission.decision == .acceptForSession || submission.decision == .acceptAlways {
            let conversationStanding = current.kind == .conversation && submission.decision == .acceptForSession
                && current.pendingApproval.map(CallApproval.offersStanding) == true
            guard conversationStanding || (current.kind.isCodingAgent && current.pendingApproval?.offersStandingDecisions(conversation: false) == true)
            else { throw DarvisError.invalidRequest }
        }
        if submission.decision == .acceptAlways, let approval = current.pendingApproval, let project = current.projectPath, let rules,
           !(await rules.admits(approval, project: project)) {
            throw DarvisError.unsupported(ApprovalRules.fullRefusal)
        }
        guard try await store.claimApproval(id, generation: current.generation, submission: submission) else {
            return await store.get(id) ?? current
        }
        if let afterApprovalClaimed { await afterApprovalClaimed() }
        if let delay = TimingFaults.shared.delay("host.decide", task: id) { try? await Task.sleep(for: delay) }
        if current.kind == .conversation { notifyChanged() }
        var sendError: Error?
        do {
            if let session = running[id]?.claude {
                try await session.decideApproval(submission, gate: gate.gate)
                grantFileChanges(id, current: current, submission: submission, session: ObjectIdentifier(session),
                                 stillRunning: running[id]?.claude === session)
            }
            else if let session = running[id]?.chrome { try await session.decideApproval(submission, gate: gate.gate) }
            else if let session = running[id]?.acp { try await session.decideApproval(submission, gate: gate.gate) }
            else if let session = running[id]?.codex {
                try await session.decideApproval(submission, gate: gate.gate)
                grantFileChanges(id, current: current, submission: submission, session: ObjectIdentifier(session),
                                 stillRunning: running[id]?.codex === session)
            }
            else if [.conversation, .workPlan, .readChromeTab].contains(current.kind), current.pendingApproval?.id == submission.approvalID {
                let handedOff = handedOffDecisions.remove(HandedOffDecision(task: id, approval: submission.approvalID)) != nil
                let waiting = conversationApprovals[id]?.id == submission.approvalID
                if waiting || handedOff {
                    let delivered = waiting ? deliverConversationDecision(id, submission: submission) : true
                    if delivered {
                        noteConversationDecision(current, submission: submission)
                    } else { throw DarvisError.staleGeneration }
                } else { throw DarvisError.staleGeneration }
            }
            else { throw DarvisError.staleGeneration }
        }
        catch { sendError = error }
        if let sendError {
            let outcome = ApprovalDecide.sent(error: sendError)
            if outcome == .lapsed || outcome == .notSentStop {
                do { try await store.markApprovalLapsed(id, requestID: submission.requestID) }
                catch { persistenceFaults[id] = "결정을 보내지 않았지만 기록을 갱신하지 못했어요." }
                if current.kind == .conversation { notifyChanged() }
            }
            if outcome == .lapsed { dropGate(\.approvalGate, for: id, ifStill: submission.approvalID); throw DarvisError.approvalLapsed }
            await running[id]?.claude?.cancel(); await running[id]?.codex?.cancel(); await running[id]?.chrome?.cancel(); await running[id]?.acp?.cancel()
            throw sendError
        }
        var ruleNote: String?
        if submission.decision == .acceptAlways, let approval = current.pendingApproval,
           let project = current.projectPath, let rules {
            do { try await rules.add(approval, project: project) }
            catch { ruleNote = ApprovalRules.unsavedAfterAllow }
        }
        do { try await store.markApprovalSent(id, requestID: submission.requestID, note: ruleNote); if current.kind == .conversation { notifyChanged() } }
        catch { persistenceFaults[id] = "결정을 전달했지만 기록을 갱신하지 못했어요. 자동 재전송하지 않습니다." }
        dropGate(\.approvalGate, for: id, ifStill: submission.approvalID)
        return await store.get(id) ?? current
    }

    private func grantFileChanges(_ id: UUID, current: TaskRecord, submission: CodexApprovalSubmission, session: ObjectIdentifier,
                                  stillRunning: Bool) {
        guard submission.decision == .acceptForSession, current.kind.isCodingAgent, current.pendingApproval?.kind == .fileChange,
              stillRunning else { return }
        sessionFileGrants[id] = session
    }
    package func taskGrantCountForTesting() -> Int { sessionFileGrants.count }

    public func steer(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        try beginMigrationOperation(admission: true)
        defer { migrationOperations -= 1 }
        let text = try SteerNote.cleaned(text)
        guard !SecretText.refusesCodingSend(text) else { throw DarvisError.unsupported(SecretText.codingRefusal) }
        guard let current = await store.get(id) else { throw DarvisError.missingTask }
        if let previous = current.steerNotes?.first(where: { $0.id == requestID }) {
            guard previous.text == text, previous.afterDone != true else { throw DarvisError.replayConflict }
            return current
        }
        let codex = running[id]?.codex, claude = running[id]?.claude
        guard current.canSteer, codex != nil || claude != nil else {
            throw DarvisError.unsupported("한마디는 일하는 중인 Codex·Claude 작업에만")
        }
        let gate = AppLaunchGate(), entry = UUID()
        steerGates[entry] = (id, gate)
        defer { steerGates.removeValue(forKey: entry) }
        guard try await store.claimSteer(id, generation: current.generation, note: SteerNote(id: requestID, text: text)) else {
            return await store.get(id) ?? current
        }
        notifyChanged()
        var failure: String?, awaitsEcho = false
        do {
            if let codex { try await codex.steer(text, gate: gate) }
            else if let claude { try await claude.steer(text, noteID: requestID, gate: gate); awaitsEcho = true }
        } catch { failure = error.localizedDescription }
        if !awaitsEcho || failure != nil { try await store.finishSteer(id, noteID: requestID, failure: failure) }
        notifyChanged()
        if let failure { throw DarvisError.unsupported(failure) }
        return await store.get(id) ?? current
    }

    public func steerAfterDone(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        try beginMigrationOperation(admission: true)
        defer { migrationOperations -= 1 }
        let text = try SteerNote.cleaned(text)
        guard !SecretText.refusesCodingSend(text) else { throw DarvisError.unsupported(SecretText.codingRefusal) }
        guard let current = await store.get(id) else { throw DarvisError.missingTask }
        if try await store.claimSteerAfter(id, note: SteerNote(id: requestID, text: text, afterDone: true)) {
            steerAfterWaiting.insert(id)
            if current.kind == .acp { await holdACPNote(id) }
            notifyChanged()
        }
        return await store.get(id) ?? current
    }

    public func deliverSteerAfter() async {
        for id in steerAfterWaiting {
            guard let record = await store.get(id) else { steerAfterWaiting.remove(id); continue }
            guard record.status.isTerminal, steerAfterWaiting.contains(id) else { continue }
            steerAfterHandovers += 1
            defer { steerAfterHandovers -= 1 }
            steerAfterWaiting.remove(id)
            guard let note = record.steerNotes?.first(where: \.isWaiting) else { continue }
            do {
                guard record.status == .completed, record.kind != .acp else {
                    try await store.finishSteerAfter(id, noteID: note.id, followUp: nil, failure: SteerNote.afterDoneDropped)
                    notifyChanged(); continue
                }
                guard try await store.startSteerAfter(id, noteID: note.id) else { continue }
                var failure: String?, child: UUID?
                do {
                    child = acknowledged(try await acceptFollowUp(id, text: note.text, requestID: note.id, spoken: false,
                                                                  attachments: [], handover: true)).id
                }
                catch { failure = error.localizedDescription }
                try await store.finishSteerAfter(id, noteID: note.id, followUp: child, failure: failure)
                notifyChanged()
            } catch { persistenceFaults[id] = error.localizedDescription }
        }
    }

    public func recover(_ id: UUID) async throws -> TaskRecord {
        try beginMigrationOperation(admission: false)
        defer { migrationOperations -= 1 }
        if let check = recoveries[id] { return try await check.value }
        let check = Task {
            let checked = try await self.inspectRecord(id)
            await self.recordWorkReceiptAfterEnd(id)
            await self.crossReviewAfter(id)
            return await self.store.get(id) ?? checked
        }
        recoveries[id] = check
        defer { recoveries.removeValue(forKey: id) }
        return try await check.value
    }

    public func resumeWorkPlan(_ id: UUID, generation: Int) async throws -> TaskRecord {
        try beginMigrationOperation(admission: true)
        defer { migrationOperations -= 1 }
        guard generation >= 0, generation < Int.max - 1, let current = await store.get(id), current.kind == .workPlan else { throw DarvisError.invalidRequest }
        if current.generation == generation + 1 { return current }
        guard activeWorkPlanRequest == nil, conversations[id] == nil, persistenceFaults[id] == nil else {
            throw DarvisError.unsupported("이전 실행 끝난 뒤 이어가기 · 기록 저장 문제 확인")
        }
        activeWorkPlanRequest = current.requestID
        do {
            let record = try await store.resumeWorkPlan(id, generation: generation)
            guard record.status == .queued else { activeWorkPlanRequest = nil; return record }
            conversations[id] = scheduleExecution(record)
            notifyChanged()
            return record
        } catch { activeWorkPlanRequest = nil; throw error }
    }

    private func inspectRecord(_ id: UUID) async throws -> TaskRecord {
        guard let record = await store.get(id) else { throw DarvisError.missingTask }
        guard record.canCheckRecovery, let thread = record.threadID, let turn = record.turnID else {
            if record.recoveryCheckedAt != nil, record.status != .unknown { return record }
            throw DarvisError.unsupported("Codex 실행 번호 없음 · 상태 확인 실패 · 자동 재실행 없음")
        }
        guard running[id]?.codex == nil, persistenceFaults[id] == nil else {
            throw DarvisError.unsupported("기존 실행 종료·기록 저장 먼저 확인 필요")
        }
        try validateProject(record.projectPath)
        let inspector = CodexSession(executable: codexExecutable!, project: try await recordedCodingDirectory(record), prompt: "",
                                     logDirectory: logDirectory) { _ in }
        let outcome: CodexRecordedTurn
        do { outcome = try await inspector.readRecordedTurn(thread: thread, turn: turn) }
        catch { outcome = .unresolved("저장된 실행 기록을 읽지 못했어요. 새 작업은 실행하지 않았습니다.") }
        switch outcome {
        case .completed(let raw):
            let (text, outcome) = Self.readOutcome(raw, record: record)
            return try await store.recover(id, generation: record.generation, status: .completed,
                note: text.isEmpty ? "저장된 완료 기록을 확인했어요. 남아 있는 답변 글은 없어요." : "저장된 결과를 복원했어요", result: text, outcome: outcome)
        case .interrupted:
            return try await store.recover(id, generation: record.generation, status: .cancelled,
                note: "저장된 중단 기록을 확인했어요. 이어서 할 일을 새로 알려 주세요.")
        case .failed(let message):
            return try await store.recover(id, generation: record.generation, status: .failed,
                note: "저장된 실패 기록을 확인했어요. 기존 지시를 다시 실행하지 않았습니다.", error: message)
        case .unresolved(let note):
            return try await store.recover(id, generation: record.generation, status: .unknown, note: note, error: record.error)
        }
    }

    public static func bundleID(for target: String) -> String? {
        LaunchableApp.named(target)?.bundleID
    }
    package static func allowed(_ path: String, in projects: Set<String>) -> Bool {
        if projects.contains(path) { return true }
        let folder = URL(fileURLWithPath: path)
        let parent = folder.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix(CardWorktree.prefix), parent.lastPathComponent == ".worktrees",
              projects.contains(parent.deletingLastPathComponent().standardizedFileURL.path) else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    func validateProject(_ path: String?, kind: TaskKind = .codex) throws {
        guard let path, Self.allowed(URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path, in: allowedProjects) else {
            throw DarvisError.unsupported("허용 안 된 프로젝트 · Mac에서 폴더 먼저 고르기")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { throw DarvisError.unsupported("프로젝트 폴더 없음") }
        if kind != .acp { try requireExecutable(kind.agent) }
    }
    private func executable(_ agent: CodingAgent) -> URL? { agent == .claude ? claudeExecutable : codexExecutable }
    private func requireExecutable(_ agent: CodingAgent) throws {
        guard let executable = executable(agent), FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw DarvisError.unsupported("\(agent.title) 실행 파일 없음")
        }
    }
    private func validateAttachments(_ attachments: [PointingAttachment]?) throws {
        guard let attachments, !attachments.isEmpty else { return }
        try PointingAttachment.validate(attachments)
        let root = PointingStore.directory(base: logDirectory).resolvingSymlinksInPath().standardizedFileURL.path + "/"
        for attachment in attachments {
            let file = URL(fileURLWithPath: attachment.path)
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
            guard file.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root),
                  attributes?[.type] as? FileAttributeType == .typeRegular,
                  (attributes?[.size] as? NSNumber)?.intValue ?? .max <= 12_000_000 else {
                throw DarvisError.unsupported("가리킨 화면 그림 없음 · 다시 가리키고 말하기")
            }
        }
    }
    private func validateAgentRequest(_ request: TaskRequest) throws {
        guard request.agentConversation == true else { try validateProject(request.projectPath, kind: request.kind); return }
        guard request.projectPath == nil, request.appControl == nil else { throw DarvisError.invalidRequest }
        try requireExecutable(request.kind.agent)
    }
    func agentDirectory(_ record: TaskRecord) throws -> URL {
        if let session = record.externalAgentSession { return URL(fileURLWithPath: session.directory) }
        if record.agentConversation != true {
            guard let path = record.projectPath else { throw DarvisError.invalidRequest }
            return URL(fileURLWithPath: path)
        }
        let directory = logDirectory.appendingPathComponent("agent-conversations/\(record.kind.rawValue)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return directory
    }
    func agentPrompt(for record: TaskRecord) async throws -> String {
        let pictures = record.attachments ?? []
        guard record.agentConversation == true else {
            let prompt = teamPrompt(record.prompt, for: record)
            return pictures.isEmpty ? prompt : prompt + "\n\n" + AgentBrief.pictureLines(pictures, canRead: record.kind == .claude)
        }
        let words = record.codexPrompt?.original ?? record.prompt
        guard briefWriter != nil, AgentBrief.needsBrief(words: words, isFollowUp: record.parentTaskID != nil, attachments: pictures) else {
            return AgentBrief.fallback(record.prompt, attachments: pictures)
        }
        _ = try await store.update(record.id, generation: record.generation, status: .running, progress: "\(record.kind.agentTitle)에 보낼 지시서를 쓰고 있어요")
        withRunning(record.id) { $0.activity = "지시서 쓰는 중" }
        notifyChanged()
        let context = await briefContext(for: record)
        let written = await AgentBrief.write(words: words, request: record.prompt, agent: record.kind.agentTitle, context: context,
                                             attachments: pictures, writer: briefWriter)
        let writer = written.byModel ? (ModelPreferences.current.conversation == .claude ? "claude" : "gpt") : nil
        guard !SecretText.refusesCodingSend(written.text, paths: pictures.map(\.path)) else {
            throw DarvisError.unsupported(SecretText.codingRefusal)
        }
        _ = try await store.setBrief(record.id, generation: record.generation, brief: .init(text: written.text, original: words, writer: writer),
                                     progress: "\(record.kind.agentTitle)에 지시서를 보냈어요")
        withRunning(record.id) { $0.activity = nil }
        notifyChanged()
        try Task.checkCancellation()
        return written.text
    }

    private func briefContext(for record: TaskRecord) async -> AgentBrief.Context {
        var turns: [ConversationMessage] = [], next = record.parentTaskID, seen: Set<UUID> = [record.id]
        while let id = next, turns.count < 6, seen.insert(id).inserted, let parent = await store.get(id),
              parent.botReference == record.botReference {
            if let answer = parent.result, !answer.isEmpty { turns.insert(.init(role: .assistant, text: String(answer.prefix(1_200))), at: 0) }
            turns.insert(.init(role: .user, text: parent.codexPrompt?.original ?? parent.prompt), at: 0)
            next = parent.parentTaskID
        }
        if record.parentTaskID == nil, let recent = await store.all().last(where: {
            $0.botReference == record.botReference && $0.kind == .conversation && $0.status == .completed
                && $0.updatedAt > Date().addingTimeInterval(-600) && $0.result != nil // pattern-ok:
        }) {
            turns = [.init(role: .user, text: recent.prompt), .init(role: .assistant, text: String((recent.result ?? "").prefix(1_200)))]
        }
        let screen = await screenContext?()
        return .init(turns: turns, frontmost: screen?.frontmost, chromeURL: screen?.chromeURL)
    }
}
