import SwiftUI
import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

struct DarvisMacApp: App {
    @NSApplicationDelegateAdaptor(DarvisAppDelegate.self) private var appDelegate
    @State private var didSetUp = false
    @State var previewWindow: NSWindow?
    @State var model = DarvisViewModel()
    @State private var store: TaskStore?
    @State var host: HostClient?
    @State var sharing = HostSharing()
    @State private var voiceShortcut: PushToTalkShortcut?
    @State var shortcutAvailable = false
    @State var notchPanel = NotchPanelController()
    @State private var taskUpdates = MacTaskUpdates()
    @State private var prFollow: TaskPRFollowWatch?
    @State private var bluey: BlueyOverlayController?
    @State private var stopShortcut: BlueyStopShortcut?
    @State var decisionPings: DecisionPingCenter?

    init() {
        MachineMigration.run()
        if DarvisProfile.isGuest { GuestDefaults.register() }
    }

    func setUp() async {
        guard !didSetUp else { return }
        didSetUp = true
        appDelegate.onReopen = { showConversation() }
        appDelegate.onTerminate = { [model] in model.callJobs.closePersistence() }
        if await runDebugMode(earlyModes) { return }
        if await runFolderMode() { return }
        if await runDebugMode(debugModes) { return }
        AppUpdater.shared.start()
        DarvisCharacterAssets.prewarm()
        do {
            let directory = DarvisProfile.supportDirectory
            let workers: WorkerLedger?
            do { workers = try WorkerLedger(directory: directory) }
            catch let locked as WorkerLedger.Locked { throw locked }
            catch { workers = nil }
            let stopped = await workers?.sweep() ?? []
            let newStore = try TaskStore(directory: directory, exclusive: true, stoppedWorkers: Set(stopped.map(\.task)))
            store = newStore
            do { try ChromeBridgeKey.current.publish() }
            catch { NSLog("Darvis Chrome: bridge key not written: %@", error.localizedDescription) }
            let guest = DarvisProfile.isGuest
            let (codexURL, claudeURL): (URL?, URL?) = guest ? await locateGuestAgents() : (
                AgentExecutables.installed("codex") ?? (RemoteAgentConfig.isEnabled() ? RemoteAgentConfig.virtualExecutable(for: .codex) : nil),
                AgentExecutables.installed("claude") ?? (RemoteAgentConfig.isEnabled() ? RemoteAgentConfig.virtualExecutable(for: .claude) : nil)
            )
            let conversationExecutable = codexURL
            let memory = ConversationMemory(directory: directory)
            DarvisSoul.installDefaults()
            let estate = EstateServices.make(guest: guest, directory: directory)
            let memoryProvider = MemoryProviders.make(estate: estate, directory: directory)
            memoryProvider.start(memory: memory)
            let missions = MissionLauncher()
            let overlay = BlueyOverlayController(isSpeaking: { [model] in model.isSpeaking })
            let screenLease = ScreenInputLease(humanQuietPeriod: .seconds(10), requiresWatch: true)
            HumanPresenceWatch(lease: screenLease).start(SystemHumanPresenceSource())
            let presence = SystemMacPresenceDriver()
            HostTodayEvents.bind(presence)
            let computer = ComputerControl(driver: SystemComputerDriver(), presence: presence, lease: screenLease)
            computer.setPresenter(overlay)
            DictationTyper.install(model: model, computer: computer)
            RedlineController.shared.configure(base: directory, model: model, computer: computer)
            if LaunchMode.isPlain { _ = RedlineHotKey.shared.install() }
            RunningSessionsController.shared.configure(model: model, openTask: { [notchPanel] id in notchPanel.openTask(id) },
                                                        showConversation: { [notchPanel] in notchPanel.openConversation() })
            if LaunchMode.isPlain { _ = RunningSessionsController.shared.installHotKey() }
            SystemMomentProbes.shared.start()
            bluey = overlay
            model.spokenSentences.listen("caption") { [weak overlay] sentence in overlay?.showCaption(sentence) }
            let ownProfile = DarvisProfile.newUser
            let guestProfile = ownProfile ? GuestProfileStore(directory: directory) : nil
            guestProfile?.warm()
            let profile: (any ConversationProfileSource)? = guestProfile
            let routineHost = LateRoutineHost(store: newStore)
            let routineScheduler: RoutineScheduler? = guest ? nil : RoutineScheduler(
                store: RoutineStore(directory: directory), host: routineHost.host,
                run: { routine, onTask in
                    await RoutineExecutor(host: routineHost.host, usage: { UsageBoard.shared.snapshot }).run(routine, onTask: onTask)
                },
                deliver: { [model] routine, text in
                    await MainActor.run {
                        if routine.delivery == .callWindow, CallWindowController.shared.isOpen { model.showCallNotice(text) }
                        else { model.showPointingNotice(text); notchPanel.reveal() }
                        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
                    }
                })
            let goalHeartbeat: GoalHeartbeat? = guest ? nil : GoalHeartbeat(
                store: GoalStore(directory: directory),
                skip: { GoalHeartbeat.usageSkip(UsageBoard.shared.snapshot, conversation: ModelPreferences.current.conversation, now: Date()) },
                run: { request, onTask in await RoutineExecutor(host: routineHost.host).follow(request, onTask: onTask) },
                deliver: { [model] _, text in
                    await MainActor.run {
                        if CallWindowController.shared.isOpen { model.showCallNotice(text) }
                        else { model.showPointingNotice(text); notchPanel.reveal() }
                        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
                    }
                })
            let eventTriggers: EventTriggers? = routineScheduler.map { EventTriggers(scheduler: $0, sources: .live) }
            let waitClient = LateHostClient()
            let waitFollow = LatePRFollow()
            let agentWaits: AgentWaitWatch? = guest ? nil : AgentWaitWatch(store: AgentWaitStore(directory: directory), host: .live(
                store: newStore, client: { waitClient.value }, run: { command, timeout in await ChildProcess.executeLocal(command, timeout: timeout) },
                notify: { [model] text in await MainActor.run { model.showPointingNotice(text); notchPanel.reveal() } },
                delivered: { await waitFollow.records }))
            let dasksReport: DasksReportWatch? = guest ? nil : DasksReportWatch(
                store: DasksWatchStore(directory: directory),
                read: { AgentWork.enabled ? try? await DasksBoardClient().cards() : nil },
                post: { id, text, line in await waitClient.value?.appendNote(id, text: text, messageID: line) ?? false },
                notify: { [model] text in
                    await MainActor.run {
                        if CallWindowController.shared.isOpen { model.showCallNotice(text) }
                        else { model.showPointingNotice(text); notchPanel.reveal() }
                        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
                    }
                    await DasksReportBanner.post(text)
                })
            let dispatcher = guest ? nil : CodingDispatcher(available: codexURL != nil || claudeURL != nil)
            let externalAgents: (any ExternalAgentControlling)? = guest ? nil : LiveExternalAgentController(computer: computer)
            dispatcher?.setBots(model.callJobs.botCatalog)
            let diagrams = guest ? nil : CanvasDiagramBoard.shared
            diagrams?.bind(newStore) { id in await MainActor.run { LivePagesSetup.pages().contains { $0.id == id } } }
            diagrams?.setBots(model.callJobs.botCatalog)
            model.callJobs.onCatalogChange = { [dispatcher] catalog in dispatcher?.setBots(catalog); diagrams?.setBots(catalog) }
            let darvisSelf: DarvisSelfCore? = guest ? nil : {
                let first: DarvisSelfEngine = ModelPreferences.current.conversation == .claude ? .claude : .gpt
                let store = DarvisSelfStore(file: directory.appendingPathComponent(DarvisSelfStore.fileName),
                                            defaultPrimary: DarvisSelfPreset(engine: first),
                                            defaultFallbacks: [DarvisSelfPreset(engine: first == .gpt ? .claude : .gpt)])
                return DarvisSelfCore(store: store, usage: { UsageBoard.shared.snapshot }, material: { [goalHeartbeat] in
                    let records = await newStore.all()
                    let goals = (await goalHeartbeat?.goals() ?? []).filter { $0.status == .active }.map { $0.line() }
                    return DarvisSelfMaterial(openWork: DarvisSelfMaterial.openWork(records), goals: goals, turns: DarvisSelfMaterial.turns(records))
                })
            }()
            let syncDasks: @Sendable (URL, [String]) async -> Void = { board, keys in
                await DasksTurnsModel.shared.syncExternalAnswers(keys, board: board)
            }
            let onDasksBoardWrite: (@Sendable (URL, [String]) async -> Void)? = guest ? nil : syncDasks
            let tools = ConversationTools(memory: memory, memoryProvider: memoryProvider, recall: { query in
                ConversationTools.recallConversations(query: query, in: await newStore.all())
            }, workRecall: { query in await estate.workRecall(query) },
               missions: missions, computer: computer,
               settings: VoiceSettings.registry(model: model, guest: guest),
               profile: profile, routines: routineScheduler, triggers: eventTriggers,
               pages: LivePagesSetup.start(directory: directory, guest: guest), waits: agentWaits, goals: goalHeartbeat, darvisSelf: darvisSelf,
               onDasksBoardWrite: onDasksBoardWrite,
               dasksWatches: dasksReport,
               dispatcher: dispatcher, externalAgents: externalAgents, diagrams: diagrams)
            let makeCodex: (URL) -> CodexConversationServer = { executable in
                let launch = CodexConversationServer.chatLaunch()
                return CodexConversationServer(executable: executable, tools: tools, environment: launch.environment, extraConfig: launch.extraConfig)
            }
            let makeClaude: (URL) -> ClaudeConversation = {
                ClaudeConversation(executable: $0, tools: tools, workingDirectory: directory.appendingPathComponent("claude-conversation", isDirectory: true),
                                   logDirectory: directory, environment: ClaudeConversation.chatEnvironment(), persistsSessions: !guest)
            }
            if guest {
                GuestEngineSlots.shared.configure(makeCodex: makeCodex, makeClaude: makeClaude)
                GuestEngineSlots.shared.adopt(codex: codexURL, claude: claudeURL)
            }
            let conversationServer = guest ? nil : conversationExecutable.map(makeCodex)
            #if canImport(SQLite3)
            do {
                try await model.callJobs.configurePersistence(taskStore: newStore) {
                    try CallJobSQLiteLog.migrationRows(directory: directory)
                }
                model.resumeCallJobs()
            } catch {
                model.showCallNotice(model.callJobs.persistenceError ?? "작업 저장소 열기 실패 · Darvis 다시 실행")
            }
            #endif
            if let conversationServer {
                model.steerLiveTurn = { text, record in await conversationServer.steerLiveTurn(text: text, record: record) }
            }
            let ds4Conversation = DS4Conversation(tools: tools); if estate.hasStudio { Task.detached { await ds4Conversation.warmUp() } }
            let claudeConversation = guest ? nil : claudeURL.map(makeClaude)
            let localAgyURL = guest ? nil : AgentExecutables.installed("agy")
            let agyURL = localAgyURL ?? (!guest && RemoteAgentConfig.isEnabled() ? RemoteAgentConfig.virtualExecutable(for: .antigravity) : nil)
            let antigravityConversation = agyURL.map {
                AntigravityConversation(executable: $0, localFallbackExecutable: localAgyURL, tools: tools,
                                        workingDirectory: directory.appendingPathComponent("antigravity-conversation", isDirectory: true),
                                        logDirectory: directory, environment: AntigravityConversation.chatEnvironment(), persistsSessions: !guest)
            }
            let agentConnect = AgentConnectModel.shared
            let keyStore = agentConnect.store, keyTransport = agentConnect.transport, keyDefaults = agentConnect.defaults
            let engineChoices = ConversationModelChoice()
            let respond: LocalConversation.Responder = { prompt, context, chain, progress in
                let deep = ModelPreferences.deepReasoning.value()
                let turnPick = ConversationTurn.pick
                let gptPicked = ConversationModelPick.effort(for: .gpt, turn: turnPick), claudePicked = ConversationModelPick.effort(for: .claude, turn: turnPick)
                let antigravityPicked = ConversationModelPick.effort(for: .antigravity, turn: turnPick)
                let gptEffort = ConversationPrompting.effort(for: prompt, chosen: gptPicked, deep: deep)
                let claudeEffort = ConversationPrompting.effort(for: prompt, chosen: claudePicked, deep: deep)
                let antigravityEffort = ConversationPrompting.effort(for: prompt, chosen: antigravityPicked, deep: deep)
                let gptModel = ConversationModelPick.model(for: .gpt, turn: turnPick), claudeModel = ConversationModelPick.model(for: .claude, turn: turnPick)
                let antigravityModel = ConversationModelPick.model(for: .antigravity, turn: turnPick)
                let gptEffortPicked = gptPicked != nil, claudeEffortPicked = claudePicked != nil, antigravityEffortPicked = antigravityPicked != nil
                let voice = ConversationTurn.spoken
                let preferences = ModelPreferences.current
                let (engine, perConversation) = MainConversationRoute.engine(choices: engineChoices, chain: chain, context: context,
                                                                             settings: preferences.conversation)
                let named = ConversationTurn.turnEngine != nil
                let result = try await MainConversationRoute.turn(engine: engine, prompt: prompt, history: context, chain: chain, keyEngine: { provider in
                    APIKeyConversation(provider: provider, store: keyStore, transport: keyTransport, defaults: keyDefaults)
                }) { choice in
                if guest {
                    ConversationAnswer.requested(choice.rawValue)
                    var engines: [ModelPreferences.Conversation: GuestConversation.SessionEngine] = [:]
                    if let codexServer = GuestEngineSlots.shared.codex {
                        engines[.gpt] = { key, prompt, history, catchUp, accepted, onDelta in
                            let text = try await codexServer.turn(chain: key, prompt: prompt, history: history, effort: gptEffort, voice: voice, catchUp: catchUp, model: gptModel, onAccepted: accepted, onDelta: onDelta)
                            ConversationAnswer.answered("gpt")
                            return text
                        }
                    }
                    if let claudeConversation = GuestEngineSlots.shared.claude {
                        engines[.claude] = { key, prompt, history, catchUp, accepted, onDelta in
                            let text = try await claudeConversation.turn(chain: key, prompt: prompt, history: history, effort: claudeEffort, voice: voice, catchUp: catchUp, model: claudeModel, onAccepted: accepted, onDelta: onDelta)
                            ConversationAnswer.answered("claude")
                            return text
                        }
                    }
                    let (order, explicit) = ConversationModelChoice.sessionOrder(
                        choice: choice, perConversation: perConversation, settingsOrder: preferences.conversationOrder,
                        settingsStored: UserDefaults.standard.string(forKey: ModelPreferences.conversationKey) != nil)
                    if named {
                        guard let only = engines[choice] else { throw DarvisError.unsupported(AlexConversation.missing(choice)) }
                        engines = [choice: only]
                    }
                    return try await GuestConversation.chainTurn(chain: chain, prompt: prompt, history: context,
                                                                 preferred: named ? [choice] : order, explicitChoice: named || explicit,
                                                                 engines: engines, availability: AgentAvailability.current, onDelta: progress)
                }
                ConversationAnswer.requested(choice.rawValue)
                let selfActive = darvisSelf != nil && DarvisSelfCore.enabledSetting.value()
                var selfEngines: [DarvisSelfEngine: DarvisSelfCore.Engine] = [:]
                if let server = conversationServer {
                    selfEngines[.gpt] = { preset, key, prompt, history, catchUp, accepted, onDelta in
                        let text = try await server.turn(chain: key, prompt: prompt, history: history, effort: gptEffortPicked ? gptEffort : preset.effort(base: gptEffort), voice: voice,
                                                         catchUp: catchUp, model: preset.model ?? gptModel, onAccepted: accepted, onDelta: onDelta)
                        ConversationAnswer.answered("gpt")
                        return text
                    }
                }
                if let claude = claudeConversation {
                    selfEngines[.claude] = { preset, key, prompt, history, catchUp, accepted, onDelta in
                        let text = try await claude.turn(chain: key, prompt: prompt, history: history, effort: claudeEffortPicked ? claudeEffort : preset.effort(base: claudeEffort), voice: voice,
                                                         catchUp: catchUp, model: preset.model ?? claudeModel, onAccepted: accepted, onDelta: onDelta)
                        ConversationAnswer.answered("claude")
                        return text
                    }
                }
                let fixedSelfEngines = selfEngines
                let selfTokens: DarvisSelfCore.Tokens = { engine, key in
                    engine == .gpt ? await conversationServer?.contextTokens(chain: key)
                        : await claudeConversation?.contextTokens(chain: key)
                }
                let localHistory: @Sendable () async -> [ConversationMessage] = {
                    guard selfActive else { return context }
                    let since = await darvisSelf?.contextResetAt()
                    return DS4Conversation.historyWithRecent(context, records: await newStore.all(), since: since)
                }
                let manuallyPicked = named || (perConversation && engineChoices.picked(chain))
                if CortexConfig.autoRouteEnabled(), !manuallyPicked, choice != .local, choice != .antigravity {
                    let turnID = ConversationTurn.id ?? UUID()
                    let screenTurn = DarvisSelfCore.isScreenTurn(prompt)
                    let connectors = CortexSwarmOrchestrator.Connectors(
                        local: { onDelta in
                            ConversationAnswer.answered("local")
                            let history = await localHistory()
                            let escalated = LocalEscalationFlag()
                            let reply = try await ds4Conversation.turn(prompt: prompt, history: history, onDelta: onDelta) { p, h, d in
                                await escalated.mark()
                                let isScreen = DarvisSelfCore.isScreenTurn(p) || DS4Conversation.escalatedForScreen
                                if let darvisSelf, selfActive {
                                    return try await darvisSelf.turn(
                                        prompt: p, turnID: turnID, screen: isScreen,
                                        preferred: DarvisSelfPreset(engine: .gpt, model: isScreen ? (gptModel ?? DarvisSelfCore.screenPreset.model) : gptModel),
                                        engines: fixedSelfEngines, tokens: selfTokens, onDelta: d
                                    )
                                }
                                if let server = conversationServer {
                                    ConversationAnswer.answered("gpt")
                                    let model = gptModel ?? (isScreen ? DarvisSelfCore.screenPreset.model : nil)
                                    return try await server.turn(chain: chain, prompt: p, history: h, effort: gptEffort, voice: voice, model: model, onDelta: d)
                                }
                                throw DarvisError.unsupported(AlexConversation.studioFailed)
                            }
                            if await !escalated.value, let darvisSelf, selfActive {
                                await darvisSelf.noteExternalTurn(turnID: turnID, engine: .local)
                            }
                            return reply
                        },
                        claude: claudeConversation.map { claude in
                            { modelID, effort, onDelta in
                                let chosenEffort = claudeEffortPicked ? claudeEffort : effort
                                if let darvisSelf, selfActive {
                                    return try await darvisSelf.turn(
                                        prompt: prompt, turnID: turnID, screen: screenTurn,
                                        preferred: DarvisSelfPreset(engine: .claude, model: modelID, effort: chosenEffort),
                                        engines: fixedSelfEngines, tokens: selfTokens, onDelta: onDelta
                                    )
                                }
                                ConversationAnswer.answered("claude")
                                return try await claude.turn(chain: chain, prompt: prompt, history: context, effort: chosenEffort, voice: voice, model: modelID, onDelta: onDelta)
                            }
                        },
                        codex: conversationServer.map { server in
                            { modelID, effort, onDelta in
                                let chosenEffort = gptEffortPicked ? gptEffort : effort
                                if let darvisSelf, selfActive {
                                    return try await darvisSelf.turn(
                                        prompt: prompt, turnID: turnID, screen: screenTurn,
                                        preferred: DarvisSelfPreset(engine: .gpt, model: modelID, effort: chosenEffort),
                                        engines: fixedSelfEngines, tokens: selfTokens, onDelta: onDelta
                                    )
                                }
                                ConversationAnswer.answered("gpt")
                                return try await server.turn(chain: chain, prompt: prompt, history: context, effort: chosenEffort, voice: voice, model: modelID, onDelta: onDelta)
                            }
                        },
                        antigravity: antigravityConversation.map { agy in
                            { modelID, effort, onDelta in
                                let chosenEffort = antigravityEffortPicked ? antigravityEffort : effort
                                ConversationAnswer.answered("antigravity")
                                let reply = try await agy.turn(
                                    chain: chain, prompt: prompt, history: context,
                                    effort: chosenEffort, voice: voice, model: modelID ?? antigravityModel, onDelta: onDelta)
                                if let darvisSelf, selfActive {
                                    await darvisSelf.noteExternalTurn(turnID: turnID, engine: .antigravity)
                                }
                                return reply
                            }
                        }
                    )
                    let orchestrator = CortexSwarmOrchestrator(connectors: connectors)
                    if let answer = try await orchestrator.turn(
                        prompt: prompt,
                        hasImages: !ConversationTurn.attachments.isEmpty,
                        voice: voice,
                        onDelta: progress
                    ) {
                        return answer
                    }
                }
                if let darvisSelf, choice != .local, choice != .antigravity, selfActive {
                    let picked: DarvisSelfEngine? = !named && perConversation && engineChoices.picked(chain) ? DarvisSelfEngine(choice) : nil
                    return try await darvisSelf.turn(prompt: prompt, turnID: ConversationTurn.id ?? UUID(),
                                                     named: named ? DarvisSelfEngine(choice) : nil,
                                                     screen: DarvisSelfCore.isScreenTurn(prompt),
                                                     preferred: picked.map { DarvisSelfPreset(engine: $0, model: $0 == .gpt ? gptModel : claudeModel) },
                                                     engines: fixedSelfEngines,
                                                     tokens: selfTokens, onDelta: progress)
                }
                if choice != .claude && choice != .antigravity, !named { ConversationAnswer.answered("local") }
                let gptSession: GuestConversation.SessionEngine? = conversationServer.map { server in
                    { key, prompt, history, catchUp, accepted, onDelta in
                        let isScreen = DarvisSelfCore.isScreenTurn(prompt) || DS4Conversation.escalatedForScreen
                        let model = gptModel ?? (isScreen ? DarvisSelfCore.screenPreset.model : nil)
                        let text = try await server.turn(chain: key, prompt: prompt, history: history, effort: gptEffort, voice: voice, catchUp: catchUp, model: model, onAccepted: accepted, onDelta: onDelta)
                        ConversationAnswer.answered("gpt")
                        return text
                    }
                }
                let claudeSession: GuestConversation.SessionEngine? = claudeConversation.map { claude in
                    { key, prompt, history, catchUp, accepted, onDelta in
                        let text = try await claude.turn(chain: key, prompt: prompt, history: history, effort: claudeEffort, voice: voice, catchUp: catchUp, model: claudeModel, onAccepted: accepted, onDelta: onDelta)
                        ConversationAnswer.answered("claude")
                        return text
                    }
                }
                let antigravitySession: GuestConversation.SessionEngine? = antigravityConversation.map { agy in
                    { key, prompt, history, catchUp, accepted, onDelta in
                        let text = try await agy.turn(chain: key, prompt: prompt, history: history, effort: antigravityEffort, voice: voice, catchUp: catchUp, model: antigravityModel, onAccepted: accepted, onDelta: onDelta)
                        ConversationAnswer.answered("antigravity")
                        return text
                    }
                }
                let directHistory = choice == .local ? await localHistory() : context
                let directReply = try await AlexConversation.turn(chain: chain, prompt: prompt, history: directHistory, choice: choice,
                                                                   gpt: gptSession, claude: claudeSession, antigravity: antigravitySession,
                                                                   ds4: ds4Conversation, named: named, onDelta: progress)
                if let darvisSelf, selfActive, let turnID = ConversationTurn.id {
                    let answeredModel = ConversationAnswer.current?.source?.model
                    let externalEngine: ModelPreferences.Conversation? = switch answeredModel {
                    case "local": .local
                    case "antigravity": .antigravity
                    default: nil
                    }
                    await darvisSelf.noteExternalTurn(turnID: turnID, engine: externalEngine)
                }
                return directReply
                }
                if engine.agentProvider != nil, let darvisSelf, DarvisSelfCore.enabledSetting.value(), let turnID = ConversationTurn.id {
                    await darvisSelf.noteExternalTurn(turnID: turnID, engine: nil)
                }
                return result
            }
            let conversation = LocalConversation(responder: respond, fastIntents: .system(
                log: ProcessLog(directory: directory, name: "fast-intents"), stopWatch: { computer.stopWatch() }, lease: computer.screenLease),
                begin: { chain in
                    if ConversationTurn.interactive, let submitted = ConversationTurn.submittedAt {
                        computer.screenLease.clearHumanHold(submittedAt: submitted)
                    }
                    if let pick = ConversationTurn.pick, let picked = pick.pickedEngine,
                       !engineChoices.isSupersededPhonePick(picked, pickedAt: pick.enginePickedAt, for: chain),
                       engineChoices.stored(chain) != picked || !engineChoices.picked(chain) {
                        engineChoices.choose(picked, for: chain, at: pick.enginePickedAt ?? Date())
                    }
                    engineChoices.bind(chain: chain, firstTurn: ConversationTurn.id == chain, requested: ConversationTurn.startEngine,
                                       settings: ModelPreferences.current.conversation)
                })
            let selectedProject = ProjectSelection.restore()
            let brief = EngineWriters(claudeExecutable: claudeURL, codexExecutable: codexURL, directory: directory, name: "agent-brief", guest: guest)
            let briefWriter: AgentBrief.Writer = { system, input, images in
                try await brief.answer(.chosenOnly, none: DarvisError.unsupported("지시서 쓸 모델 없음 · Codex나 Claude Code 로그인 확인"), system, input, images)
            }
            let client = HostClient(store: newStore, codexExecutable: codexURL, allowedProjects: selectedProject.map { [$0] } ?? [], claudeExecutable: claudeURL,
                                    conversation: conversation, approvalDirectory: DarvisProfile.supportDirectory, briefWriter: briefWriter,
                                    screenContext: { await AgentBrief.screenContext(chromePortName: ChromeTabReader.portName) },
                                    moment: MomentContext(probes: SystemMomentProbes.shared), workers: workers,
                                    teamRun: { TeamRun.setting.value() },
                                    planUsage: { UsageBoard.shared.snapshot })
            missions.bind(client)
            dispatcher?.bind(client)
            host = client
            let initialUsageRead: Task<Void, Never>? = LaunchMode.isPlain
                ? UsageLive.start(codex: codexURL, claude: claudeURL, client: client) : nil
            if LaunchMode.isPlain {
                Task {
                    await client.resumeReceived()
                    await initialUsageRead?.value
                    await client.resumeCrossReviews()
                    await client.resumeTeamRuns()
                    await client.checkFanIn()
                }
            }
            notchPanel.onFanInShown = { turn in Task { await client.fanInShown(turn) } }
            notchPanel.onCompareShown = { group in Task { await client.compareShown(group) } }
            notchPanel.onSpotAnswer = { id, answer in Task { await client.answerSpot(id, answer: answer) } }
            routineHost.bind(client)
            if LaunchMode.isPlain { SecureForm.presenter = SecureFormWindowController() }
            waitClient.bind(client)
            if let agentWaits, LaunchMode.isPlain { Task { await agentWaits.launch(); await agentWaits.start() } }
            if let dasksReport, LaunchMode.isPlain { Task { await DasksReportBanner.prepare(); await dasksReport.start() } }
            if !guest, LaunchMode.isPlain {
                let watch = SignalWatch(store: SignalWatchStore(directory: directory), tasks: { await newStore.all() },
                                        traces: { TraceRecorder.shared.isEnabled ? TraceRecorder.shared.directory : nil },
                                        board: .client { DasksBoardClient() })
                Task { await watch.start() }
            }
            if let routineScheduler, LaunchMode.isPlain {
                RoutineCenter.shared.scheduler = routineScheduler
                RoutineCenter.shared.openTask = { [weak panel = notchPanel] id in panel?.openTask(id) }
                let watcher = eventTriggers.map { TriggerWatcher(triggers: $0) }
                TriggerCenter.shared.triggers = eventTriggers
                TriggerCenter.shared.watcher = watcher
                GoalCenter.shared.heartbeat = goalHeartbeat
                RoutineTicker.shared.start(routineScheduler, goals: goalHeartbeat, then: { watcher?.start() })
            }
            model.offersConversationEngines = true
            model.keyEngineConnected = { agentConnect.isConnected($0) }
            model.configure(client: client, label: Host.current().localizedName ?? "이 Mac", projectPath: selectedProject?.path ?? "")
            taskUpdates.start(model: model, host: client)
            if LaunchMode.isPlain {
                let follow = TaskPRFollowWatch(run: { command, timeout in await ChildProcess.executeLocal(command, timeout: timeout) },
                                               store: PRFollowStore(directory: directory))
                let commentLog = PRCommentSendLog(directory: directory)
                follow.tasks = { [model] in model.tasks }
                follow.steer = { id, text, note in _ = try await client.steer(id, text: text, requestID: note) }
                follow.onChange = { [model, weak follow] in if let follow { model.prFollows = follow.summaries() } }
                model.decidePRFollow = { [weak follow] id, send in if send { follow?.approve(id) } else { follow?.refuse(id) } }
                model.prLineRoute = { [weak follow] target in follow?.route(target) ?? .none }
                model.postPRLineComment = { line, words in
                    await PRLineLocate.postComment(line, words: words, gh: GitHubCLI.locateGH(),
                                                   run: { command, timeout in await ChildProcess.executeLocal(command, timeout: timeout) }, log: commentLog)
                }
                model.onPRLineOffer = { notchPanel.reveal() }
                follow.start()
                prFollow = follow
                waitFollow.watch = follow
                PlateOfferLive.start(follow: follow, client: client, run: { command, timeout in await ChildProcess.executeLocal(command, timeout: timeout) })
            }
            if LaunchMode.isPlain { decisionPings = DecisionPingLive.start(open: { showDasksCard($0) }) }
            if LaunchMode.isPlain {
                let openGoals: @MainActor (UUID?) -> Void = { [model] goalID in
                    GoalCenter.shared.focusedGoalID = goalID
                    model.openSettings(page: .routines)
                    notchPanel.showSettings()
                    NSApp.activate(ignoringOtherApps: true)
                }
                notchPanel.onOpenDasks = { showDasksCard($0) }
                notchPanel.onOpenGoals = openGoals
                HomeDeckLive.start(open: { showDasksCard($0) }, openGoals: { openGoals(nil) })
            }
            if LaunchMode.isPlain { KeepAwakeLive.start(model: model) }
            if LaunchMode.isPlain { AutoContinueTicker.shared.start(client) }
            let cortexVoice = CortexSpeechGenerator()
            let rawQwenVoice = FallbackSpeechGenerator(primary: cortexVoice, fallback: MachineQwenGenerator(),
                                                       primaryAvailable: { cortexVoice.isAvailable })
            let qwenVoice = CachingSpeechGenerator(
                inner: rawQwenVoice,
                cache: .shared,
                voiceKey: { cortexVoice.isAvailable ? cortexVoice.voiceKey : "qwen" }
            )
            let systemVoice = SystemVoiceGenerator(), cloudVoice = CloudVoiceGenerator()
            HostSpeech.shared.currentGenerator = {
                switch UserDefaults.standard.string(forKey: ReplyVoices.key("ko-KR")) ?? "" {
                case CloudVoice.voiceID where CloudVoice.current() != nil: return cloudVoice
                case QwenSpeechOutput.voiceID where !guest: return qwenVoice
                case ReplyVoices.system: return systemVoice
                case "": return CortexConfig.isEnabled() && !guest ? qwenVoice : nil
                default: return nil
                }
            }
            if LaunchMode.isPlain, !DarvisProfile.isGuest { LocalAskSwitch.shared.bind(client) }
            if LaunchMode.isPlain {
                AgentInboxSwitch.shared.onSnapshot = { AgentInboxModel.shared.update($0) }
                AgentInboxSwitch.shared.onAsks = { asks in
                    AgentInboxModel.shared.updateAsks(asks)
                    if !asks.isEmpty, !notchPanel.isExpanded { notchPanel.show(expanded: true, activate: false) }
                }
                AgentInboxModel.shared.decide = { ask, decision in AgentInboxSwitch.shared.decide(ask, decision) }
                AgentInboxModel.shared.answerQuestion = { ask, decision, answer in AgentInboxSwitch.shared.decide(ask, decision, answer: answer) }
                AgentInboxModel.shared.open = { AgentInboxOpener.open($0) }
                AgentInboxSwitch.shared.bind()
            }
            if HostSharing.wasEnabled, LaunchMode.isPlain {
                Task { await sharing.start(client: client, automatic: true) }
            }
            Task.detached { PointingStore.prune(base: directory) }
            let ink = InkOverlay()
            let shortcut = PushToTalkShortcut(model: model, onBegin: { notchPanel.show(activate: false) }, pointing: {
                PointingController(model: model, base: directory, ink: ink, onPicture: { notchPanel.reveal() })
            })
            HotKeyRegistry.beforePress = { [weak shortcut] in shortcut?.interruptArming() }
            let installedShortcut = shortcut.install()
            shortcutAvailable = installedShortcut
            voiceShortcut = shortcut
            TalkShortcutCenter.shared.attach(shortcut, registered: installedShortcut)
            if LaunchMode.isPlain {
                var grant = AccessibilityGrantWatch(trusted: AXIsProcessTrusted())
                _ = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        guard grant.update(trusted: AXIsProcessTrusted()) else { return }
                        let ok = shortcut.install()
                        shortcutAvailable = ok
                        TalkShortcutCenter.shared.attach(shortcut, registered: ok)
                    }
                }
            }
            CallWindowController.shared.configure(model: model, notch: notchPanel)
            CallWindowController.shared.state.onOpenTask = { id in showAgentChat(focusedTaskID: id) }
            CallWindowController.shared.onStopWork = { [model] in
                computer.screenLease.humanStop()
                computer.stop()
                overlay.hide()
                for task in model.tasks where task.kind == .conversation && !task.status.isTerminal { model.cancel(task: task) }
            }
            if LaunchMode.isPlain {
                CallHotKey.shared.onPress = { CallWindowController.shared.toggle() }
                _ = CallHotKey.shared.install()
                let windowNotice: (String) -> Void = { [model] text in model.showPointingNotice(text); notchPanel.reveal() }
                WindowTilingHotKeys.shared.onNotice = windowNotice
                _ = WindowTilingHotKeys.shared.install()
                WindowTilingSuggestions.shared.onSuggest = windowNotice
                WindowTilingSuggestions.shared.start()
            }
            let stopRoute = CallStopRoute { [model] in
                let call = CallWindowController.shared
                let since = call.isOpen ? call.state.since : nil
                call.stopAll()
                computer.stop()
                overlay.hide()
                model.stopShortcut()
                if let since { model.stopCallCodingRecords(since: since) }
            }
            CallWindowController.shared.state.stopRoute = stopRoute
            let stop = BlueyStopShortcut { stopRoute.request(.shortcut) }
            _ = stop.install()
            stopShortcut = stop
            TextGrabController.shared.configure(base: directory)
            _ = TextGrabController.shared.install()
            let thought = EngineWriters(claudeExecutable: claudeURL, codexExecutable: codexURL, directory: directory, name: "thought-organize",
                                        guest: guest, timeout: 230, lunaEffort: "high")
            let noThoughtModel: DarvisError = guest ? .unsupported(GuestConversation.installHint)
                : .unsupported("메모를 정리할 모델이 없어요. Codex 설치와 로그인을 확인해 주세요.")
            let thoughtWriter: ThoughtOrganizer.Writer = { system, input in
                try await thought.answer(.chosenOnlyOrBothForGuest, none: noThoughtModel, system, input)
            }
            if DarvisProfile.newUser {
                WorkHistoryLearnCenter.shared.configure(store: guestProfile ?? GuestProfileStore(directory: directory),
                                                        codex: codexURL, claude: claudeURL) { codex, claude in
                    let learn = EngineWriters(claudeExecutable: claude, codexExecutable: codex, directory: directory, name: "work-history-learn",
                                              guest: guest, timeout: 230, lunaEffort: "medium",
                                              claudeEnvironment: SealedEnvironment.build(for: .claude), lunaEnvironment: SealedEnvironment.build(for: .codex),
                                              lunaExtraConfig: SealedEnvironment.codexConfig)
                    return (learn.lunaText, learn.claudeText)
                }
            }
            let meetingResearchServer = MeetingCopilotTools.makeResearchServer(tools: tools) {
                await client.allowedProjectPaths()
            }
            let meetingClaude: ClaudeConversation? = claudeURL.map {
                ClaudeConversation(
                    executable: $0,
                    tools: tools,
                    server: meetingResearchServer,
                    workingDirectory: directory.appendingPathComponent("meeting-research", isDirectory: true),
                    timeout: .seconds(45),
                    logDirectory: directory,
                    environment: ClaudeConversation.chatEnvironment(),
                    persistsSessions: false
                )
            }
            let meetingResearcher: MeetingCopilotRunner.ResearchExecutor = { query, context in
                if let meetingClaude {
                    do {
                        let prompt = MeetingCopilotTools.makeResearchPrompt(query: query, context: context)
                        let answer = try await ConversationTools.$confirmation.withValue({ _ in .declined }) {
                            try await meetingClaude.turn(chain: UUID(), prompt: prompt, history: [], effort: "low", voice: false, onDelta: { _ in })
                        }
                        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return trimmed }
                    } catch {
                    }
                }
                let prefetched = await MeetingCopilotTools.preFetchFallbackContext(query: query, tools: tools)
                let combinedContext = [context, prefetched].filter { !$0.isEmpty }.joined(separator: "\n\n")
                let fallbackPrompt = MeetingCopilotTools.makeResearchPrompt(query: query, context: combinedContext)
                return try await thoughtWriter(
                    "너는 회의 중 화면 옆에서 조용히 조사·확인해 주는 Darvis 어시스턴트야. 핵심 사실만 1~3문장의 쉬운 한국어로 답해.", // copy:prompt
                    fallbackPrompt
                )
            }
            let meetingActionServer = MeetingCopilotTools.makeActionServer(tools: tools) {
                await client.allowedProjectPaths()
            }
            let meetingActionClaude: ClaudeConversation? = claudeURL.map {
                ClaudeConversation(
                    executable: $0,
                    tools: tools,
                    server: meetingActionServer,
                    workingDirectory: directory.appendingPathComponent("meeting-actions", isDirectory: true),
                    timeout: .seconds(90),
                    logDirectory: directory,
                    environment: ClaudeConversation.chatEnvironment(),
                    persistsSessions: false
                )
            }
            let meetingActionExecutor: MeetingCopilotRunner.ActionExecutor = { prompt, context, onStep in
                if let meetingActionClaude {
                    let actionPrompt = MeetingCopilotTools.makeActionPrompt(query: prompt, context: context)
                    let reporter = ConversationWorkReporter(
                        plan: { title, _ in
                            await onStep(title)
                        },
                        started: { step in
                            let label = step.target.isEmpty ? step.verb : "\(step.verb) · \(step.target)"
                            await onStep(label)
                        },
                        finished: { _, _, _, _ in }
                    )
                    do {
                        let answer = try await ConversationTools.$work.withValue(reporter) {
                            try await ConversationTools.$confirmation.withValue({ request in
                                await MeetingHUDController.shared.requestApproval(request)
                            }) {
                                try await meetingActionClaude.turn(chain: UUID(), prompt: actionPrompt, history: [], effort: "low", voice: false, onDelta: { _ in })
                            }
                        }
                        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return trimmed }
                    } catch {
                        if error is CancellationError { throw error }
                    }
                }
                return try await meetingResearcher(prompt, context)
            }
            ThoughtCenter.shared.configure(base: directory, model: model, panel: notchPanel, writer: thoughtWriter,
                                           meetingResearcher: meetingResearcher,
                                           meetingActionExecutor: meetingActionExecutor,
                                           stopScreenWork: { computer.stop() },
                                           interruptTalk: { shortcut.interruptArming() })
            ThoughtHotKey.shared.onPress = { ThoughtCenter.shared.toggle() }
            _ = HaloPluginsSetup.start(directory: directory, claude: claudeURL, model: model, panel: notchPanel, guest: guest)
            _ = ThoughtHotKey.shared.install()
            let route = EngineWriters(claudeExecutable: claudeURL, codexExecutable: codexURL, directory: directory, name: "agent-route",
                                      guest: guest, timeout: 12)
            let noRouteModel = DarvisError.unsupported("에이전트 고를 모델 없음 · Codex나 Claude Code 로그인 확인")
            let routeWriter: OneShotWriter = { system, input in
                try await route.answer(.lunaFirstClaudeWhenChosenOrGuest, none: noRouteModel, system, input)
            }
            let compare = EngineWriters(claudeExecutable: claudeURL, codexExecutable: codexURL, directory: directory, name: "compare-synthesis",
                                        guest: guest, timeout: 90)
            let compareWriter: CompareWriter = { system, input, engine in
                try await compare.answer(.bothClaudeFirstWhenChosenOrGuest, requested: engine, none: noRouteModel, system, input)
            }
            Task { await client.setCompareWriter(compareWriter) }
            CallWindowController.shared.judgeWriter = routeWriter
            CallWindowController.shared.judgeLuna = codexURL.map { url in
                let launch = CodexConversationServer.chatLaunch()
                return CallFrontDeskLuna(executable: url, logDirectory: directory,
                                         environment: launch.environment, extraConfig: launch.extraConfig)
            }
            if LaunchMode.isPlain || CommandLine.arguments.contains("--call-live-check") {
                PhoneAddressee.bound = codexURL.map { PhoneAddressee.luna(executable: $0, logDirectory: directory) }
            }
            notchPanel.configure(model: model, settings: {
                AnyView(DarvisSettingsView(model: model, sharing: sharing, host: client,
                                          shortcutAvailable: installedShortcut))
            })
            if let position = CommandLine.arguments.firstIndex(of: "--verify-point-ask"), CommandLine.arguments.count > position + 1 {
                let fixture = CommandLine.arguments.firstIndex(of: "--fixture").flatMap {
                    CommandLine.arguments.indices.contains($0 + 1) ? URL(fileURLWithPath: CommandLine.arguments[$0 + 1]) : nil
                }
                let verifier = PointAskVerifier(model: model, shortcut: shortcut, outdir: URL(fileURLWithPath: CommandLine.arguments[position + 1]),
                                                fixture: fixture, hideOverlays: { overlay.hide(); ink.finish() })
                Task { try? await Task.sleep(for: .seconds(2)); await verifier.run() }
            }
            if let position = CommandLine.arguments.firstIndex(of: "--verify-fast-intent"), CommandLine.arguments.count > position + 1 {
                let verifier = FastIntentVerifier(model: model, outdir: URL(fileURLWithPath: CommandLine.arguments[position + 1]), logDirectory: directory)
                Task { try? await Task.sleep(for: .seconds(2)); await verifier.run() }
            }
            if !UserDefaults.standard.bool(forKey: DarvisOnboardingView.completedKey),
               LaunchMode.isPlain {
                notchPanel.showSettings()
            }
        } catch {
            model.errorMessage = "작업 기록 열기 실패 · Darvis 다시 실행 (\(error.localizedDescription))"
            notchPanel.configure(model: model, settings: { AnyView(settings) })
        }
        notchPanel.show(activate: false)
    }

}

private final class QuitGate: @unchecked Sendable {
    let semaphore = DispatchSemaphore(value: 0)
}

@MainActor
final class DarvisAppDelegate: NSObject, NSApplicationDelegate {
    var onReopen: (() -> Void)?
    var onTerminate: (() -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        onReopen?()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
        KeepAwakeLive.stop()
        let gate = QuitGate()
        let inbox = AgentInboxSwitch.shared.stopForQuit()
        Task.detached {
            await inbox?.close()
            await ResidentProcess.stopAll()
            gate.semaphore.signal()
        }
        _ = gate.semaphore.wait(timeout: .now() + 5)
    }
}

private actor LocalEscalationFlag {
    private(set) var value = false
    func mark() { value = true }
}

extension MachineQwenGenerator: HostVoiceGenerating {}
extension FallbackSpeechGenerator: HostVoiceGenerating {}
extension CachingSpeechGenerator: HostVoiceGenerating {}
extension CloudVoiceGenerator: HostVoiceGenerating {}

enum MenuBarFace {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let body = rect.insetBy(dx: 1, dy: 1)
            let unit = body.width / 62
            context.setFillColor(NSColor.black.cgColor)
            context.fillEllipse(in: body)
            context.setBlendMode(.destinationOut)
            for left in [16.0, 37.0] {
                let eye = CGRect(x: body.minX + (left - 1) * unit, y: body.minY + 19 * unit,
                                 width: 9 * unit, height: 14 * unit)
                context.addPath(CGPath(roundedRect: eye, cornerWidth: eye.width / 2, cornerHeight: eye.width / 2, transform: nil))
            }
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Darvis"
        return image
    }()
}
