import Foundation
import DarvisCore

public struct ConversationTools: Sendable {
    public typealias Perform = @Sendable (ConversationToolCall) async throws -> String
    public typealias Confirm = @Sendable (CodexApprovalRequest) async throws -> ConversationConfirmation
    @TaskLocal public static var confirmation: Confirm?
    @TaskLocal public static var activity: (@Sendable (String) async -> Void)?
    public static let maximumCalls = 8
    public static let computerMaximumCalls = 30
    public static let maximumOutputBytes = 8_000
    public static let names = ConversationToolCatalog.names(.shared)
    public static let computerNames = ConversationToolCatalog.names(.computer)
    public let perform: Perform
    public let confirmationWindow: TimeInterval
    public let memory: ConversationMemory
    public let profile: (any ConversationProfileSource)?
    public let computer: ComputerControl?
    public let settings: (any SettingsChanging)?
    public static let settingsNames = ConversationToolCatalog.names(.settings)
    public let routines: (any RoutineControlling)?
    public static let routineNames = ConversationToolCatalog.names(.routine)
    public let triggers: (any TriggerControlling)?
    public static let triggerNames = ConversationToolCatalog.names(.trigger)
    public let pages: (any LivePageControlling)?
    public let waits: (any AgentWaitControlling)?
    public let goals: (any GoalControlling)?
    public let darvisSelf: (any DarvisSelfControlling)?
    public let subSessions: (any SubSessionControlling)?
    let dasksBoard: @Sendable () -> DasksBoardClient
    let onDasksBoardWrite: (@Sendable (URL, [String]) async -> Void)?
    let dasksTriagePins = DasksTriagePinStore()
    let dasksWatches: DasksReportWatch?
    public static let waitNames = ConversationToolCatalog.names(.wait)
    let dispatcher: CodingDispatcher?
    public let externalAgents: (any ExternalAgentControlling)?
    let diagrams: CanvasDiagramBoard?
    public let instantRuns: InstantRunEngine?
    let proposer: (any MemoryProposing)?
    let memoryProvider: (any MemoryProvider)?

    public init(confirmationWindow: TimeInterval = 60, memory: ConversationMemory = .init(), proposer: (any MemoryProposing)? = nil,
                memoryProvider: (any MemoryProvider)? = nil,
                recall: @escaping @Sendable (String) async -> [RecallHit] = { _ in [] },
                estateRecall: @escaping @Sendable (String) async -> [EstateRecallHit] = { _ in [] },
                workRecall: @escaping @Sendable (String) async -> [WorkRecallHit] = { _ in [] },
                missions: MissionLauncher? = nil, computer: ComputerControl? = nil, settings: (any SettingsChanging)? = nil,
                profile: (any ConversationProfileSource)? = nil,
                routines: (any RoutineControlling)? = nil, triggers: (any TriggerControlling)? = nil, pages: (any LivePageControlling)? = nil,
                waits: (any AgentWaitControlling)? = nil, goals: (any GoalControlling)? = nil,
                darvisSelf: (any DarvisSelfControlling)? = nil,
                subSessions: (any SubSessionControlling)? = nil,
                dasksBoard: @escaping @Sendable () -> DasksBoardClient = { DasksBoardClient() },
                onDasksBoardWrite: (@Sendable (URL, [String]) async -> Void)? = nil,
                dasksWatches: DasksReportWatch? = nil, dispatcher: CodingDispatcher? = nil,
                externalAgents: (any ExternalAgentControlling)? = nil, diagrams: CanvasDiagramBoard? = nil,
                instantRuns: InstantRunEngine? = nil,
                perform: Perform? = nil) {
        self.dasksWatches = dasksWatches; self.dispatcher = dispatcher; self.externalAgents = externalAgents; self.diagrams = diagrams
        self.instantRuns = instantRuns
        self.confirmationWindow = confirmationWindow; self.memory = memory; self.computer = computer; self.settings = settings
        self.proposer = proposer; self.memoryProvider = memoryProvider
        self.profile = profile
        self.routines = routines
        self.triggers = triggers; self.pages = pages; self.waits = waits; self.goals = goals; self.darvisSelf = darvisSelf
        self.subSessions = subSessions; self.dasksBoard = dasksBoard; self.onDasksBoardWrite = onDasksBoardWrite
        self.perform = { call in
            switch call {
            case .livePage(let request):
                guard let pages else { throw DarvisError.unsupported("이 대화에서는 페이지를 쓸 수 없어요.") } // copy:prompt
                return try await pages.perform(request)
            case .instantRun(let request):
                guard let instantRuns else { throw DarvisError.unsupported("이 대화에서는 즉시 실행을 쓸 수 없어요.") } // copy:prompt
                return try await ConversationTools.performInstantRun(request, engine: instantRuns)
            case .routine(let request):
                guard let routines else { throw DarvisError.unsupported("이 대화에서는 루틴을 쓸 수 없어요.") } // copy:prompt
                return try await ConversationTools.performRoutine(request, routines: routines)
            case .trigger(let request):
                guard let triggers else { throw DarvisError.unsupported("이 대화에서는 트리거를 쓸 수 없어요.") } // copy:prompt
                return try await ConversationTools.performTrigger(request, triggers: triggers)
            case .goal(let request):
                guard let goals else { throw DarvisError.unsupported("이 대화에서는 목표를 쓸 수 없어요.") } // copy:prompt
                return try await ConversationTools.performGoal(request, goals: goals)
            case .darvisSelf(let request):
                guard let darvisSelf else { throw DarvisError.unsupported("이 대화에서는 본체 설정을 쓸 수 없어요.") } // copy:prompt
                return try await ConversationTools.performDarvisSelf(request, core: darvisSelf)
            case .subSession(let request):
                guard let subSessions else { throw DarvisError.unsupported("이 대화에서는 서브 세션을 볼 수 없어요.") } // copy:prompt
                return try await ConversationTools.performSubSession(request, reader: subSessions)
            case .wait(let request):
                guard let waits else { throw DarvisError.unsupported("이 대화에서는 기다림을 쓸 수 없어요.") } // copy:prompt
                switch request {
                case .create(let wait): return await waits.awaitEvent(wait)
                case .list: return ConversationTools.limited(await waits.listWaits())
                case .close(let target): return await waits.closeWait(target)
                }
            case .settings(let request):
                guard let settings else { throw DarvisError.unsupported("이 대화에서는 Darvis 설정을 바꿀 수 없어요. 설정 화면에서 바꿔 주세요.") } // copy:prompt
                return await settings.perform(request)
            case .remember(let text): return try await ConversationTools.performRemember(text, memory: memory, proposer: proposer, provider: memoryProvider)
            case .forget(let query): return try await ConversationTools.performForget(query, memory: memory, proposer: proposer, provider: memoryProvider)
            case .recall(let query):
                return await ConversationTools.performRecall(query, memory: memory, provider: memoryProvider, recall: recall, estateRecall: estateRecall,
                                                             workRecall: workRecall, pages: pages)
            case .pickVariant(let pick): return await ConversationTools.performPickVariant(pick, dispatcher: dispatcher)
            case .canvasDiagram(let request): return await ConversationTools.performDiagram(request, board: diagrams)
            case .diagramExamples(let query): return CanvasDiagramExamples.lookup(query)
            case .dasksDoing(let app, let card) where perform == nil:
                let note = ConversationTools.agentWorkNote(ConversationTools.ensureAgentWork())
                return note + (try await ConversationTools.dasksDoingText(app: app, card: card, client: dasksBoard()))
            case .codingStatus(let filter):
                guard let host = dispatcher?.bound as? any CodingControlHost else { throw DarvisError.unsupported("이 대화에서는 코딩 작업 상태를 읽을 수 없어요.") } // copy:prompt
                return ConversationTools.limited(await host.codingStatus(filter))
            case .t3Status(let focus):
                guard let externalAgents else { throw DarvisError.unsupported("이 대화에서는 T3 Code 상태를 읽을 수 없어요.") } // copy:prompt
                return ConversationTools.limited(try await externalAgents.t3Status(focus: focus))
            case .grokBotStatus(let focus):
                guard let externalAgents else { throw DarvisError.unsupported("이 대화에서는 Grok Bot 상태를 읽을 수 없어요.") } // copy:prompt
                return ConversationTools.limited(try await externalAgents.grokBotStatus(focus: focus))
            case .dasksCreate, .dasksSteer, .dasksStop, .dasksReprioritize, .dasksHandoff, .dasksTriageBatch, .dispatchCoding, .codingFollowUp, .codingStop, .codingHandoff,
                 .t3Dispatch, .grokBotSend, .compareAgents, .comparePick:
                throw DarvisError.unsupported(ConversationTools.unconfirmed)
            case .startMission(let goal):
                guard let missions else { throw DarvisError.unsupported("이 대화에서는 임무를 시작할 수 없어요. 임무: 로 시작해서 직접 요청해 주세요.") } // copy:prompt
                _ = try await missions.start(goal: goal)
                return MissionLauncher.started
            default: return try await (perform ?? ConversationTools.run)(call)
            }
        }
    }

    public static let unregisteredTool = "등록되지 않은 도구예요. 제공된 Darvis 도구만 사용할 수 있어요." // copy:prompt

    public static func parse(_ tool: String, arguments: Any?, allowComputer: Bool = false) throws -> ConversationToolCall {
        var value = arguments
        if let text = value as? String { value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) }
        if value == nil || value is NSNull { value = [String: Any]() }
        guard let object = value as? [String: Any] else { throw invalid(tool) }
        func only(_ keys: Set<String>) throws { guard Set(object.keys).isSubset(of: keys) else { throw invalid(tool) } }
        func text(_ key: String, limit: Int, required: Bool = true) throws -> String {
            guard let text = object[key] as? String ?? (required ? nil : ""), text.utf8.count <= limit,
                  text.rangeOfCharacter(from: .controlCharacters) == nil,
                  !required || !text.trimmingCharacters(in: .whitespaces).isEmpty else { throw invalid(tool) }
            return text
        }
        func coordinate(_ key: String) throws -> Double {
            guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.isFinite, (0...20_000).contains(number.doubleValue) else { throw invalid(tool) }
            return number.doubleValue
        }
        func optionalApp() throws -> String? {
            let name = try text("app", limit: 100, required: false).trimmingCharacters(in: .whitespaces)
            guard !name.contains("/") else { throw invalid(tool) }
            return name.isEmpty ? nil : name
        }
        if tool == ConversationTools.planName {
            guard allowComputer else { throw DarvisError.unsupported(unregisteredTool) }
            return try ConversationTools.parsePlan(object)
        }
        if ConversationTools.computerNames.contains(tool) {
            guard allowComputer else { throw DarvisError.unsupported(unregisteredTool) }
            switch tool {
            case "look_at_screen":
                try only([]); return .computer(.look)
            case "point_at":
                try only(["x", "y", "label"])
                return .computer(.point(x: try coordinate("x"), y: try coordinate("y"), label: try text("label", limit: 120, required: false)))
            case "click":
                try only(["x", "y"]); return .computer(.click(x: try coordinate("x"), y: try coordinate("y")))
            case "type_text":
                try only(["text"])
                let payload = try text("text", limit: 2_000)
                guard !SecretText.containsCredentials(payload) else {
                    throw DarvisError.unsupported("비밀번호나 인증키로 보이는 내용은 입력하지 않아요.") // copy:prompt
                }
                return .computer(.type(payload))
            case "read_screen_text":
                try only([]); return .computer(.readText)
            case "scroll":
                try only(["x", "y", "direction", "pages"])
                guard let direction = ScrollDirection(rawValue: try text("direction", limit: 8)),
                      let pages = object["pages"] as? NSNumber, CFGetTypeID(pages) != CFBooleanGetTypeID(),
                      (0.2...3).contains(pages.doubleValue) else { throw invalid(tool) }
                return .computer(.scroll(x: try coordinate("x"), y: try coordinate("y"), direction: direction, pages: pages.doubleValue))
            case "read_lines":
                try only(["first", "last"])
                func line(_ key: String) throws -> Int {
                    guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                          number.doubleValue == number.doubleValue.rounded(), (1...10_000).contains(number.intValue) else { throw invalid(tool) }
                    return number.intValue
                }
                return .computer(.readLines(first: try line("first"), last: try line("last")))
            case "list_elements", "press_element", "open_any_app", "set_element_value", "wait_for_element":
                return try parseBackgroundAX(tool, object: object, invalid: invalid)
            case "calendar_events":
                try only(["days"])
                guard let days = object["days"] as? NSNumber, CFGetTypeID(days) != CFBooleanGetTypeID(),
                      days.doubleValue == days.doubleValue.rounded(), (1...7).contains(days.intValue) else { throw invalid(tool) }
                return .computer(.calendarEvents(days: days.intValue))
            case "create_event":
                try only(["title", "start", "end", "notes"])
                let title = try text("title", limit: 300).trimmingCharacters(in: .whitespaces)
                let notes = try text("notes", limit: 2_000, required: false).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !SecretText.containsCredentials(title + "\n" + notes) else {
                    throw DarvisError.unsupported("비밀번호나 인증키로 보이는 내용은 일정에 넣지 않아요.") // copy:prompt
                }
                guard let start = MacPresence.parseDate(try text("start", limit: 40)) else { throw invalid(tool) }
                let endText = try text("end", limit: 40, required: false)
                let end = endText.trimmingCharacters(in: .whitespaces).isEmpty ? start.addingTimeInterval(3_600) : MacPresence.parseDate(endText)
                guard let end, end > start, end.timeIntervalSince(start) <= 14 * 86_400,
                      abs(start.timeIntervalSinceNow) <= 2 * 366 * 86_400 else { throw invalid(tool) } // pattern-ok:
                return .computer(.createEvent(title: title, start: start, end: end, notes: notes.isEmpty ? nil : notes))
            case "media_control":
                try only(["action", "volume"])
                let action: MediaAction
                switch try text("action", limit: 16) {
                case "play": action = .play
                case "pause": action = .pause
                case "next": action = .next
                case "previous": action = .previous
                case "volume_up": action = .volumeUp
                case "volume_down": action = .volumeDown
                case "mute": action = .mute
                case "set_volume":
                    guard let volume = object["volume"] as? NSNumber, CFGetTypeID(volume) != CFBooleanGetTypeID(),
                          volume.doubleValue == volume.doubleValue.rounded(), (0...100).contains(volume.intValue) else { throw invalid(tool) }
                    action = .setVolume(volume.intValue)
                default: throw invalid(tool)
                }
                return .computer(.media(action))
            case "find_files":
                try only(["query", "kind"])
                let query = try text("query", limit: 200).trimmingCharacters(in: .whitespaces)
                let kindText = try text("kind", limit: 20, required: false)
                guard kindText.isEmpty || FileKind(rawValue: kindText) != nil else { throw invalid(tool) }
                guard !SecretText.containsCredentials(query) else { throw invalid(tool) }
                return .computer(.findFiles(query: query, kind: FileKind(rawValue: kindText)))
            case "open_file":
                try only(["path"])
                let path = try text("path", limit: 1_024).trimmingCharacters(in: .whitespaces)
                guard path.hasPrefix("/") || path.hasPrefix("~/"), !path.split(separator: "/").contains("..") else { throw invalid(tool) }
                return .computer(.openFile(path))
            case "press_key":
                try only(["key"])
                guard let key = ComputerKey(rawValue: try text("key", limit: 16)) else { throw invalid(tool) }
                return .computer(.key(key))
            default:
                throw DarvisError.unsupported(unregisteredTool)
            }
        }
        if ConversationTools.routineNames.contains(tool) { return try parseRoutine(tool, object) }
        if ConversationTools.triggerNames.contains(tool) { return try parseTrigger(tool, object) }
        if ConversationTools.waitNames.contains(tool) { return try parseWait(tool, object) }
        if ConversationTools.goalNames.contains(tool) { return try parseGoal(tool, object) }
        if ConversationTools.darvisSelfNames.contains(tool) { return try parseDarvisSelf(tool, object) }
        if ConversationTools.subSessionNames.contains(tool) { return try parseSubSession(tool, object) }
        if tool == ConversationTools.livePageName { return try parseLivePage(object) }
        if instantRunNames.contains(tool) { return try parseInstantRun(tool, object: object, invalid: invalid) }
        if tool == ConversationTools.dispatchName { return try parseDispatch(object) }
        if [codingStatusName, codingFollowUpName, codingStopName, codingHandoffName].contains(tool) { return try parseCodingControl(tool, object, invalid: invalid) }
        if [t3StatusName, t3DispatchName, grokBotStatusName, grokBotSendName].contains(tool) { return try parseExternalAgent(tool, object, invalid: invalid) }
        if tool == ConversationTools.diagramName { return try parseDiagram(object) }
        if tool == ConversationTools.compareName { return try parseCompare(object) }
        if tool == ConversationTools.comparePickName { return try parseComparePick(object) }; if tool == ConversationTools.pickVariantName { return try parsePickVariant(object) }
        if ConversationTools.settingsNames.contains(tool) {
            switch tool {
            case "change_setting":
                try only(["setting", "value"])
                return .settings(.change(setting: try text("setting", limit: 64), value: try text("value", limit: 200)))
            case "undo_setting":
                try only([]); return .settings(.undo)
            case "setting_options":
                try only(["setting"])
                return .settings(.options(setting: try text("setting", limit: 64, required: false)))
            default:
                throw DarvisError.unsupported(unregisteredTool)
            }
        }
        func app(_ key: String) throws -> LaunchableApp {
            guard let app = LaunchableApp(rawValue: try text(key, limit: 64)) else { throw invalid(tool) }
            return app
        }
        switch tool {
        case "get_weather":
            try only(["location"]); return .weather(try text("location", limit: 100, required: false))
        case "read_page":
            try only(["url"]); return .readPage(try WebReadCommand.validatedURL(try text("url", limit: 4096)))
        case "open_app":
            try only(["app"]); return .openApp(try app("app"))
        case "open_in_browser":
            try only(["browser", "operation", "value"])
            guard let browser = BrowserApp(rawValue: try text("browser", limit: 16)),
                  let operation = BrowserOperation(rawValue: try text("operation", limit: 16)), operation != .interact else { throw invalid(tool) }
            let action = BrowserAction(browser: browser, operation: operation, value: try text("value", limit: 4096))
            _ = try action.destinationURL()
            return .openBrowser(action)
        case "calculate":
            try only(["expression"])
            guard let result = try CalculationCommand.parse(try text("expression", limit: 512) + " 계산해 줘") else { throw invalid(tool) }
            return .calculate(result)
        case "current_apps":
            try only(["mode"])
            guard let operation = AppControlOperation(rawValue: try text("mode", limit: 16)), [.frontmost, .list].contains(operation) else { throw invalid(tool) }
            return .appState(operation)
        case "hide_app":
            try only(["app"]); return .hide(try app("app"))
        case "read_chrome_tab":
            try only([]); return .readChromeTab
        case "textedit_new_document":
            try only([]); return .newDocument
        case "textedit_write":
            try only(["text"])
            let forbidden = CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn: "\n\t"))
            guard let payload = object["text"] as? String, !payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  payload.utf8.count <= 8_000, payload.rangeOfCharacter(from: forbidden) == nil else { throw invalid(tool) }
            guard !SecretText.containsCredentials(payload) else {
                throw DarvisError.unsupported("비밀번호나 인증키로 보이는 내용은 입력하지 않아요.") // copy:prompt
            }
            return .write(payload)
        case "remember":
            try only(["text"]); return .remember(try text("text", limit: 800))
        case "forget":
            try only(["query"]); return .forget(try text("query", limit: 200))
        case "recall":
            try only(["query"]); return .recall(try text("query", limit: 200))
        case "arrange_windows":
            try only(["mode", "count"])
            guard let number = object["count"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue == Double(number.intValue), case let count = number.intValue, (count == 0 || (2...WindowRow.maximumPerRow).contains(count)) else { throw invalid(tool) }
            switch try text("mode", limit: 16) {
            case "tile": return .windows(.tile(count: count == 0 ? nil : count))
            case "next" where count == 0: return .windows(.next)
            case "previous" where count == 0: return .windows(.previous)
            default: throw invalid(tool)
            }
        case "dasks_turns":
            try only([]); return .dasksTurns
        case "dasks_status", "dasks_ready":
            try only(["app"])
            let raw = try text("app", limit: 40, required: false).trimmingCharacters(in: .whitespaces).lowercased()
            guard raw.isEmpty || DasksRequests.isAppID(raw) else { throw invalid(tool) }
            let app = raw.isEmpty ? nil : raw
            return tool == "dasks_status" ? .dasksStatus(app: app) : .dasksReady(app: app)
        case "dasks_doing":
            try only(["app", "card"])
            let rawApp = try text("app", limit: 40, required: false).trimmingCharacters(in: .whitespaces).lowercased()
            guard rawApp.isEmpty || DasksRequests.isAppID(rawApp) else { throw invalid(tool) }
            let rawCard = try text("card", limit: 80, required: false).trimmingCharacters(in: .whitespaces).lowercased()
            guard rawCard.isEmpty || DasksRequests.isTaskID(rawCard) else { throw invalid(tool) }
            return .dasksDoing(app: rawApp.isEmpty ? nil : rawApp, card: rawCard.isEmpty ? nil : rawCard)
        case DasksDraft.toolName:
            guard Set(object.keys) == ["project", "title", "body"], let project = object["project"] as? String,
                  let title = object["title"] as? String, let body = object["body"] as? String else { throw invalid(tool) }
            guard CanvasDiagramBoard.shared.call == nil else { throw DarvisError.unsupported(Self.callCardRefusal) }
            do { return .dasksCreate(try DasksDraft(project: project, title: title, body: body)) }
            catch { throw DarvisError.unsupported(error.message) }
        case DasksSteerDraft.toolName, DasksStopDraft.toolName, DasksPriorityDraft.toolName, DasksHandoffDraft.toolName:
            return try parseDasksControl(tool, object, invalid: invalid)
        case DasksBatchTriageDraft.toolName:
            return try parseDasksTriageBatch(object)
        case "start_mission":
            try only(["goal"])
            let goal = try text("goal", limit: MissionCommand.maximumGoalBytes).trimmingCharacters(in: .whitespacesAndNewlines)
            guard MissionCommand.parse("임무: " + goal) == goal else { throw invalid(tool) }
            guard !SecretText.containsCredentials(goal) else {
                throw DarvisError.unsupported("비밀번호나 인증키로 보이는 내용이 있어 임무를 시작하지 않았어요.") // copy:prompt
            }
            return .startMission(goal)
        default:
            throw DarvisError.unsupported(unregisteredTool)
        }
    }

    public func approval(for call: ConversationToolCall, now: Date = Date()) async -> CodexApprovalRequest? {
        await prepare(call, now: now).approval
    }

    public func prepare(_ call: ConversationToolCall, now: Date = Date()) async -> (approval: CodexApprovalRequest?, pin: SettingsPin?) {
        let command: String, target: String
        var pin: SettingsPin?
        switch call {
        case .readChromeTab: return (ChromeTabConsent.confirmation(reason: ChromeTabConsent.conversationReason, window: confirmationWindow, now: now), nil)
        case .newDocument: command = "텍스트 편집기에서 새 문서 만들기"; target = "텍스트 편집기"
        case .write(let text): command = "텍스트 편집기에 입력: \(text)"; target = "텍스트 편집기"
        case .remember(let text): command = "기억하기: \(text)"; target = "Darvis 기억"
        case .forget(let query): command = "기억 잊기: '\(query)'가 들어간 기억 모두"; target = "Darvis 기억"
        case .dasksCreate(let draft): command = draft.shown; target = "Dasks 보드"
        case .dasksSteer(let draft): command = draft.shown; target = "Dasks 보드"
        case .dasksStop(let draft): command = draft.shown; target = "Dasks 보드"
        case .dasksReprioritize(let draft): command = draft.shown; target = "Dasks 보드"
        case .dasksHandoff(let draft): command = draft.shown; target = "Dasks 보드"
        case .codingFollowUp(let draft): command = draft.shown; target = "코딩 에이전트"
        case .codingStop(let draft): command = draft.shown; target = "코딩 에이전트"
        case .codingHandoff(let draft): command = draft.shown; target = "코딩 에이전트"
        case .t3Dispatch(let draft): command = draft.shown; target = "T3 Code"
        case .grokBotSend(let draft): command = draft.shown; target = "Grok Bot"
        case .dispatchCoding(let dispatch): return (await prepareDispatch(dispatch, now: now), nil)
        case .dasksTriageBatch(let draft): return (await prepareDasksTriageBatch(draft, now: now), nil)
        case .compareAgents(let request): return (await prepareCompare(request, now: now), nil)
        case .comparePick(let group, let slot): return (await prepareComparePick(group: group, slot: slot, now: now), nil)
        case .livePage(.reopen(let page, true)): command = "페이지를 one-memory 저장본으로 바꾸기: \(page.isEmpty ? "화면의 페이지" : page)"; target = "Darvis 페이지"
        case .instantRun(.finish(let runID, let action)) where action.isGated:
            command = Self.instantRunFinishCommand(runID: runID, action: action); target = "Darvis 즉시 실행"
        case .settings(let request):
            pin = await settings?.pin(request)
            guard let made = pin, made.asks else { return (nil, pin) }
            command = made.line; target = "Darvis 설정"
        default: return (nil, nil)
        }
        var request = CodexApprovalRequest(kind: .browser, command: command, cwd: target, reason: "Darvis 대화에서 요청한 동작이에요.",
                                           expiresAt: now.addingTimeInterval(confirmationWindow))
        request.irreversible = Self.irreversibleTool(call)
        if case .dasksCreate = call { CanvasBoardCardLinks.shared.noteDraft(request.id) }
        return (request, pin)
    }

    public func performApproved(_ call: ConversationToolCall, pin: SettingsPin?, approved: CodexApprovalRequest? = nil) async throws -> String {
        if case .dasksCreate(let draft) = call {
            guard let approved, approved.acceptsOnlyWholeDraft, approved.command == draft.shown else {
                let card: CodexApprovalRequest? = if let approved { approved } else { await prepare(call).approval }
                Self.noConfirmer(card)
                throw DarvisError.unsupported(Self.unconfirmed)
            }
            try Self.dasksAllowed()
            let created = try await Self.dasksCreate(draft, client: dasksBoard())
            IrreversibleGate.noteSaid(approved.id, line: created.line, id: created.id)
            if !created.isIdea { CanvasBoardCardLinks.shared.made(approved.id, card: created.id) }
            if let dasksWatches, let turn = ConversationTurn.id, !created.isIdea { await dasksWatches.watch(card: created.id, turn: turn) }
            return created.line
        }
        if let line = try await performApprovedDasksControl(call, approved: approved) { return line }
        if case .dasksTriageBatch(let draft) = call { return try await performDasksTriageBatch(draft, approved: approved) }
        if let line = try await performApprovedCodingControl(call, approved: approved) { return line }
        if let line = try await performApprovedExternalAgent(call, approved: approved) { return line }
        if let line = try await performApprovedInstantRun(call, approved: approved) { return line }
        if case .dispatchCoding(let dispatch) = call { return try await performDispatch(dispatch, approved: approved) }
        if case .compareAgents(let request) = call { return try await performCompare(request, approved: approved) }
        if case .comparePick(let group, let slot) = call { return try await performComparePick(group: group, slot: slot, approved: approved) }
        if let pin, let settings { return await settings.perform(pin) }
        return try await perform(call)
    }

    static let unconfirmed = "화면에서 확인을 받을 수 없어 실행하지 않았어요." // copy:prompt
    static let callCardRefusal = "통화 중에는 카드를 바로 만들지 않아요. 할 일은 캔버스 보드의 초안으로 모이고, Alex가 '카드로 정리해'라고 하면 한 번에 확인받아 만들어요." // copy:prompt

    public func performConfirmed(_ call: ConversationToolCall, confirm: Confirm?) async throws -> String {
        if case .routine(.delete(let target)) = call, let routines {
            return try await Self.deleteRoutine(target, routines: routines, confirm: confirm, window: confirmationWindow)
        }
        if case .trigger(.delete(let target)) = call, let triggers {
            return try await Self.deleteTrigger(target, triggers: triggers, confirm: confirm, window: confirmationWindow)
        }
        let call = try pinned(call)
        let (card, pin) = await prepare(call)
        guard let approval = card else { return try await performApproved(call, pin: pin) }
        guard let confirm else {
            Self.noConfirmer(approval)
            throw DarvisError.unsupported("화면에서 확인을 받을 수 없어 실행하지 않았어요.") // copy:prompt
        }
        try approval.validate()
        switch try await confirm(approval) {
        case .accepted: return try await performApproved(call, pin: pin, approved: approval)
        case .declined: return Self.declined
        case .expired: return Self.expired
        case .stopped: return Self.stopped
        }
    }

    public static let declined = "사용자가 거절했어요. 실행하지 않았습니다."
    public static let expired = "확인 시간이 지났어요. 실행하지 않았습니다."

    public var mcpDefinitions: [[String: Any]] {
        lunaDefinitions.map { definition in
            ["name": definition["name"]!, "description": definition["description"]!, "inputSchema": definition["inputSchema"]!]
        }
    }

    private static func invalid(_ tool: String) -> DarvisError {
        .unsupported("\(tool) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.")
    }
}
