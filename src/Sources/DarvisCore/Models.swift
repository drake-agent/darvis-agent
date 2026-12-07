import Foundation

public enum TaskKind: String, Codable, Sendable {
    case launchApp, appControl, calculate, browser, readPage, readChromeTab, research, codex, claude, conversation, mission, workPlan
    case acp
}
public enum MessageRole: String, Codable, Sendable { case user, assistant, system }

public struct ConversationMessage: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID
    public var role: MessageRole
    public var text: String
    public var createdAt: Date
    public init(id: UUID = UUID(), role: MessageRole, text: String, createdAt: Date = Date()) {
        self.id = id; self.role = role; self.text = text; self.createdAt = createdAt
    }
}

public struct AnswerSource: Codable, Sendable, Equatable {
    public var model: String
    public var requested: String?
    public var handled: Bool?
    public init(model: String, requested: String?, handled: Bool? = nil) { self.model = model; self.requested = requested; self.handled = handled }

    public var isStandIn: Bool { model != "darvis" && requested != nil && requested != model }

    public static func title(_ model: String) -> String {
        switch model {
        case "gpt": "GPT"
        case "claude": "Claude"
        case "antigravity", "neon": "Antigravity"
        case "local": "로컬 모델"
        case "chatgpt": "ChatGPT"
        case "grok": "Grok"
        default: "Darvis"
        }
    }

    public var label: String {
        let subject = Self.title(model) + (["local", "grok"].contains(model) ? "이" : "가")
        if isStandIn, let requested { return "\(Self.title(requested)) 응답 실패 · \(subject) 대신 답함" }
        if model == "darvis" { return handled == true ? "Darvis가 바로 처리" : "Darvis가 바로 답함" }
        return "\(subject) 답함"
    }

    public var billsAPIKey: Bool { ["chatgpt", "grok"].contains(model) }
}

public struct BotReference: Codable, Equatable, Sendable {
    public var namespace: UUID
    public var botID: UUID
    public init(namespace: UUID, botID: UUID) {
        self.namespace = namespace
        self.botID = botID
    }
}

public struct TaskRecord: Identifiable, Codable, Sendable, Equatable {
    public var botReference: BotReference?
    public var botContext: String?
    public var resumable: Bool?
    public var id: UUID
    public var requestID: UUID
    public var kind: TaskKind
    public var title: String
    public var prompt: String
    public var target: String
    public var projectPath: String?
    public var status: TaskStatus
    public var messages: [ConversationMessage]
    public var progress: String
    public var result: String?
    public var error: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var generation: Int
    public var threadID: String?
    public var turnID: String?
    public var parentTaskID: UUID?
    public var browserAction: BrowserAction?
    public var appControl: AppControlCommand?
    public var pageURL: URL?
    public var page: WebPageContent?
    public var research: ResearchResult?
    public var pendingInput: CodexInputRequest?
    public var inputHistory: [CodexInputExchange]?
    public var recoveryCheckedAt: Date?
    public var pendingApproval: CodexApprovalRequest?
    public var approvalHistory: [CodexApprovalExchange]?
    public var codexPrompt: CodexPromptDraft?
    public var codexSummary: CodexSummary?
    public var mission: MissionState?
    public var workPlan: WorkPlanState?
    public var agentConversation: Bool?
    public var agentMode: AgentMode?
    public var externalAgentSession: AgentSession?
    public var forkedFrom: String?
    public var answeredBy: AnswerSource?
    public var activity: String?
    public var steps: [AgentStep]?
    public var stepSummary: AgentStepSummary?
    public var agentPlan: [AgentPlanItem]?
    public var narration: String?
    public var attachments: [PointingAttachment]?
    public var brief: AgentBriefRecord?
    public var conversationSteps: [ConversationStep]?
    public var conversationPlan: ConversationPlan?
    public var steerNotes: [SteerNote]?
    public var provider: ProviderRun?
    public var keepGoing: KeepGoingMark?
    public var agentOutcome: AgentOutcome?
    public var reviewOf: UUID?
    public var reviewDiffHash: String?
    public var crossReview: CrossReviewState?
    public var buildStart: BuildStart?
    public var teamRun: TeamRunState?
    public var teamOf: TeamRunLink?
    public var restorePoint: RestorePoint?
    public var workReceipt: WorkReceipt?
    public var stepLog: [AgentStep]?
    public var outputs: [TaskOutput]?
    public var attention: AttentionVerdict?
    public var instructionChanges: [InstructionChange]?
    public var dispatchedBy: UUID?
    public var fanIn: FanInMark?
    public var contextNotes: [ConversationMessage]?
    public var workPlanStep: WorkPlanLink?
    public var acpWorker: ACPWorkerPin?
    public var codingVariant: CodingVariant?
    public var canvasBox: String?
    public var compare: CompareMark?
    public var compareOutcome: CompareOutcome?
    public var canvasDiagram: CanvasDiagram?
    public var traceOf: UUID?
    public var codeTrace: [CodeTraceSnippet]?
    public var usageLimitResetAt: Date?
    public var autoContinueCancelled: Bool?
    public var autoContinueFailure: String?
    public var autoContinueStored: Bool?
    public var launchPending: PendingLaunch?
    public var isAwaitingAccept: Bool { kind.isCodingAgent && status == .running && provider != nil && provider?.acceptedAt == nil }
    public var statusTitle: String { isAwaitingAccept ? ProviderRun.awaitingTitle : status.title }
    public var canSteer: Bool {
        [.codex, .claude].contains(kind) && agentConversation != true && status == .running && pendingApproval == nil && pendingInput == nil
    }
    public var canSteerAfter: Bool {
        [.codex, .acp].contains(kind) && agentConversation != true && [.queued, .running, .awaitingInput, .awaitingApproval].contains(status)
    }
    public var canCheckRecovery: Bool { kind == .codex && agentConversation != true && status == .unknown && threadID != nil && turnID != nil }
    public static let receivedProgress = "맡긴 일 받음"

    public var canFollowUp: Bool {
        if kind == .conversation { return status == .completed && result != nil }
        if kind == .research { return status == .completed && research?.isComplete == true }
        if kind == .claude { return status == .completed && threadID != nil }
        return kind == .codex && threadID != nil && (status == .completed || (recoveryCheckedAt != nil && [.cancelled, .failed].contains(status)))
    }
    public init(id: UUID = UUID(), requestID: UUID = UUID(), kind: TaskKind, title: String, prompt: String, target: String,
                projectPath: String? = nil, status: TaskStatus = .queued, messages: [ConversationMessage] = [],
                progress: String = TaskRecord.receivedProgress, result: String? = nil, error: String? = nil,
                createdAt: Date = Date(), updatedAt: Date = Date(), generation: Int = 0, threadID: String? = nil, turnID: String? = nil) {
        self.id = id; self.requestID = requestID; self.kind = kind; self.title = title
        self.prompt = prompt; self.target = target; self.projectPath = projectPath; self.status = status
        self.messages = messages; self.progress = progress; self.result = result; self.error = error
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.generation = generation; self.threadID = threadID; self.turnID = turnID
    }
}

public struct TaskRequest: Codable, Sendable, Equatable {
    public var botReference: BotReference?
    public var botContext: String?
    public var resumable: Bool?
    public var requestID: UUID
    public var kind: TaskKind
    public var prompt: String
    public var target: String
    public var projectPath: String?
    public var parentTaskID: UUID?
    public var browserAction: BrowserAction?
    public var appControl: AppControlCommand?
    public var pageURL: URL?
    public var codexPrompt: CodexPromptDraft?
    public var agentConversation: Bool?
    public var workPlan: WorkPlan?
    public var spoken: Bool?
    public var attachments: [PointingAttachment]?
    public var conversationEngine: String?
    public var turnEngine: String?
    public var conversationPick: ConversationTurnPick?
    public var agentMode: String?
    public var dispatchedBy: UUID?
    public var reviewOf: UUID?
    public var reviewDiffHash: String?
    public var teamOf: TeamRunLink?
    public var workPlanStep: WorkPlanLink?
    public var acpWorker: ACPWorkerPin?
    public var codingVariant: CodingVariant?
    public var canvasBox: String?
    public var compare: CompareMark?
    public var traceOf: UUID?
    public init(requestID: UUID = UUID(), kind: TaskKind, prompt: String, target: String = "Mac", projectPath: String? = nil, parentTaskID: UUID? = nil, browserAction: BrowserAction? = nil, pageURL: URL? = nil) {
        self.requestID = requestID; self.kind = kind; self.prompt = prompt; self.target = target; self.projectPath = projectPath
        self.parentTaskID = parentTaskID
        self.browserAction = browserAction
        self.pageURL = pageURL
    }
}

public struct WorkPlanLink: Codable, Sendable, Equatable, Hashable {
    public var plan: UUID
    public var step: Int
    public init(plan: UUID, step: Int) { self.plan = plan; self.step = step }
}

public enum DarvisError: LocalizedError {
    case invalidRequest, replayConflict, missingTask, staleGeneration, invalidTransition, unpaired, unsupported(String), transport(String)
    case followUpRefused(String)
    case approvalLapsed
    public var errorDescription: String? {
        switch self {
        case .invalidRequest: return "요청 내용이나 길이를 확인해 주세요."
        case .replayConflict: return "같은 요청 번호에 다른 내용이 들어왔어요. 새 요청으로 보내 주세요."
        case .missingTask: return "작업을 찾지 못했어요."
        case .staleGeneration: return "중단되거나 변경된 작업의 이전 응답입니다."
        case .invalidTransition: return "현재 작업 상태에서는 이 동작을 수행할 수 없어요."
        case .unpaired: return "Mac 연결 코드를 다시 확인해 주세요."
        case .approvalLapsed: return "이미 결정했거나 끝난 확인 · 최신 작업 확인"
        case .unsupported(let message), .transport(let message), .followUpRefused(let message): return message
        }
    }
}

public protocol DarvisClient: Sendable {
    func prepareWorkPlan(_ goal: String) async throws -> WorkPlan
    func resumeWorkPlan(_ id: UUID, generation: Int) async throws -> TaskRecord
    func listAgentSessions(_ kind: TaskKind) async throws -> [AgentSession]
    func connectAgentSession(_ kind: TaskKind, threadID: String) async throws -> TaskRecord
    func adoptClaudeSession(_ sessionID: String, cwd: String, title: String) async throws -> TaskRecord
    func prepareCodexPrompt(_ text: String, projectPath: String, parentTaskID: UUID?, requestID: UUID) async throws -> CodexPromptDraft?
    func cancelCodexPrompt(_ requestID: UUID) async throws
    func submitCodex(_ request: TaskRequest) async throws -> TaskRecord
    func openCodexThread(_ id: UUID) async throws -> TaskRecord
    func openInTerminal(_ id: UUID) async throws -> TaskRecord
    func undoRun(_ id: UUID) async throws -> TaskRecord
    func startCodeTrace(_ request: CodeTraceRequest) async throws -> TaskRecord
    func listTasks() async throws -> [TaskRecord]
    func submit(_ request: TaskRequest) async throws -> TaskRecord
    func cancel(_ id: UUID) async throws -> TaskRecord
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord
    func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool) async throws -> TaskRecord
    func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool, attachments: [PointingAttachment]) async throws -> TaskRecord
    func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool, attachments: [PointingAttachment],
                  turnEngine: ConversationEngine?) async throws -> TaskRecord
    func followUp(_ id: UUID, text: String, requestID: UUID, pick: ConversationTurnPick) async throws -> TaskRecord
    func answer(_ id: UUID, submission: CodexInputSubmission) async throws -> TaskRecord
    func recover(_ id: UUID) async throws -> TaskRecord
    func continueRun(_ id: UUID, answer: String?, requestID: UUID) async throws -> TaskRecord
    func cancelAutoContinue(_ id: UUID, requestID: UUID) async throws -> TaskRecord
    func decideApproval(_ id: UUID, submission: CodexApprovalSubmission) async throws -> TaskRecord
    func steer(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord
    func steerAfterDone(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord
    func hostInfo() async throws -> HostInfo?
    var acceptsWholeDraft: Bool { get }
}

extension DarvisClient {
    public func followUp(_ id: UUID, text: String, requestID: UUID, pick: ConversationTurnPick) async throws -> TaskRecord {
        try await followUp(id, text: text, requestID: requestID)
    }
    public func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool) async throws -> TaskRecord {
        try await followUp(id, text: text, requestID: requestID)
    }
    public func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool, attachments: [PointingAttachment]) async throws -> TaskRecord {
        guard attachments.isEmpty else { throw DarvisError.unsupported("이 연결은 가리킨 화면 미지원 · 그림 빼고 보내기") }
        return spoken ? try await followUp(id, text: text, requestID: requestID, spoken: true) : try await followUp(id, text: text, requestID: requestID)
    }
    public func followUp(_ id: UUID, text: String, requestID: UUID, spoken: Bool, attachments: [PointingAttachment],
                         turnEngine: ConversationEngine?) async throws -> TaskRecord {
        guard turnEngine == nil else { throw DarvisError.unsupported(ConversationEngine.namedTurnUnsupported) }
        return try await followUp(id, text: text, requestID: requestID, spoken: spoken, attachments: attachments)
    }
}

public extension DarvisClient {
    var acceptsWholeDraft: Bool { false }
    func resumeWorkPlan(_ id: UUID, generation: Int) async throws -> TaskRecord {
        throw DarvisError.unsupported("이 Mac은 작업 묶음 이어하기 미지원")
    }
    func prepareWorkPlan(_ goal: String) async throws -> WorkPlan {
        throw DarvisError.unsupported("이 Mac은 작업 묶음 미지원 · Mac Darvis 업데이트 필요")
    }
    func listAgentSessions(_ kind: TaskKind) async throws -> [AgentSession] {
        throw DarvisError.unsupported("이 연결은 앱 대화 불러오기 미지원 · Mac Darvis에서 고르기")
    }
    func connectAgentSession(_ kind: TaskKind, threadID: String) async throws -> TaskRecord {
        throw DarvisError.unsupported("이 연결은 앱 대화 선택 미지원")
    }
    func adoptClaudeSession(_ sessionID: String, cwd: String, title: String) async throws -> TaskRecord {
        throw DarvisError.unsupported("이 연결은 이어받기 미지원 · Mac Darvis에서 하기")
    }
    func prepareCodexPrompt(_ text: String, projectPath: String, parentTaskID: UUID?, requestID: UUID) async throws -> CodexPromptDraft? {
        throw DarvisError.unsupported("이 Mac은 프롬프트 작성 미지원 · 앱 업데이트 필요")
    }
    func cancelCodexPrompt(_ requestID: UUID) async throws {}
    func submitCodex(_ request: TaskRequest) async throws -> TaskRecord {
        throw DarvisError.unsupported("이 Mac은 프롬프트 확인 후 보내기 미지원 · 앱 업데이트 필요")
    }
    func openCodexThread(_ id: UUID) async throws -> TaskRecord {
        throw DarvisError.unsupported("이 Mac은 Codex 세션 열기 미지원 · 앱 업데이트 필요")
    }
    func openInTerminal(_ id: UUID) async throws -> TaskRecord {
        throw DarvisError.unsupported("터미널 열기는 Mac Darvis에서만")
    }
    func undoRun(_ id: UUID) async throws -> TaskRecord {
        throw DarvisError.unsupported(RestorePoint.Copy.macOnly)
    }
    func startCodeTrace(_ request: CodeTraceRequest) async throws -> TaskRecord {
        throw DarvisError.unsupported("코드 찾기는 Mac Darvis에서만")
    }
    func decideApproval(_ id: UUID, submission: CodexApprovalSubmission) async throws -> TaskRecord {
        throw DarvisError.unsupported("이 연결은 실행 확인 미지원 · Mac·iPhone 앱 업데이트 필요")
    }
    func steer(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        throw DarvisError.unsupported(SteerNote.unsupported)
    }
    func steerAfterDone(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        throw DarvisError.unsupported(SteerNote.afterDoneUnsupported)
    }
    func hostInfo() async throws -> HostInfo? { nil }
    func recover(_ id: UUID) async throws -> TaskRecord {
        throw DarvisError.unsupported("이 연결은 작업 복구 미지원 · Mac·iPhone 앱 업데이트 필요")
    }
    func answer(_ id: UUID, submission: CodexInputSubmission) async throws -> TaskRecord {
        throw DarvisError.unsupported("이 연결은 질문 답 미지원 · Mac·iPhone 앱 업데이트 필요")
    }
    func continueRun(_ id: UUID, answer: String?, requestID: UUID) async throws -> TaskRecord {
        throw DarvisError.unsupported(ContinueRun.unsupported)
    }
    func cancelAutoContinue(_ id: UUID, requestID: UUID) async throws -> TaskRecord {
        throw DarvisError.unsupported(AutoContinue.unsupported)
    }
}
