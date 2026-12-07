import Foundation
import DarvisCore

public enum ConversationConfirmation: Sendable { case accepted, declined, expired, stopped }

public enum ConversationToolCall: Sendable, Equatable {
    case weather(String), readPage(URL), openApp(LaunchableApp), openBrowser(BrowserAction), calculate(CalculationResult)
    case appState(AppControlOperation), hide(LaunchableApp), readChromeTab, newDocument, write(String)
    case windows(WindowTilingCommand)
    case remember(String), forget(String), recall(String)
    case startMission(String)
    case computer(ComputerCall)
    case settings(SettingsCall)
    case setPlan(title: String, steps: [AgentPlanItem])
    case dasksTurns
    case dasksStatus(app: String?), dasksReady(app: String?), dasksDoing(app: String?, card: String?)
    case dasksCreate(DasksDraft)
    case dasksSteer(DasksSteerDraft), dasksStop(DasksStopDraft), dasksReprioritize(DasksPriorityDraft), dasksHandoff(DasksHandoffDraft), dasksTriageBatch(DasksBatchTriageDraft)
    case routine(RoutineCall)
    case trigger(TriggerCall)
    case livePage(LivePageCall)
    case wait(WaitCall)
    case goal(GoalCall)
    case darvisSelf(DarvisSelfCall)
    case dispatchCoding(CodingDispatch)
    case codingStatus(CodingStatusFilter), codingFollowUp(CodingFollowUpDraft), codingStop(CodingStopDraft), codingHandoff(CodingHandoffDraft)
    case t3Status(focus: Bool), t3Dispatch(T3CodeDispatchDraft), grokBotStatus(focus: Bool), grokBotSend(GrokBotSendDraft)
    case canvasDiagram(CanvasDiagramCall)
    case diagramExamples(String)
    case compareAgents(CompareRequest)
    case comparePick(group: UUID, slot: Int), pickVariant(VariantPick)
    case subSession(SubSessionCall)
    case instantRun(InstantRunCall)
}

public enum WaitCall: Sendable, Equatable {
    case create(AgentWaitRequest)
    case list
    case close(String)
}

public enum TriggerCall: Sendable, Equatable {
    case create(TriggerRequest)
    case list
    case pause(String), resume(String), delete(String)
}

public struct TriggerRequest: Sendable, Equatable {
    public var source: String
    public var target: String
    public var pattern: String
    public var when: String
    public var routine: String
    public init(source: String, target: String, pattern: String, when: String, routine: String) {
        self.source = source; self.target = target; self.pattern = pattern; self.when = when; self.routine = routine
    }
}

public enum RoutineCall: Sendable, Equatable {
    case create(RoutineRequest)
    case list
    case pause(String), resume(String), delete(String)
    case listPlaybooks, adoptPlaybook(PlaybookRequest)
}

public struct RoutineRequest: Sendable, Equatable {
    public var title: String
    public var schedule: String
    public var at: String
    public var weekdays: [Int]
    public var minutes: Int
    public var action: String
    public var text: String
    public var project: String
    public var deliver: String
    public init(title: String, schedule: String, at: String, weekdays: [Int], minutes: Int, action: String, text: String, project: String, deliver: String) {
        self.title = title; self.schedule = schedule; self.at = at; self.weekdays = weekdays; self.minutes = minutes
        self.action = action; self.text = text; self.project = project; self.deliver = deliver
    }
}

public final class MissionLauncher: @unchecked Sendable {
    public static let started = "임무를 시작했어요. 진행 상황은 Darvis 패널에 보여요."
    private let lock = NSLock()
    private weak var client: HostClient?

    public init() {}

    public func bind(_ client: HostClient) { lock.withLock { self.client = client } }

    public func start(goal: String) async throws -> TaskRecord {
        guard let client = lock.withLock({ self.client }) else {
            throw DarvisError.unsupported("지금은 임무를 시작할 수 없어요. Darvis를 다시 실행한 뒤 요청해 주세요.") // copy:prompt
        }
        return try await client.submit(TaskRequest(kind: .mission, prompt: "임무: " + goal, target: "Chrome"))
    }
}

public struct RecallHit: Sendable {
    public let date: Date
    public let prompt: String
    public let answer: String
    public init(date: Date, prompt: String, answer: String) {
        self.date = date; self.prompt = prompt; self.answer = answer
    }
}
