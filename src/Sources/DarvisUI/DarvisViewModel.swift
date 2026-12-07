import Foundation
import Observation
import OSLog
import DarvisCore

@MainActor @Observable
public final class DarvisViewModel {
    public var messages: [ConversationMessage] = [] {
        didSet {
            timelineCacheDirty = true
        }
    }
    public var tasks: [TaskRecord] = [] {
        didSet {
            taskFlags = TaskFlags.column(tasks)
            rebuildTaskIndexes()
            questionDrafts.prune(tasks, sending: answeringTaskID)
            noteTaskChanges(from: oldValue)
            reportAfterCallWork()
            scheduleTaskCachePersist()
        }
    }
    public private(set) var taskFlags: [TaskFlags] = []
    @ObservationIgnored private var tasksByID: [UUID: TaskRecord] = [:]
    @ObservationIgnored private var attachmentsByMessageID: [UUID: [PointingAttachment]] = [:]
    @ObservationIgnored private var timelineCache: [TimelineItem] = []
    @ObservationIgnored private var timelineCacheDirty = true

    private func rebuildTaskIndexes() {
        timelineCacheDirty = true
        var byID: [UUID: TaskRecord] = [:]
        byID.reserveCapacity(tasks.count)
        var byMessage: [UUID: [PointingAttachment]] = [:]
        for record in tasks {
            byID[record.id] = record
            if let attachments = record.attachments, !attachments.isEmpty, let firstID = record.messages.first?.id {
                byMessage[firstID] = attachments
            }
        }
        tasksByID = byID
        attachmentsByMessageID = byMessage
    }

    public func task(id: UUID) -> TaskRecord? { tasksByID[id] }

    package func attachments(forMessageID id: UUID) -> [PointingAttachment] { attachmentsByMessageID[id] ?? [] }

    package func cachedBaseTimeline() -> [TimelineItem] {
        if timelineCacheDirty {
            timelineCache = TimelineItem.timeline(messages: messages, tasks: tasks, since: nil)
            timelineCacheDirty = false
        }
        return timelineCache
    }

    package func lastTask(where test: (TaskFlags) -> Bool) -> TaskRecord? {
        taskFlags.lastIndex(where: test).map { tasks[$0] }
    }

    func upsertTask(_ record: TaskRecord) {
        if let index = tasks.firstIndex(where: { $0.id == record.id }) { tasks[index] = record } else { tasks.append(record) }
    }

    func replaceTask(_ record: TaskRecord) {
        if let index = tasks.firstIndex(where: { $0.id == record.id }) { tasks[index] = record }
    }

    package func questionDraft(taskID: UUID, inputID: UUID) -> QuestionFormDraft? {
        questionDrafts.draft(taskID: taskID, inputID: inputID)
    }

    package func keepQuestionDraft(_ draft: QuestionFormDraft, taskID: UUID, inputID: UUID) {
        questionDrafts.keep(draft, taskID: taskID, inputID: inputID)
    }

    package func pruneQuestionDrafts(_ records: [TaskRecord], sending: UUID?) {
        questionDrafts.prune(records, sending: sending)
    }

    package func answerSent(taskID: UUID, inputID: UUID) { questionDrafts.drop(taskID: taskID, inputID: inputID) }

    package func tasks(where test: (TaskFlags) -> Bool) -> [TaskRecord] {
        taskFlags.indices.compactMap { test(taskFlags[$0]) ? tasks[$0] : nil }
    }
    package private(set) var settledDoneTaskID: UUID?
    package internal(set) var unseenResultTaskID: UUID?
    package internal(set) var viewTaskRequest: UUID?
    package internal(set) var freshConversationSince: Date?
    package static let doneDisplaySeconds: TimeInterval = 5
    @ObservationIgnored private var doneSettle: Task<Void, Never>?
    @ObservationIgnored private var doneSettleTaskID: UUID?
    public var draft = ""
    public internal(set) var pointingThumbnails: [PointingAttachment] = []
    public internal(set) var pointingNotice: String?
    public private(set) var restartWarning: String?
    @ObservationIgnored package var restartWarningSeconds: Double = 10
    @ObservationIgnored private var restartWarningClear: Task<Void, Never>?
    @ObservationIgnored var pointing: PointingSession?
    @ObservationIgnored package var pendingAttachments: [PointingAttachment] = []
    @ObservationIgnored var talkKeyHeld = false
    var dictationTarget: DictationTarget?
    @ObservationIgnored public var onDictation: ((String) -> Void)?
    @ObservationIgnored public var onLineTaken: (@MainActor (String, TaskRecord) -> Void)?
    public internal(set) var liveDictation: LiveDictationLine?
    @ObservationIgnored var liveDictationClear: Task<Void, Never>?
    @ObservationIgnored var noticeClear: Task<Void, Never>?
    @ObservationIgnored package private(set) var speechTrace: [String] = []
    @ObservationIgnored private let speechLog = Logger(subsystem: "app.darvis", category: "PushToTalk")
    package var pendingAttachmentCount: Int { pendingAttachments.count }
    package var isSpeechPending: Bool { talk.isPending }

    func trace(_ step: String) {
        let stamp = String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
        speechTrace.append("\(stamp) \(step)")
        if speechTrace.count > 40 { speechTrace.removeFirst(speechTrace.count - 40) }
        speechLog.notice("\(step, privacy: .public)")
    }
    var talk: TalkHold = .idle {
        didSet { if oldValue.isListening, !talk.isListening { scheduleDeferredNotices() } }
    }
    var voiceOutput = VoiceOutputOwner.idle
    public var isRedlining = false
    public var speechText = ""
    public internal(set) var isSpeechMuted = false
    package internal(set) var spokenNow: SpokenNow?
    public internal(set) var canMuteSpeech = false
    public var voiceRepliesEnabled: Bool {
        didSet {
            voiceDefaults?.set(voiceRepliesEnabled, forKey: Self.voiceReplies.key)
            if !voiceRepliesEnabled { resetVoiceReplies() }
        }
    }
    public var speaksOpeningOnly: Bool {
        didSet { voiceDefaults?.set(speaksOpeningOnly, forKey: Self.openingOnlyKey) }
    }
    package static let openingOnlyKey = "darvis.voice.openingOnly"
    package static let voiceReplies = Setting("darvis.voice.repliesEnabled", default: true)
    package static let openingOnly = Setting(openingOnlyKey, default: true)
    @ObservationIgnored package var acknowledgementDelay: TimeInterval = Acknowledgement.delay
    @ObservationIgnored package internal(set) var lastAcknowledgement: String?
    @ObservationIgnored var acknowledgements: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var acknowledgementLines: [UUID: String] = [:]
    @ObservationIgnored var answerStarted: Set<UUID> = []
    @ObservationIgnored var openings: [UUID: SpokenOpening] = [:]
    struct DeferredNotice { let text: String; let answer: UUID; let call: Bool }
    @ObservationIgnored var deferredNotices: [DeferredNotice] = []
    public var connectionLabel: String
    public var isConnected = false
    public private(set) var lastSuccessfulRefreshAt: Date?
    package enum Busy: Equatable {
        case idle
        case speech
        case sending
        case codingPrompt
        case answering(UUID)
        case deciding(UUID)
        case connecting
        case shown
    }
    package internal(set) var busy = Busy.idle
    public var isBusy: Bool {
        get { busy != .idle }
        set { busy = newValue ? (busy == .idle ? .shown : busy) : .idle }
    }
    func release(_ owner: Busy) { if busy == owner { busy = .idle } }
    public var errorMessage: String?
    public var showSettings = false
    public var showMemos = false
    public var onThoughtRecord: (() -> Void)?
    public var onCall: (() -> Void)?
    public var onNotchCall: (() -> Void)?
    public internal(set) var callNotice: String?
    @ObservationIgnored var callNoticeClear: Task<Void, Never>?
    public let callJobs = CallJobRegistry()
    package var selectedCallBotID: UUID?
    @ObservationIgnored package var steerLiveTurn: ((String, UUID) async -> Bool)?
    @ObservationIgnored public var pushCallUpdate: ((String, PhoneCallPush.Kind) -> Void)?
    package var callLive = false
    package var callResultToRealtime: ((CallJob, String) -> Bool)? {
        didSet { if callResultToRealtime != nil, oldValue == nil { stopSpeaking() } }
    }
    public package(set) var phoneCallOpen = false
    @ObservationIgnored var callChatRecords: [TaskRecord] = []
    @ObservationIgnored var didWrapUp = false
    @ObservationIgnored var callRequestIDs: Set<UUID> = []
    @ObservationIgnored package internal(set) var afterCallRequestIDs: Set<UUID> = []
    @ObservationIgnored package var panelSelectedTaskID: UUID?
    package var callInputs = CallJobQueue()
    @ObservationIgnored package var callJobLog: (any CallJobLog)?
    @ObservationIgnored var callJobTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored package internal(set) var codingPromptCallJob: (id: String, opening: UUID)?
    @ObservationIgnored package internal(set) var recentSpokenLines: [(at: Date, text: String)] = []
    @ObservationIgnored package internal(set) var speechEndedAt: Date?
    package var requestedSettingsPage: String?
    public var isDemo = false
    public var guideLook = false
    public var showsPreviewMarks: Bool { isDemo && !guideLook }
    public var projectPath = ""
    public internal(set) var followUpTaskID: UUID?
    public var offersConversationEngines = false
    public var opensModelMenuPreview = false
    @ObservationIgnored public var keyEngineConnected: (@MainActor (AgentProvider) -> Bool)?
    @ObservationIgnored package var conversationEngines = ConversationModelChoice()
    package var conversationEngineRevision = 0
    public internal(set) var lastSubmittedTaskID: UUID?
    @ObservationIgnored package internal(set) var lastSubmittedRequestID: UUID?
    public internal(set) var composerFocusRequestID = UUID()
    public internal(set) var composerSelectAllRequestID: UUID?
    var composerFocusPending = false
    var recentConversationID: UUID?
    public var hasPendingDecision: Bool {
        tasks.contains {
            ($0.status == .awaitingApproval && $0.pendingApproval != nil) || ($0.status == .awaitingInput && $0.pendingInput != nil)
        }
    }

    public var continuesRecentConversation: Bool {
        guard followUpTaskID == nil, let recentConversationID, let record = tasksByID[recentConversationID] else { return false }
        return (record.kind == .conversation || record.agentConversation == true) && (record.canFollowUp || !record.status.isTerminal)
    }
    public var composerContextTask: TaskRecord? {
        if followUpTaskID != nil { return selectedFollowUpTask }
        guard continuesRecentConversation, let recentConversationID else { return nil }
        return tasksByID[recentConversationID]
    }
    package func notchFollowUpLineTask(shownTaskID: UUID?) -> TaskRecord? {
        guard let context = composerContextTask else { return nil }
        if context.kind != .conversation || context.agentConversation == true { return context }
        guard let shownTaskID, shownTaskID != context.id else { return nil }
        return context
    }
    public var showTaskPicker = false
    public var showExternalAgentSessions = false
    public var agentSessionKind: TaskKind = .codex
    public internal(set) var agentSessions: [AgentSession] = []
    public internal(set) var isLoadingAgentSessions = false
    public var isConnectingAgentSession: Bool { busy == .connecting }
    public internal(set) var agentSessionError: String?
    var agentSessionLoadID = UUID()
    public var showCodexPrompt = false
    package enum WorkPlanPhase: Equatable {
        case closed
        case editing
        case preparing(UUID)
        case sending
    }
    package private(set) var workPlanPhase = WorkPlanPhase.closed
    public var showWorkPlan: Bool { workPlanPhase != .closed }
    package func previewWorkPlan(_ shown: Bool) { workPlanPhase = shown ? .editing : .closed }
    public var workPlanGoal = ""
    public var workPlanDraft: WorkPlan?
    public var isPreparingWorkPlan: Bool { if case .preparing = workPlanPhase { true } else { false } }
    public var isSendingWorkPlan: Bool { workPlanPhase == .sending }
    public private(set) var workPlanError: String?
    public package(set) var workPlanSuggested: Bool {
        get { workPlanSuggestion != nil }
        set { workPlanSuggestion = newValue ? (workPlanSuggestion ?? .init(text: "", byVoice: false, fromCall: false)) : nil }
    }
    private struct WorkPlanSource { let text: String; let byVoice: Bool; let fromCall: Bool }
    private var workPlanSuggestion: WorkPlanSource?
    @ObservationIgnored var bypassesWorkPlanSuggestion = false
    @ObservationIgnored var sendsSessionAsk = false
    @ObservationIgnored var sessionAskDone: ((Bool) -> Void)?
    @ObservationIgnored var sendsCallLine = false
    @ObservationIgnored var callLinePromptRequest: UUID?
    @ObservationIgnored var callLineBrief: String?
    @ObservationIgnored public var pluginRequest: (@MainActor (String) -> Bool)?
    @ObservationIgnored private var workPlanJob: Task<Void, Never>?
    @ObservationIgnored private var workPlanRequestID = UUID()
    public var codexPromptText = ""
    public var codexPromptMode: AgentMode = .build
    public internal(set) var composerMode: ComposerMode = .chat
    var codingPrompt: CodingPromptState = .idle
    public var codexDraft: CodexPromptDraft? { codingPrompt.draft?.prepared }
    public var isPreparingCodexPrompt: Bool { if case .preparing = codingPrompt { true } else { false } }
    public var isSendingCodexPrompt: Bool { if case .sending = codingPrompt { true } else { false } }
    public internal(set) var openingCodexTaskID: UUID?
    public internal(set) var openedCodexTaskID: UUID?
    public internal(set) var openingTerminalTaskID: UUID?
    public internal(set) var openedTerminalTaskID: UUID?
    public internal(set) var undoingTaskID: UUID?
    public internal(set) var undoRefusals: [UUID: String] = [:]
    public var answeringTaskID: UUID? { if case .answering(let id) = busy { id } else { nil } }
    public internal(set) var recoveringTaskID: UUID?
    public internal(set) var continuingTaskID: UUID?
    var continueRequests: [UUID: (answer: String, requestID: UUID)] = [:]
    public package(set) var supportsContinueRun = false
    public package(set) var supportsAutoContinue = false
    public internal(set) var cancellingAutoContinueID: UUID?
    var autoContinueCancelRequests: [UUID: UUID] = [:]
    public var decidingTaskID: UUID? { if case .deciding(let id) = busy { id } else { nil } }
    public package(set) var supportsSteer = false
    public package(set) var supportsSteerAfterDone = false
    public package(set) var supportsMissionWindow = false
    package var missionWindow: PhoneMissionWindow?
    public package(set) var supportsTaskDetail = false
    public package(set) var supportsPRCards = false
    public package(set) var prCards: [UUID: TaskDetail] = [:]
    @ObservationIgnored package var prCardReads: [UUID: (at: Date, updated: Date)] = [:]
    @ObservationIgnored package var prCardInFlight: [UUID: Task<Void, Never>] = [:]
    public var previewPRCard: (id: UUID, red: Bool)?
    public var previewTaskDetail: (id: UUID, confirms: Bool)?
    public package(set) var macStatusCards: [UUID: [MacStatusRow]] = [:]
    @ObservationIgnored public var macStatusMacs: @MainActor () -> [MacStatusMac] = { [] }
    public var prFollows: [UUID: TaskPRFollowSummary] = [:]
    @ObservationIgnored public var decidePRFollow: (String, Bool) -> Void = { _, _ in }
    public internal(set) var prLineOffer: PRLineOffer?
    @ObservationIgnored public var prLineRoute: (TaskPRFollow.Target) -> PRLineNote.Route = { _ in .none }
    @ObservationIgnored public var postPRLineComment: ((PRLineNote.Line, String) async -> String?)?
    @ObservationIgnored public var onPRLineOffer: () -> Void = {}
    public internal(set) var steeringTaskID: UUID?
    var cancellingTaskIDs: Set<UUID> = []
    public internal(set) var stopRequestedTaskIDs: Set<UUID> = []
    public var canChangeComputer: Bool {
        !showWorkPlan && !isPreparingWorkPlan && !isSendingWorkPlan && !isBusy && isTalkQuiet && !isConnectingAgentSession &&
        !isPreparingCodexPrompt && !isSendingCodexPrompt && !showCodexPrompt &&
        answeringTaskID == nil && recoveringTaskID == nil && decidingTaskID == nil &&
        openingCodexTaskID == nil && cancellingTaskIDs.isEmpty
    }
    public var isPreparingSpeech: Bool { talk.isPreparing }
    public var isFinishingSpeech: Bool { talk.isFinishing }
    package internal(set) var answerSpeechTarget: QuestionSpeechTarget?
    @ObservationIgnored var client: (any DarvisClient)?
    @ObservationIgnored package var outboxSuiteName: String?
    @ObservationIgnored package var outboxInFlight: UUID?
    package var outboxRevision = 0
    package var remoteClient: RemoteClient? { client as? RemoteClient }
    @ObservationIgnored var speech: any SpeechInput
    @ObservationIgnored let speechOutput: (any SpeechOutput)?
    @ObservationIgnored public let spokenSentences = SpokenSentences()
    @ObservationIgnored public var onLineAudible: (() -> Void)?
    @ObservationIgnored let voiceDefaults: UserDefaults?
    @ObservationIgnored private let timingFaults: TimingFaults
    @ObservationIgnored package internal(set) var voiceRequestIDs: Set<UUID> = []
    @ObservationIgnored var spokenPrefix: [UUID: Int] = [:]
    @ObservationIgnored var spokenSource: [UUID: String] = [:]
    @ObservationIgnored var spokenAnswers: [(key: UUID, lines: [String])] = []
    @ObservationIgnored var queuedLines: [SpokenLine] = []
    @ObservationIgnored var playingAnswer: UUID?
    @ObservationIgnored var mutedAnswer: UUID?
    @ObservationIgnored var duckedBargeIn: UUID?
    @ObservationIgnored var duckedBargeIns: Set<UUID> = []
    @ObservationIgnored package var callSubmitDelayScale: Double = 1
    @ObservationIgnored package var callParkLimit: TimeInterval = 600
    @ObservationIgnored package var callSubmitLog: ((String, String) -> Void)?
    @ObservationIgnored private var refreshRequested = false
    @ObservationIgnored var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var lastSyncRevision: UInt64?
    @ObservationIgnored private var taskCache: PhoneTaskCache?
    @ObservationIgnored private var taskCacheSaveJob: Task<Void, Never>?
    @ObservationIgnored var sendTask: Task<Void, Never>?
    @ObservationIgnored var pendingRequest: TaskRequest?
    @ObservationIgnored var pendingAnswer: CodexInputSubmission?
    @ObservationIgnored private var questionDrafts = QuestionDrafts()
    @ObservationIgnored var pendingDecision: CodexApprovalSubmission?
    @ObservationIgnored package var isRefreshing = false
    @ObservationIgnored var connectionGeneration = 0
    @ObservationIgnored var speechGeneration = 0
    @ObservationIgnored var draftBeforeSpeech = ""
    @ObservationIgnored private var connectionError: String?
    @ObservationIgnored var configuredLabel: String
    @ObservationIgnored var speechPreparationTiming: CommandTiming.Span?
    @ObservationIgnored var speechFinalizationTiming: CommandTiming.Span?
    @ObservationIgnored var resultTimings: [UUID: CommandTiming.Span] = [:]
    @ObservationIgnored let voiceTiming = VoiceTurnTiming()
    @ObservationIgnored var speechRelease: (requestID: UUID, at: ContinuousClock.Instant)?
    @ObservationIgnored var callJobHeard: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored var heldCallSlot = CallIntakeReducer.HeldSlot()
    @ObservationIgnored var acknowledgementLineIDs: [UUID: UUID] = [:]

    public convenience init(client: (any DarvisClient)? = nil, connectionLabel: String = "연결되지 않음") {
        #if os(macOS)
        let speech = SwitchingSpeechInput()
        self.init(client: client, connectionLabel: connectionLabel, speech: speech,
                  speechOutput: QwenSpeechOutput(), voiceDefaults: .standard)
        speech.onNote = { [weak self] note in self?.errorMessage = note }
        #else
        let remoteVoice = RemoteQwenGenerator()
        let multilingualMacVoice = !DarvisProfile.isGuest
        let output = QwenSpeechOutput(
            native: LocalSpeechOutput(),
            generator: remoteVoice,
            player: VoiceAudioPlayer(startFrames: multilingualMacVoice ? 4_800 : 24_000),
            joinsQueued: true,
            firstChunkLimit: multilingualMacVoice ? .milliseconds(3_500) : nil,
            allowsMixedLanguage: multilingualMacVoice
        ) { text in
            let languageOK = multilingualMacVoice || SpokenReply.voiceLanguage(for: text) == "ko-KR"
            return languageOK && remoteVoice.isAvailable
        }
        self.init(client: client, connectionLabel: connectionLabel, speech: LocalSpeechInput(),
                  speechOutput: output, voiceDefaults: .standard)
        remoteVoice.client = { [weak self] in self?.client as? RemoteClient }
        #endif
    }

    package init(client: (any DarvisClient)? = nil, connectionLabel: String = "연결되지 않음", speech: any SpeechInput,
                 speechOutput: (any SpeechOutput)? = nil, voiceDefaults: UserDefaults? = nil,
                 timingFaults: TimingFaults = .shared) {
        self.client = client
        self.connectionLabel = connectionLabel
        self.configuredLabel = connectionLabel
        self.speech = speech
        self.speechOutput = speechOutput
        self.voiceDefaults = voiceDefaults
        self.timingFaults = timingFaults
        self.voiceRepliesEnabled = voiceDefaults.map { Self.voiceReplies.value(in: $0) } ?? Self.voiceReplies.defaultValue
        self.speaksOpeningOnly = voiceDefaults.map { Self.openingOnly.value(in: $0) } ?? Self.openingOnly.defaultValue
        self.composerMode = voiceDefaults.map(ComposerMode.stored(in:)) ?? .chat
        speechOutput?.onSpeakingChange = { [weak self] speaking in
            guard let self else { return }
            if !speaking, self.isSpeaking { self.speechEndedAt = Date() }
            self.isSpeaking = speaking
            self.canMuteSpeech = speaking && self.speechOutput?.supportsMute == true
            if !speaking { self.spokenNow = nil }
            if !speaking, !self.duckedBargeIns.isEmpty || self.duckedBargeIn != nil {
                self.duckedBargeIn = nil
                self.duckedBargeIns.removeAll()
                self.speechOutput?.setDucked(false)
            }
            if !speaking {
                Task { @MainActor [weak self, timingFaults = self.timingFaults] in
                    if let delay = timingFaults.delay("ui.replay") { try? await Task.sleep(for: delay) }
                    self?.replayPendingResults()
                }
            }
            if !speaking { self.settleMute() }
        }
        speechOutput?.onLineStart = { [weak self] line in
            guard let self else { return }
            if let requestID = self.acknowledgementLineIDs.removeValue(forKey: line.id) {
                self.voiceTiming.noteSound(requestID, answer: false)
                self.onLineAudible?()
                return
            }
            self.lineStarted(line.id)
        }
        speechOutput?.onSupportsMuteChange = { [weak self] supported in
            guard let self else { return }
            self.canMuteSpeech = self.isSpeaking && supported
            if !supported, self.isSpeechMuted { self.setSpeechMuted(false) }
        }
    }

    public func configure(client: any DarvisClient, label: String, projectPath: String = "") {
        cancelConnectionWork()
        clearPendingOperations()
        isRefreshing = false
        busy = .idle
        self.client = client
        self.lastSyncRevision = nil
        connectionLabel = label
        configuredLabel = label
        self.projectPath = projectPath
        isDemo = false
        isConnected = false
        errorMessage = nil
        connectionError = nil
        tasks = []
        lastSuccessfulRefreshAt = nil
        messages = []
        followUpTaskID = nil
        recentConversationID = nil
        lastSubmittedTaskID = nil
        refresh()
        showTaskPicker = false
    }

    package func attachTaskCache(_ cache: PhoneTaskCache?) {
        taskCacheSaveJob?.cancel(); taskCacheSaveJob = nil
        taskCache = cache
        guard let cache, !isDemo, tasks.isEmpty, lastSuccessfulRefreshAt == nil else { return }
        let generation = connectionGeneration
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let cached = cache.load(), !cached.isEmpty else { return }
            let ordered = TaskOrder.byCreation(cached)
            let orderedMessages = TaskOrder.messages(of: ordered)
            await MainActor.run {
                guard let self, self.connectionGeneration == generation, !self.isDemo,
                      self.lastSuccessfulRefreshAt == nil, self.tasks.isEmpty else { return }
                self.tasks = ordered
                self.messages = orderedMessages
            }
        }
    }

    private func scheduleTaskCachePersist() {
        guard let cache = taskCache, !isDemo, lastSuccessfulRefreshAt != nil else { return }
        let snapshot = tasks
        taskCacheSaveJob?.cancel()
        taskCacheSaveJob = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            cache.save(snapshot)
        }
    }

    public func disconnect() {
        cancelConnectionWork()
        client = nil
        lastSyncRevision = nil
        taskCacheSaveJob?.cancel(); taskCacheSaveJob = nil
        taskCache = nil
        clearPendingOperations()
        tasks = []; messages = []; draft = ""
        questionDrafts.removeAll()
        lastSuccessfulRefreshAt = nil
        followUpTaskID = nil
        recentConversationID = nil
        lastSubmittedTaskID = nil
        projectPath = ""
        showTaskPicker = false
        isConnected = false; busy = .idle; isRefreshing = false; isDemo = false
        connectionLabel = "연결되지 않음"
        configuredLabel = connectionLabel
        errorMessage = nil; connectionError = nil
    }

    private func cancelConnectionWork() {
        resetWorkPlan()
        resetAgentSessions()
        resetVoiceReplies()
        abandonResultTimings()
        clearCodexDraft()
        openingTerminalTaskID = nil; openedTerminalTaskID = nil
        undoingTaskID = nil; undoRefusals = [:]
        stopListening()
        connectionGeneration += 1
        refreshTask?.cancel()
        sendTask?.cancel()
    }

    private func clearPendingOperations() {
        outboxInFlight = nil
        pendingRequest = nil
        pendingAnswer = nil
        pendingDecision = nil
        recoveringTaskID = nil
        continuingTaskID = nil
        cancellingAutoContinueID = nil
        cancellingTaskIDs = []
        stopRequestedTaskIDs = []
        steeringTaskID = nil
    }

    @discardableResult
    public func refreshed() async -> Bool {
        let started = Date()
        refresh()
        var awaited: Task<Void, Never>?
        while isRefreshing, let task = refreshTask, task != awaited {
            awaited = task
            await task.value
        }
        return (lastSuccessfulRefreshAt ?? .distantPast) >= started
    }

    public func refresh() {
        guard !isDemo, let client else { return }
        if isRefreshing { refreshRequested = true; return }
        let generation = connectionGeneration
        let needsInfo = !isConnected
        let knownRevision = lastSyncRevision
        isRefreshing = true
        refreshTask = Task { [weak self, timingFaults = self.timingFaults] in
            defer {
                if generation == self?.connectionGeneration {
                    self?.isRefreshing = false
                    if self?.refreshRequested == true { self?.refreshRequested = false; self?.refresh() }
                }
            }
            do {
                let info = needsInfo ? try await client.hostInfo() : nil
                let syncResult: TaskSyncResult
                if let remote = client as? RemoteClient {
                    syncResult = try await remote.syncTasks(sinceRevision: knownRevision)
                } else {
                    syncResult = .full(revision: nil, records: try await client.listTasks())
                }
                if let delay = timingFaults.delay("ui.refresh") { try? await Task.sleep(for: delay) }
                guard let self, !Task.isCancelled, generation == self.connectionGeneration, !self.isDemo else { return }
                if let info {
                    self.connectionLabel = info.name
                    self.configuredLabel = info.name
                    self.projectPath = info.projectPath ?? ""
                    self.supportsSteer = info.supportsSteer == true
                    self.supportsSteerAfterDone = info.supportsSteerAfterDone == true
                    self.supportsMissionWindow = info.supportsMissionWindow == true
                    self.supportsContinueRun = info.supportsContinueRun == true
                    self.supportsAutoContinue = info.supportsAutoContinue == true
                    self.supportsTaskDetail = info.supportsTaskDetail == true
                    self.supportsPRCards = info.supportsPRCards == true
                    if let mac = info.wakeMAC, MacWaker.magicPacket(mac: mac) != nil, let remote = client as? RemoteClient {
                        UserDefaults.standard.set(mac.lowercased(), forKey: Self.wakeMACKey(remote.endpoint))
                    }
                }
                var tasksChanged = false
                switch syncResult {
                case .unchanged(let rev):
                    self.lastSyncRevision = rev
                case .delta(let rev, let upserted, let removed):
                    self.lastSyncRevision = rev
                    if !upserted.isEmpty || !removed.isEmpty {
                        var byID = self.tasksByID
                        for id in removed { byID.removeValue(forKey: id) }
                        for incoming in upserted {
                            if let existing = byID[incoming.id], existing.updatedAt > incoming.updatedAt {
                                continue
                            }
                            byID[incoming.id] = incoming
                        }
                        for local in self.callChatRecords where byID[local.id] == nil {
                            byID[local.id] = local
                        }
                        let merged = TaskOrder.byCreation(Array(byID.values))
                        if merged != self.tasks {
                            self.tasks = merged
                            self.messages = TaskOrder.messages(of: merged)
                            tasksChanged = true
                        }
                    }
                case .full(let rev, let records):
                    self.lastSyncRevision = rev
                    let held = self.tasks
                    let current = TaskIndex(held.map(\.id))
                    let incoming = records.map { incoming in
                        if let position = current.position(of: incoming.id), held[position].updatedAt > incoming.updatedAt { return held[position] }
                        return incoming
                    }
                    let sent = TaskIndex(incoming.map(\.id))
                    let locals = self.callChatRecords.filter { !sent.contains($0.id) }
                    let merged = TaskOrder.byCreation(incoming + locals)
                    if merged != held {
                        self.tasks = merged
                        self.messages = TaskOrder.messages(of: merged)
                        tasksChanged = true
                    }
                }
                if tasksChanged || !self.voiceRequestIDs.isEmpty {
                    self.tasks.forEach { self.observeResult($0) }
                }
                if !self.isConnected { self.isConnected = true }
                self.releaseNextJob()
                self.drainOutbox()
                self.lastSuccessfulRefreshAt = Date()
                if tasksChanged { self.scheduleTaskCachePersist() }
                if let target = self.answerSpeechTarget, !self.canAnswerQuestion(target) {
                    self.stopListening()
                    self.errorMessage = "음성 답변 취소됨 · 질문 닫힘"
                }
                if self.errorMessage == self.connectionError { self.errorMessage = nil }
                self.connectionError = nil
            } catch {
                guard let self, !Task.isCancelled, generation == self.connectionGeneration else { return }
                self.lastSyncRevision = nil
                self.isConnected = false
                if self.answerSpeechTarget != nil { self.stopListening() }
                self.errorMessage = error.localizedDescription
                self.connectionError = error.localizedDescription
            }
        }
    }

    public func setComposerMode(_ mode: ComposerMode, persist: Bool = true) {
        guard mode != composerMode else { return }
        composerMode = mode
        if persist { voiceDefaults?.set(mode.rawValue, forKey: ComposerMode.setting.key) }
    }

    public var workAgentTitle: String {
        voiceDefaults.map({ ModelPreferences(defaults: $0).coding }) == .claude ? TaskKind.claude.agentTitle : TaskKind.codex.agentTitle
    }

    public func send() {
        send(timingID: UUID())
    }

    public func openWorkPlan() {
        guard canChangeComputer, !isDemo else { return }
        workPlanGoal = WorkPlanCommand.parse(draft) ?? draft
        workPlanDraft = nil; workPlanError = nil; workPlanRequestID = UUID()
        workPlanSuggestion = nil
        showSettings = false
        showMemos = false
        workPlanPhase = .editing
    }

    func suggestWorkPlan(_ text: String, usesVoice: Bool) {
        openWorkPlan()
        guard showWorkPlan else { return }
        workPlanSuggestion = .init(text: text, byVoice: usesVoice, fromCall: sendsCallLine)
        prepareWorkPlan()
    }

    public func answerWorkPlanInConversation() {
        guard let suggestion = workPlanSuggestion, !isSendingWorkPlan else { return }
        let text = suggestion.text, voice = suggestion.byVoice, fromCall = suggestion.fromCall
        closeWorkPlan()
        let panelDraft = draft
        draft = text
        bypassesWorkPlanSuggestion = true
        defer { bypassesWorkPlanSuggestion = false }
        send(timingID: UUID(), usesVoice: voice, keepsComposer: fromCall)
        if fromCall || panelDraft != text { draft = panelDraft }
    }

    public func closeWorkPlan() {
        guard !isSendingWorkPlan else { return }
        workPlanJob?.cancel(); workPlanJob = nil
        workPlanRequestID = UUID(); workPlanPhase = .closed
        workPlanSuggestion = nil
    }

    private func resetWorkPlan() {
        workPlanJob?.cancel(); workPlanJob = nil; workPlanRequestID = UUID()
        workPlanPhase = .closed
        workPlanDraft = nil; workPlanError = nil
        workPlanSuggestion = nil
    }

    public func prepareWorkPlan() {
        guard let client, reachesMac, workPlanPhase == .editing else { return }
        let goal = workPlanGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { workPlanError = "끝낼 일 필요"; return }
        let id = UUID(), generation = connectionGeneration
        workPlanRequestID = id; workPlanPhase = .preparing(id); workPlanError = nil
        workPlanJob = Task { [weak self] in
            do {
                let plan = try await client.prepareWorkPlan(goal)
                try Task.checkCancellation()
                guard let self, self.workPlanPhase == .preparing(id), self.connectionGeneration == generation else { return }
                self.workPlanDraft = plan; self.workPlanPhase = .editing
                if self.workPlanSuggestion?.byVoice == true, self.voiceRepliesEnabled, !self.isListening,
                   !self.isRecordingThought {
                    let line = "\(plan.steps.count)단계로 나눠서 할게요. 시작할까요?" // copy:voice
                    if self.speechOutput?.enqueue(line) == true { self.spokenSentences.send(line) }
                }
            } catch {
                guard let self, self.workPlanPhase == .preparing(id), self.connectionGeneration == generation else { return }
                self.workPlanPhase = .editing; self.workPlanError = error.localizedDescription
            }
        }
    }

    public func startWorkPlan() {
        guard let client, reachesMac, workPlanPhase == .editing, var plan = workPlanDraft else { return }
        plan.goal = workPlanGoal
        do { try plan.validate() } catch { workPlanError = error.localizedDescription; return }
        if let issue = plan.codingIssue { workPlanError = issue; return }
        let folder = projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !plan.codingSteps.isEmpty, folder.isEmpty { workPlanError = Self.workPlanFolderNeeded; return }
        var request = TaskRequest(requestID: workPlanRequestID, kind: .workPlan, prompt: plan.goal, target: "Darvis")
        request.workPlan = plan
        if !plan.codingSteps.isEmpty { request.projectPath = folder }
        let submission = request, generation = connectionGeneration
        workPlanPhase = .sending; workPlanError = nil
        workPlanJob = Task { [weak self] in
            do {
                let record = try await client.submit(submission)
                guard let self, self.connectionGeneration == generation else { return }
                self.upsertTask(record)
                self.lastSubmittedTaskID = record.id; self.workPlanPhase = .closed
                self.workPlanDraft = nil
                if self.draft == submission.prompt || WorkPlanCommand.parse(self.draft) == submission.prompt { self.draft = "" }
                if let suggested = self.workPlanSuggestion?.text, self.draft == suggested { self.draft = "" }
                self.workPlanSuggestion = nil
                self.refresh()
            } catch {
                guard let self, self.connectionGeneration == generation else { return }
                self.workPlanPhase = .editing; self.workPlanError = error.localizedDescription
            }
        }
    }

    static let workPlanFolderNeeded = "코딩 단계 프로젝트 폴더 필요 · 입력창에서 폴더 고르기"
    var workPlanCodingAgent: CodingAgent { voiceDefaults.map { ModelPreferences(defaults: $0).coding } ?? .codex }

    public func resumeWorkPlan(task: TaskRecord) {
        guard task.kind == .workPlan, [.failed, .cancelled, .unknown].contains(task.status),
              recoveringTaskID == nil, reachesMac, let client else { return }
        runRecovery(task.id) { try await client.resumeWorkPlan(task.id, generation: task.generation) }
    }

    private func noteTaskChanges(from oldValue: [TaskRecord]) {
        noteApprovalsShown()
        noteHapticChanges(from: oldValue)
        if !stoppedRequests.isEmpty {
            for record in tasks where stoppedRequests.contains(record.requestID) && !record.status.isTerminal && !isCancelling(record.id) {
                cancel(task: record)
            }
        }
        if !callJobs.jobs.isEmpty {
            let taskIndex = TaskIndex(tasks.map(\.id))
            var byRequestID: [UUID: Int]?
            var matchedIndices: [Int] = []
            var seenIndices = Set<Int>()
            for job in callJobs.jobs {
                if let tid = job.taskID, let idx = taskIndex.position(of: tid) {
                    if seenIndices.insert(idx).inserted { matchedIndices.append(idx) }
                } else if let rid = job.requestID {
                    if byRequestID == nil {
                        var map: [UUID: Int] = [:]
                        map.reserveCapacity(tasks.count)
                        for (idx, record) in tasks.enumerated() where map[record.requestID] == nil { map[record.requestID] = idx }
                        byRequestID = map
                    }
                    if let idx = byRequestID?[rid], seenIndices.insert(idx).inserted { matchedIndices.append(idx) }
                }
            }
            matchedIndices.sort()
            for idx in matchedIndices {
                let record = tasks[idx]
                if let job = callJobs.job(for: record),
                   job.state == .cancelled,
                   !record.status.isTerminal,
                   !isCancelling(record.id) {
                    cancel(task: record)
                }
                if callJobs.apply(record) {
                    if let job = callJobs.job(for: record) {
                        persistCallJob(job.id, phase: job.state.rawValue)
                    }
                    for queued in callJobs.jobs where queued.state == .queued {
                        persistCallJob(queued.id, phase: "queued")
                    }
                }
                if let job = callJobs.job(for: record), CallJobDelivery.shouldSend(job) {
                    deliverCallResult(job.id)
                }
            }
        }
        releaseNextJob()
        guard let last = tasks.last, last.status == .completed else { return }
        if !oldValue.isEmpty {
            let previousStatus = oldValue.last?.id == last.id ? oldValue.last?.status : oldValue.first(where: { $0.id == last.id })?.status
            if previousStatus != .completed { unseenResultTaskID = last.id }
        }
        guard last.id != settledDoneTaskID, last.id != doneSettleTaskID else { return }
        doneSettle?.cancel()
        doneSettleTaskID = last.id
        let id = last.id
        let delay = max(0, Self.doneDisplaySeconds - Date().timeIntervalSince(last.updatedAt))
        doneSettle = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self, self.doneSettleTaskID == id else { return }
            self.settledDoneTaskID = id
        }
    }

    @ObservationIgnored private var feltRequests: Set<UUID> = []
    @ObservationIgnored private var feltAnswers: Set<UUID> = []

    private func noteHapticChanges(from oldValue: [TaskRecord]) {
        guard !isDemo, PhoneHaptics.sink != nil else { return }
        let before = TaskIndex(oldValue.map(\.id), firstWins: false)
        var warn = false, answered = false
        for task in tasks {
            let old = before.position(of: task.id).map { oldValue[$0] }
            let request = task.status == .awaitingApproval ? task.pendingApproval?.id
                : task.status == .awaitingInput ? task.pendingInput?.id : nil
            if let request, feltRequests.insert(request).inserted, !oldValue.isEmpty { warn = true }
            if Self.hasAnswerText(task), feltAnswers.insert(task.id).inserted, let old, !Self.hasAnswerText(old) { answered = true }
        }
        if warn { PhoneHaptics.play(.attention) } else if answered { PhoneHaptics.play(.firstAnswer) }
    }

    private static func hasAnswerText(_ task: TaskRecord) -> Bool {
        !(task.result ?? "").isEmpty || task.messages.contains { $0.role == .assistant && !$0.text.isEmpty }
    }

    public func showRestartWarning(_ line: String) {
        showTimed(line, in: \.restartWarning, clearedBy: \.restartWarningClear, after: .seconds(restartWarningSeconds))
    }

    func showTimed(_ line: String, in notice: ReferenceWritableKeyPath<DarvisViewModel, String?>,
                   clearedBy clear: ReferenceWritableKeyPath<DarvisViewModel, Task<Void, Never>?>, after delay: Duration) {
        self[keyPath: notice] = line
        self[keyPath: clear]?.cancel()
        self[keyPath: clear] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?[keyPath: notice] = nil
        }
    }
    @ObservationIgnored var heldAnswers: [UUID: Set<UUID>] = [:]

    @ObservationIgnored package var beforeApprovalDecision: ((TaskRecord, CodexApprovalDecision) -> Void)?
    @ObservationIgnored package var approvalDecisionFailed: ((TaskRecord) -> Void)?
    @ObservationIgnored package internal(set) var approvalShownAt: [UUID: Date] = [:]

    @ObservationIgnored var stoppedRequests: Set<UUID> = []

}
