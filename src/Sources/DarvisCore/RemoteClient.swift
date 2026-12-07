import Foundation

public struct HostInfo: Codable, Sendable {
    public var supportsTaskSnapshot: Bool?
    public var supportsTaskDelta: Bool?
    public var supportsBotReference: Bool?
    public var name: String
    public var projectPath: String?
    public var supportsConversation: Bool?
    public var supportsMission: Bool?
    public var supportsWorkPlan: Bool?
    public var supportsAddressee: Bool?
    public var supportsSteer: Bool?
    public var supportsSteerAfterDone: Bool?
    public var supportsContinueRun: Bool?
    public var supportsAutoContinue: Bool?
    public var wakeMAC: String?
    public var supportsThoughts: Bool?
    public var supportsPages: Bool?
    public var supportsUsage: Bool?
    public var supportsAgentInbox: Bool?
    public var supportsTurnEngine: Bool?
    public var supportsConversationPick: Bool?
    public var supportsAgentPush: Bool?
    public var supportsMissionWindow: Bool?
    public var supportsTaskActivity: Bool?
    public var supportsTodayEvents: Bool?
    public var supportsTaskDetail: Bool?
    public var supportsPRCards: Bool?
    public var supportsMacStatus: Bool?
    public var supportsDecisionPush: Bool?
    public var supportsCourier: Bool?
    public init(name: String, projectPath: String?, supportsConversation: Bool? = nil, supportsMission: Bool? = nil, supportsWorkPlan: Bool? = nil,
                supportsAddressee: Bool? = nil, wakeMAC: String? = nil,
                supportsBotReference: Bool? = nil, supportsTaskSnapshot: Bool? = nil, supportsTaskDelta: Bool? = nil) {
        self.supportsTaskSnapshot = supportsTaskSnapshot
        self.supportsTaskDelta = supportsTaskDelta
        self.supportsBotReference = supportsBotReference
        self.name = name; self.projectPath = projectPath; self.supportsConversation = supportsConversation
        self.supportsMission = supportsMission
        self.supportsWorkPlan = supportsWorkPlan
        self.supportsAddressee = supportsAddressee
        self.wakeMAC = wakeMAC
    }
}

public enum HostCall: Codable, Sendable {
    case taskSnapshot(cursor: UUID?)
    case taskDelta(sinceRevision: UInt64?)
    case prepareWorkPlan(String)
    case resumeWorkPlan(taskID: UUID, generation: Int)
    case listIncludingWorkPlans(offset: Int)
    case prepareCodexPrompt(text: String, projectPath: String, parentTaskID: UUID?, requestID: UUID)
    case cancelCodexPrompt(UUID)
    case submitCodex(TaskRequest)
    case openCodexThread(UUID)
    case info
    case list(offset: Int)
    case listIncludingConversations(offset: Int)
    case listIncludingMissions(offset: Int)
    case submit(TaskRequest)
    case cancel(UUID)
    case followUp(taskID: UUID, text: String, requestID: UUID)
    case followUpTurn(taskID: UUID, text: String, requestID: UUID, engine: String)
    case followUpPick(taskID: UUID, text: String, requestID: UUID, pick: ConversationTurnPick)
    case answer(taskID: UUID, submission: CodexInputSubmission)
    case recover(UUID)
    case decideApproval(taskID: UUID, submission: CodexApprovalSubmission)
    case steer(taskID: UUID, text: String, requestID: UUID)
    case steerAfterDone(taskID: UUID, text: String, requestID: UUID)
    case continueRun(taskID: UUID, answer: String?, requestID: UUID)
    case cancelAutoContinue(taskID: UUID, requestID: UUID)
    case speechStart(text: String, requestID: UUID)
    case speechRead(requestID: UUID, offset: Int)
    case speechCancel(UUID)
    case addresseeJudge(line: String, context: AddresseeContext)
    case addresseeWarm
    case thoughtList(offset: Int)
    case thoughtRead(id: UUID, name: String, offset: Int)
    case pageList
    case pageRead(id: String)
    case usage
    case agentInbox
    case decideAgentPermission(id: String, digest: String, allow: Bool)
    case answerAgentAsk(id: String, digest: String, allow: Bool, answer: String?)
    case agentPushRegister(token: Data, environment: String)
    case agentPushUnregister(token: Data)
    case missionShot(taskID: UUID)
    case missionFront(taskID: UUID)
    case missionResume(taskID: UUID)
    case taskActivityRegister(token: Data, activity: String, taskID: UUID, environment: String, shown: TaskActivity.State)
    case todayEvents(from: Date, to: Date)
    case taskDetail(taskID: UUID)
    case mergePR(taskID: UUID, repo: String, number: Int, headSHA: String)
    case rerunCI(taskID: UUID, repo: String, number: Int, headSHA: String)
    case macStatus
    case decisionPushRegister(token: Data, environment: String)
    case decisionPushUnregister(token: Data)
    case decisionAway
    case setDecisionAway(Bool)
    case courierAsks
    case courierAnswer(id: String, answer: Data)
}

public enum HostReply: Codable, Sendable {
    case taskSnapshot(TaskSnapshotPage)
    case taskDelta(TaskDeltaReply)
    case workPlan(WorkPlan)
    case codexPrompt(CodexPromptDraft?)
    case acknowledged
    case info(HostInfo)
    case tasks([TaskRecord], nextOffset: Int?)
    case task(TaskRecord)
    case failure(String)
    case speech(pcm: Data, done: Bool)
    case addressee(AddresseeVerdict)
    case thoughts([ThoughtSummary], nextOffset: Int?)
    case thoughtPart(ThoughtPart)
    case pages([LivePageSummary])
    case page(LivePage)
    case usage(PlanUsageSnapshot)
    case agentInbox(AgentInbox.PhoneView)
    case missionShot(MissionShot)
    case todayEvents(TodayEvents)
    case taskDetail(TaskDetail)
    case prMerge(TaskMergeOutcome)
    case ciRerun(TaskCIRerunOutcome)
    case macStatus(MacStatus)
    case decisionAway(Bool)
    case courierAsks([CourierPhone.Item])
}

public struct RemoteClient: DarvisClient, MacStatusSource {
    public func resumeWorkPlan(_ id: UUID, generation: Int) async throws -> TaskRecord {
        try await task(.resumeWorkPlan(taskID: id, generation: generation))
    }
    public func prepareWorkPlan(_ goal: String) async throws -> WorkPlan {
        guard try await cachedInfo().supportsWorkPlan == true else { throw DarvisError.unsupported("연결한 Mac은 작업 묶음 미지원") }
        guard case .workPlan(let plan) = try await call(.prepareWorkPlan(goal)) else { throw DarvisError.invalidRequest }
        try plan.validate()
        return plan
    }
    public let endpoint: PairingEndpoint
    private let transport: (@Sendable (Data, PairingEndpoint) async throws -> Data)?
    public init(endpoint: PairingEndpoint, transport: (@Sendable (Data, PairingEndpoint) async throws -> Data)? = nil) {
        self.endpoint = endpoint
        self.transport = transport
    }
    public func prepareCodexPrompt(_ text: String, projectPath: String, parentTaskID: UUID?, requestID: UUID) async throws -> CodexPromptDraft? {
        guard case .codexPrompt(let draft) = try await call(.prepareCodexPrompt(text: text, projectPath: projectPath, parentTaskID: parentTaskID, requestID: requestID)) else { throw DarvisError.invalidRequest }
        try draft?.validate()
        return draft
    }
    public func cancelCodexPrompt(_ requestID: UUID) async throws {
        guard case .acknowledged = try await call(.cancelCodexPrompt(requestID)) else { throw DarvisError.invalidRequest }
    }
    public func submitCodex(_ request: TaskRequest) async throws -> TaskRecord {
        try await requireBotReference(request)
        return try await task(.submitCodex(request))
    }
    public func openCodexThread(_ id: UUID) async throws -> TaskRecord { try await task(.openCodexThread(id)) }
    public func info() async throws -> HostInfo {
        guard transport == nil else {
            guard case .info(let info) = try await call(.info) else { throw DarvisError.invalidRequest }
            return info
        }
        return try await HostInfoCache.shared.fetchFresh(endpoint: endpoint) {
            guard case .info(let info) = try await self.call(.info) else { throw DarvisError.invalidRequest }
            return info
        }
    }
    func cachedInfo() async throws -> HostInfo {
        guard transport == nil else { return try await info() }
        return try await HostInfoCache.shared.get(endpoint: endpoint) {
            guard case .info(let info) = try await self.call(.info) else { throw DarvisError.invalidRequest }
            return info
        }
    }
    public static func invalidateCachedInfo(for endpoint: PairingEndpoint) {
        Task { await HostInfoCache.shared.invalidate(endpoint: endpoint) }
    }
    public func hostInfo() async throws -> HostInfo? { try await info() }
    public func recover(_ id: UUID) async throws -> TaskRecord { try await task(.recover(id)) }
    public func decideApproval(_ id: UUID, submission: CodexApprovalSubmission) async throws -> TaskRecord {
        try await task(.decideApproval(taskID: id, submission: submission))
    }
    public func listTasks() async throws -> [TaskRecord] {
        let host = try await cachedInfo()
        if host.supportsTaskSnapshot == true { return try await snapshotTasks() }
        return try await listTasksLegacy(host: host)
    }
    func listTasksLegacy(host: HostInfo) async throws -> [TaskRecord] {
        let includesConversations = host.supportsConversation == true, includesMissions = host.supportsMission == true
        return try await allPages(cap: 2000) { offset in
            let request: HostCall = host.supportsWorkPlan == true ? .listIncludingWorkPlans(offset: offset) : includesMissions ? .listIncludingMissions(offset: offset)
                : includesConversations ? .listIncludingConversations(offset: offset) : .list(offset: offset)
            guard case .tasks(let page, let next) = try await call(request) else { throw DarvisError.invalidRequest }
            return (page, next)
        }
    }
    public func submit(_ request: TaskRequest) async throws -> TaskRecord {
        let host: HostInfo?
        if request.botReference != nil || request.turnEngine != nil || [.workPlan, .conversation, .mission].contains(request.kind) {
            host = try await cachedInfo()
        } else { host = nil }
        if request.botReference != nil, host?.supportsBotReference != true {
            throw DarvisError.unsupported("연결한 Mac Darvis는 담당 지정 미지원 · Mac Darvis 업데이트 필요")
        }
        if request.kind == .workPlan, host?.supportsWorkPlan != true { throw DarvisError.unsupported("연결한 Mac은 작업 묶음 미지원") }
        if request.kind == .conversation, host?.supportsConversation != true {
            throw DarvisError.unsupported("연결한 Mac Darvis는 대화 미지원 · Mac Darvis 업데이트 필요")
        }
        if request.turnEngine != nil, host?.supportsTurnEngine != true { throw DarvisError.unsupported(ConversationEngine.namedTurnUnsupported) }
        if request.kind == .mission, host?.supportsMission != true {
            throw DarvisError.unsupported("연결한 Mac Darvis는 임무 미지원 · Mac Darvis 업데이트 필요")
        }
        return try await task(.submit(request))
    }
    public func cancel(_ id: UUID) async throws -> TaskRecord { try await task(.cancel(id)) }
    public func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        try await task(.followUp(taskID: id, text: text, requestID: requestID))
    }
    public func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool, attachments: [PointingAttachment],
                         turnEngine: ConversationEngine?) async throws -> TaskRecord {
        guard let turnEngine else { return try await followUp(id, text: text, requestID: requestID, spoken: spoken, attachments: attachments) }
        guard attachments.isEmpty else { throw DarvisError.unsupported("이 연결은 가리킨 화면 미지원 · 그림 빼고 보내기") }
        guard try await cachedInfo().supportsTurnEngine == true else { throw DarvisError.unsupported(ConversationEngine.namedTurnUnsupported) }
        return try await task(.followUpTurn(taskID: id, text: text, requestID: requestID, engine: turnEngine.rawValue))
    }
    public func followUp(_ id: UUID, text: String, requestID: UUID, pick: ConversationTurnPick) async throws -> TaskRecord {
        guard try await cachedInfo().supportsConversationPick == true else { return try await followUp(id, text: text, requestID: requestID) }
        return try await task(.followUpPick(taskID: id, text: text, requestID: requestID, pick: pick))
    }
    public func answer(_ id: UUID, submission: CodexInputSubmission) async throws -> TaskRecord {
        try await task(.answer(taskID: id, submission: submission))
    }
    public func steer(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        guard try await cachedInfo().supportsSteer == true else { throw DarvisError.unsupported(SteerNote.unsupported) }
        return try await task(.steer(taskID: id, text: text, requestID: requestID))
    }
    public func steerAfterDone(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        guard try await cachedInfo().supportsSteerAfterDone == true else { throw DarvisError.unsupported(SteerNote.afterDoneUnsupported) }
        return try await task(.steerAfterDone(taskID: id, text: text, requestID: requestID))
    }
    public func continueRun(_ id: UUID, answer: String?, requestID: UUID) async throws -> TaskRecord {
        guard try await cachedInfo().supportsContinueRun == true else { throw DarvisError.unsupported(ContinueRun.unsupported) }
        return try await task(.continueRun(taskID: id, answer: answer, requestID: requestID))
    }
    public func cancelAutoContinue(_ id: UUID, requestID: UUID) async throws -> TaskRecord {
        guard try await cachedInfo().supportsAutoContinue == true else { throw DarvisError.unsupported(AutoContinue.unsupported) }
        return try await task(.cancelAutoContinue(taskID: id, requestID: requestID))
    }
    public func speechStart(_ text: String, requestID: UUID) async throws {
        guard case .acknowledged = try await call(.speechStart(text: text, requestID: requestID)) else { throw DarvisError.invalidRequest }
    }
    public func speechRead(_ requestID: UUID, offset: Int) async throws -> (pcm: Data, done: Bool) {
        guard case .speech(let pcm, let done) = try await call(.speechRead(requestID: requestID, offset: offset)),
              pcm.count % 2 == 0 else { throw DarvisError.invalidRequest }
        return (pcm, done)
    }
    public func speechCancel(_ requestID: UUID) async throws {
        guard case .acknowledged = try await call(.speechCancel(requestID)) else { throw DarvisError.invalidRequest }
    }
    public func addresseeJudge(_ line: String, context: AddresseeContext) async throws -> AddresseeVerdict {
        guard case .addressee(let verdict) = try await call(.addresseeJudge(line: line, context: context)) else { throw DarvisError.invalidRequest }
        return verdict
    }
    public func addresseeWarm() async throws {
        guard case .acknowledged = try await call(.addresseeWarm) else { throw DarvisError.invalidRequest }
    }
    public static let thoughtsUnsupported = "Mac의 Darvis를 갱신해 주세요. 이 Mac은 생각 녹음을 폰에 보여 주지 않아요."
    public func thoughtSupport() async throws -> Bool { try await info().supportsThoughts == true }
    public func thoughtList() async throws -> [ThoughtSummary] {
        guard try await thoughtSupport() else { throw DarvisError.unsupported(Self.thoughtsUnsupported) }
        return try await allPages(cap: 20_000) { offset in
            guard case .thoughts(let page, let next) = try await call(.thoughtList(offset: offset)) else { throw DarvisError.invalidRequest }
            return (page, next)
        }
    }
    public func thoughtRead(id: UUID, name: String, offset: Int) async throws -> ThoughtPart {
        guard case .thoughtPart(let part) = try await call(.thoughtRead(id: id, name: name, offset: offset)),
              part.offset == offset, part.total >= 0, offset + part.data.count <= part.total,
              !part.data.isEmpty || offset == part.total else { throw DarvisError.invalidRequest }
        return part
    }
    public static let pagesUnsupported = "Mac의 Darvis를 갱신해 주세요. 이 Mac은 페이지를 폰에 보여 주지 않아요."
    public func pageSupport() async throws -> Bool { try await info().supportsPages == true }
    public func pageList() async throws -> [LivePageSummary] {
        guard try await pageSupport() else { throw DarvisError.unsupported(Self.pagesUnsupported) }
        guard case .pages(let list) = try await call(.pageList), list.count <= LivePage.maxPages else { throw DarvisError.invalidRequest }
        return list
    }
    public func usage() async throws -> PlanUsageSnapshot? {
        guard try await cachedInfo().supportsUsage == true else { return nil }
        guard case .usage(let snapshot) = try await call(.usage), snapshot.readings.count <= UsageAgent.allCases.count,
              snapshot.readings.allSatisfy({ $0.windows.count <= 16 && $0.windows.allSatisfy { (0...1_000).contains($0.usedPercent) } })
        else { throw DarvisError.invalidRequest }
        return snapshot
    }
    public func macStatus() async throws -> MacStatus? {
        guard try await cachedInfo().supportsMacStatus == true else { return nil }
        guard case .macStatus(let status) = try await call(.macStatus), status.isValid else { throw DarvisError.invalidRequest }
        return status
    }
    public func agentInbox() async throws -> AgentInbox.PhoneView? {
        let host = try await cachedInfo()
        guard host.supportsAgentInbox == true else { return nil }
        do {
            guard case .agentInbox(let view) = try await call(.agentInbox), view.waiting.count <= AgentInbox.PhoneView.maxWaiting,
                  view.asks.count <= AgentInbox.PhoneView.maxAsks else { throw DarvisError.invalidRequest }
            return view
        } catch let error as DarvisError {
            if case .transport("에이전트 세션 꺼짐") = error {
                if transport == nil { await HostInfoCache.shared.invalidate(endpoint: endpoint) }
                return nil
            }
            throw error
        }
    }
    public func courierAsks() async throws -> [CourierPhone.Item]? {
        guard let reply = try? await call(.courierAsks), case .courierAsks(let items) = reply else { return nil }
        guard items.count <= CourierPhone.Item.maxItems else { throw DarvisError.invalidRequest }
        return items
    }
    public func courierAnswer(id: String, answer: Data) async throws {
        guard try await cachedInfo().supportsCourier == true else { throw DarvisError.unsupported("Mac Darvis 업데이트 필요") }
        guard case .acknowledged = try await call(.courierAnswer(id: id, answer: answer)) else { throw DarvisError.invalidRequest }
    }
    public func todayEvents(from: Date, to: Date) async throws -> TodayEvents? {
        guard try await cachedInfo().supportsTodayEvents == true else { return nil }
        guard case .todayEvents(let reply) = try await call(.todayEvents(from: from, to: to)),
              reply.events.count <= TodayEvents.maxEvents, reply.available || reply.events.isEmpty else { throw DarvisError.invalidRequest }
        return reply
    }
    public func decideAgentPermission(_ ask: AgentInbox.Ask, allow: Bool) async throws {
        try await decideAgentPermission(id: ask.id, digest: ask.digest, allow: allow)
    }
    public func decideAgentPermission(id: String, digest: String, allow: Bool) async throws {
        guard case .acknowledged = try await call(.decideAgentPermission(id: id, digest: digest, allow: allow)) else {
            throw DarvisError.invalidRequest
        }
    }
    public func answerAgentAsk(_ ask: AgentInbox.Ask, allow: Bool, answer: String?) async throws {
        guard case .acknowledged = try await call(.answerAgentAsk(id: ask.id, digest: ask.digest, allow: allow, answer: answer)) else {
            throw DarvisError.invalidRequest
        }
    }
    public func agentPushSupport() async throws -> Bool {
        let host = try await info()
        return host.supportsAgentInbox == true && host.supportsAgentPush == true
    }
    public func agentPushRegister(_ token: Data, environment: String) async throws {
        guard case .acknowledged = try await call(.agentPushRegister(token: token, environment: environment)) else {
            throw DarvisError.invalidRequest
        }
    }
    public func agentPushUnregister(_ token: Data) async throws {
        guard case .acknowledged = try await call(.agentPushUnregister(token: token)) else { throw DarvisError.invalidRequest }
    }
    public func missionWindowSupport() async throws -> Bool { try await info().supportsMissionWindow == true }
    public func missionShot(_ id: UUID) async throws -> MissionShot {
        guard case .missionShot(let shot) = try await call(.missionShot(taskID: id)), shot.taskID == id,
              shot.jpeg.count <= MissionShot.maximumJPEGBytes else { throw DarvisError.invalidRequest }
        return shot
    }
    public func missionFront(_ id: UUID) async throws {
        guard case .acknowledged = try await call(.missionFront(taskID: id)) else { throw DarvisError.invalidRequest }
    }
    public func missionResume(_ id: UUID) async throws {
        guard case .acknowledged = try await call(.missionResume(taskID: id)) else { throw DarvisError.invalidRequest }
    }
    public func taskActivitySupport() async throws -> Bool { try await info().supportsTaskActivity == true }
    public func taskActivityRegister(_ token: Data, activity: String, taskID: UUID, environment: String,
                                     shown: TaskActivity.State) async throws {
        let call = HostCall.taskActivityRegister(token: token, activity: activity, taskID: taskID, environment: environment, shown: shown)
        guard case .acknowledged = try await self.call(call) else { throw DarvisError.invalidRequest }
    }
    public func taskDetailSupport() async throws -> Bool { try await info().supportsTaskDetail == true }
    public func decisionPushSupport() async throws -> Bool { try await info().supportsDecisionPush == true }
    public func decisionPushRegister(_ token: Data, environment: String) async throws {
        guard case .acknowledged = try await call(.decisionPushRegister(token: token, environment: environment)) else {
            throw DarvisError.invalidRequest
        }
    }
    public func decisionPushUnregister(_ token: Data) async throws {
        guard case .acknowledged = try await call(.decisionPushUnregister(token: token)) else { throw DarvisError.invalidRequest }
    }
    public func decisionAway() async throws -> Bool? {
        guard try await decisionPushSupport() else { return nil }
        guard case .decisionAway(let on) = try await call(.decisionAway) else { throw DarvisError.invalidRequest }
        return on
    }
    public func setDecisionAway(_ on: Bool) async throws -> Bool {
        guard case .decisionAway(let now) = try await call(.setDecisionAway(on)) else { throw DarvisError.invalidRequest }
        return now
    }
    public func taskDetail(_ id: UUID) async throws -> TaskDetail {
        guard case .taskDetail(let detail) = try await call(.taskDetail(taskID: id)), detail.taskID == id,
              detail.prs.count <= TaskDetail.maxPRs, detail.prs.allSatisfy({ $0.files.count <= 100 }),
              detail.prs.allSatisfy({ ($0.lanes ?? []).count <= TaskCILane.letters.count
                  && ($0.lanes ?? []).allSatisfy { $0.modes.count <= TaskCILane.maxModes } }) else { throw DarvisError.invalidRequest }
        return detail
    }
    public func mergePR(taskID: UUID, repo: String, number: Int, headSHA: String) async throws -> TaskMergeOutcome {
        guard case .prMerge(let outcome) = try await call(.mergePR(taskID: taskID, repo: repo, number: number, headSHA: headSHA)) else {
            throw DarvisError.invalidRequest
        }
        return outcome
    }
    public func rerunCI(taskID: UUID, repo: String, number: Int, headSHA: String) async throws -> TaskCIRerunOutcome {
        guard case .ciRerun(let outcome) = try await call(.rerunCI(taskID: taskID, repo: repo, number: number, headSHA: headSHA)) else {
            throw DarvisError.invalidRequest
        }
        return outcome
    }
    public func pageRead(id: String) async throws -> LivePage {
        guard case .page(let page) = try await call(.pageRead(id: id)), page.id == id else { throw DarvisError.invalidRequest }
        return page
    }
    private func allPages<Item>(cap: Int, _ fetch: (Int) async throws -> (page: [Item], next: Int?)) async throws -> [Item] {
        var result: [Item] = []
        var offset = 0
        repeat {
            let (page, next) = try await fetch(offset)
            result += page
            guard result.count <= cap else { throw DarvisError.invalidRequest }
            guard let next else { return result }
            guard next == result.count, next > offset else { throw DarvisError.invalidRequest }
            offset = next
        } while !Task.isCancelled
        throw CancellationError()
    }
    private func task(_ call: HostCall) async throws -> TaskRecord {
        guard case .task(let record) = try await self.call(call) else { throw DarvisError.invalidRequest }
        return record
    }
    private func requireBotReference(_ request: TaskRequest) async throws {
        if request.botReference != nil, try await cachedInfo().supportsBotReference != true {
            throw DarvisError.unsupported("연결한 Mac Darvis는 담당 지정 미지원 · Mac Darvis 업데이트 필요")
        }
    }
    func call(_ call: HostCall) async throws -> HostReply {
        let payload = try JSONEncoder().encode(call)
        let bytes: Data
        do {
            if let transport { bytes = try await transport(payload, endpoint) }
            else { bytes = try await PairedTransport.request(payload, endpoint: endpoint) }
        } catch {
            if transport == nil { await HostInfoCache.shared.invalidate(endpoint: endpoint) }
            throw error
        }
        let reply = try JSONDecoder().decode(HostReply.self, from: bytes)
        if case .failure(let message) = reply { throw DarvisError.transport(message) }
        return reply
    }
}

private actor HostInfoCache {
    static let shared = HostInfoCache()
    private static let ttl: Duration = .seconds(30)

    private struct Key: Hashable {
        let host: String
        let port: UInt16
        let identity: UUID
        let secret: Data
        init(_ endpoint: PairingEndpoint) {
            host = endpoint.host; port = endpoint.port; identity = endpoint.identity; secret = endpoint.secret
        }
    }

    private struct Entry {
        let info: HostInfo
        let expires: ContinuousClock.Instant
    }

    private var entries: [Key: Entry] = [:]
    private var inFlight: [Key: Task<HostInfo, Error>] = [:]

    func get(endpoint: PairingEndpoint, fetch: @escaping @Sendable () async throws -> HostInfo) async throws -> HostInfo {
        let key = Key(endpoint)
        let now = ContinuousClock.now
        if let entry = entries[key], entry.expires > now {
            return entry.info
        }
        return try await fetchCoalesced(key: key, fetch: fetch)
    }

    func fetchFresh(endpoint: PairingEndpoint, fetch: @escaping @Sendable () async throws -> HostInfo) async throws -> HostInfo {
        let key = Key(endpoint)
        entries[key] = nil
        return try await fetchCoalesced(key: key, fetch: fetch)
    }

    func invalidate(endpoint: PairingEndpoint) {
        let key = Key(endpoint)
        entries[key] = nil
    }

    private func fetchCoalesced(key: Key, fetch: @escaping @Sendable () async throws -> HostInfo) async throws -> HostInfo {
        if let running = inFlight[key] {
            return try await running.value
        }
        let task = Task<HostInfo, Error> { try await fetch() }
        inFlight[key] = task
        do {
            let info = try await task.value
            if inFlight[key] == task { inFlight[key] = nil }
            entries[key] = Entry(info: info, expires: ContinuousClock.now.advanced(by: Self.ttl))
            return info
        } catch {
            if inFlight[key] == task { inFlight[key] = nil }
            entries[key] = nil
            throw error
        }
    }
}
