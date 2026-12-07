import Foundation
import DarvisCore

public enum HostRPC {
    public static func handle(_ data: Data, client: HostClient) async throws -> Data {
        try Task.checkCancellation()
        let reply: HostReply
        do {
            guard data.count <= PairedTransport.maxRequestBytes else { throw DarvisError.invalidRequest }
            let call = try JSONDecoder().decode(HostCall.self, from: data)
            switch call {
            case .taskSnapshot(let cursor): reply = .taskSnapshot(try await client.taskSnapshot(cursor: cursor))
            case .taskDelta(let sinceRevision): reply = .taskDelta(try await client.taskDelta(sinceRevision: sinceRevision))
            case .resumeWorkPlan(let id, let generation): reply = .task(shown(try await client.resumeWorkPlan(id, generation: generation)))
            case .prepareWorkPlan(let goal): reply = .workPlan(try await client.prepareWorkPlan(goal))
            case .prepareCodexPrompt(let text, let project, let parent, let requestID):
                reply = .codexPrompt(try await client.prepareCodexPrompt(text, projectPath: project, parentTaskID: parent, requestID: requestID))
            case .cancelCodexPrompt(let requestID): try await client.cancelCodexPrompt(requestID); reply = .acknowledged
            case .submitCodex(let request): reply = .task(shown(try await client.submitCodex(request)))
            case .openCodexThread(let id): reply = .task(shown(try await client.openCodexThread(id)))
            case .info:
                var info = await client.connectionInfo()
                info.supportsTaskDelta = true
                info.supportsAddressee = PhoneAddressee.bound != nil ? true : nil
                info.supportsThoughts = HostThoughts.bound != nil ? true : nil
                info.supportsPages = HostPages.bound != nil ? true : nil
                info.supportsUsage = UsageBoard.shared.bound ? true : nil
                info.supportsAgentInbox = AgentInboxSwitch.isEnabled ? true : nil
                info.supportsAgentPush = true
                info.supportsMissionWindow = true
                info.supportsTaskActivity = true
                info.supportsTodayEvents = HostTodayEvents.bound != nil ? true : nil
                info.supportsTaskDetail = true
                info.supportsPRCards = true
                info.supportsMacStatus = true
                info.supportsDecisionPush = HostDecisionPush.bound != nil ? true : nil
                info.supportsCourier = AgentInboxSwitch.isEnabled ? true : nil
                reply = .info(info)
            case .list(let offset), .listIncludingConversations(let offset), .listIncludingMissions(let offset), .listIncludingWorkPlans(let offset):
                let fetched = try await client.listTasks()
                let all: [TaskRecord]
                if case .listIncludingWorkPlans = call { all = fetched } else { all = fetched.filter { $0.kind != .workPlan } }
                let records: [TaskRecord]
                switch call {
                case .list: records = all.filter { $0.kind != .conversation && $0.kind != .mission }
                case .listIncludingConversations: records = all.filter { $0.kind != .mission }
                default: records = all
                }
                guard offset >= 0, offset <= records.count else { throw DarvisError.invalidRequest }
                var page: [TaskRecord] = []
                var size = 0
                var index = offset
                while index < records.count {
                    let shownRecord = ReplyFrame.fit(records[index])
                    let bytes = ReplyFrame.encoded(shownRecord)
                    if !page.isEmpty, size + bytes > ReplyFrame.pageBudget { break }
                    page.append(shownRecord); size += bytes
                    index += 1
                }
                reply = .tasks(page, nextOffset: index < records.count ? index : nil)
            case .submit(let request):
                reply = .task(shown(try await client.submit(request)))
            case .cancel(let id): reply = .task(shown(try await client.cancel(id)))
            case .followUp(let id, let text, let requestID):
                reply = .task(shown(try await client.followUp(id, text: text, requestID: requestID)))
            case .followUpTurn(let id, let text, let requestID, let engine):
                guard let engine = ConversationEngine(rawValue: engine) else { throw DarvisError.invalidRequest }
                reply = .task(shown(try await client.followUp(id, text: text, requestID: requestID, spoken: false, attachments: [],
                                                              turnEngine: engine)))
            case .followUpPick(let id, let text, let requestID, let pick):
                reply = .task(shown(try await client.followUp(id, text: text, requestID: requestID, pick: pick)))
            case .answer(let id, let submission):
                reply = .task(shown(try await client.answer(id, submission: submission)))
            case .recover(let id): reply = .task(shown(try await client.recover(id)))
            case .decideApproval(let id, var submission):
                submission.wholeDraft = nil
                submission.fromPairedDevice = true
                reply = .task(shown(try await client.decideApproval(id, submission: submission)))
            case .steer(let id, let text, let requestID): reply = .task(shown(try await client.steer(id, text: text, requestID: requestID)))
            case .steerAfterDone(let id, let text, let requestID):
                reply = .task(shown(try await client.steerAfterDone(id, text: text, requestID: requestID)))
            case .continueRun(let id, let answer, let requestID):
                reply = .task(shown(try await client.continueRun(id, answer: answer, requestID: requestID)))
            case .cancelAutoContinue(let id, let requestID):
                reply = .task(shown(try await client.cancelAutoContinue(id, requestID: requestID)))
            case .speechStart(let text, let requestID):
                try await HostSpeech.shared.start(text, requestID: requestID); reply = .acknowledged
            case .speechRead(let requestID, let offset):
                let part = try await HostSpeech.shared.read(requestID, offset: offset)
                reply = .speech(pcm: part.pcm, done: part.done)
            case .speechCancel(let requestID): await HostSpeech.shared.cancel(requestID); reply = .acknowledged
            case .addresseeJudge(let line, let context):
                reply = .addressee(try await addressee(line, context: context))
            case .addresseeWarm:
                guard let service = PhoneAddressee.bound else { throw DarvisError.unsupported(addresseeUnsupported) }
                Task.detached { await service.warm() }
                reply = .acknowledged
            case .thoughtList(let offset): reply = try HostThoughts.list(offset: offset)
            case .thoughtRead(let id, let name, let offset): reply = try HostThoughts.read(id: id, name: name, offset: offset)
            case .pageList: reply = try HostPages.list()
            case .pageRead(let id): reply = try HostPages.read(id: id)
            case .usage: reply = .usage(UsageBoard.shared.snapshot)
            case .agentInbox:
                guard let view = AgentInboxBoard.shared.phoneView() else { throw DarvisError.unsupported("에이전트 세션 꺼짐") }
                reply = .agentInbox(view)
            case .decideAgentPermission(let id, let digest, let allow):
                guard AgentInboxSwitch.isEnabled,
                      AgentPermissionDesk.shared.decide(id, digest: digest, decision: allow ? .allow : .deny, fromPhone: true) else {
                    throw DarvisError.unsupported("확인 끝남")
                }
                reply = .acknowledged
            case .answerAgentAsk(let id, let digest, let allow, let answer):
                guard AgentInboxSwitch.isEnabled,
                      AgentPermissionDesk.shared.decide(id, digest: digest, decision: allow ? .allow : .deny, answer: answer, fromPhone: true) else {
                    throw DarvisError.unsupported("확인 끝남")
                }
                reply = .acknowledged
            case .agentPushRegister, .agentPushUnregister:
                reply = try agentPush(call)
            case .missionShot(let id): reply = .missionShot(try await client.missionShot(id))
            case .missionFront(let id): try await client.missionFront(id); reply = .acknowledged
            case .missionResume(let id): try await client.missionResume(id); reply = .acknowledged
            case .taskActivityRegister:
                guard let pairing = TaskActivityPush.shared.currentPairing else { throw DarvisError.invalidRequest }
                reply = try taskActivity(call, records: try await client.listTasks(), pairing: pairing)
            case .decisionPushRegister, .decisionPushUnregister, .decisionAway, .setDecisionAway:
                reply = try await decisionPush(call)
            case .todayEvents(let from, let to):
                guard let driver = HostTodayEvents.bound else { throw DarvisError.unsupported(HostTodayEvents.unsupported) }
                reply = .todayEvents(try await HostTodayEvents.read(from: from, to: to, driver: driver))
            case .taskDetail(let id):
                reply = .taskDetail(try await TaskDetailRead.detail(id, tasks: try await client.listTasks()))
            case .mergePR(let id, let repo, let number, let head):
                reply = .prMerge(await TaskDetailRead.merge(taskID: id, repo: repo, number: number, head: head, tasks: try await client.listTasks()))
            case .rerunCI(let id, let repo, let number, let head):
                reply = .ciRerun(await TaskDetailRead.rerunCI(taskID: id, repo: repo, number: number, head: head, tasks: try await client.listTasks()))
            case .macStatus: reply = .macStatus(try await MacStatusRead.read())
            case .courierAsks:
                guard AgentInboxSwitch.isEnabled else { throw DarvisError.unsupported("에이전트 세션 꺼짐") }
                reply = .courierAsks(CourierDesk.shared.items())
            case .courierAnswer(let id, let answer):
                guard AgentInboxSwitch.isEnabled, CourierDesk.shared.answer(id, answer) else { throw DarvisError.unsupported("확인 끝남") }
                reply = .acknowledged
            }
        } catch is CancellationError { throw CancellationError() }
        catch let error as DarvisError { reply = .failure(error.localizedDescription) }
        catch { reply = .failure("요청을 처리하지 못했어요. Mac의 작업 상태를 확인해 주세요.") }
        return try ReplyFrame.data(reply)
    }

    package static func agentPush(_ call: HostCall, push: AgentPush = .shared) throws -> HostReply {
        switch call {
        case .agentPushRegister(let token, let environment): try push.register(token, environment: environment)
        case .agentPushUnregister(let token): try push.unregister(token)
        default: throw DarvisError.invalidRequest
        }
        return .acknowledged
    }

    package static func taskActivity(_ call: HostCall, records: [TaskRecord], pairing: String? = nil,
                                     push: TaskActivityPush = .shared) throws -> HostReply {
        guard case .taskActivityRegister(let token, let activity, let taskID, let environment, let shown) = call else {
            throw DarvisError.invalidRequest
        }
        try push.register(token, activity: activity, taskID: taskID, environment: environment, shown: shown, records: records, pairing: pairing)
        return .acknowledged
    }

    @discardableResult
    package static func decisionPush(_ call: HostCall, push: AgentPush = .shared,
                                     binding: HostDecisionPush.Binding? = HostDecisionPush.bound) async throws -> HostReply {
        guard let binding else { throw DarvisError.unsupported(HostDecisionPush.unsupported) }
        guard push.isPaired else { throw DarvisError.invalidRequest }
        switch call {
        case .decisionPushRegister(let token, let environment): try push.registerDecision(token, environment: environment)
        case .decisionPushUnregister(let token): try push.unregisterDecision(token)
        case .decisionAway: return .decisionAway(await binding.away())
        case .setDecisionAway(let on):
            await binding.setAway(on)
            return .decisionAway(await binding.away())
        default: throw DarvisError.invalidRequest
        }
        return .acknowledged
    }

    static let addresseeUnsupported = "이 Mac은 통화의 말 가려듣기를 하지 않아요."

    public static func addressee(_ line: String, context: AddresseeContext, service: PhoneAddressee? = PhoneAddressee.bound) async throws -> AddresseeVerdict {
        guard let service else { throw DarvisError.unsupported(addresseeUnsupported) }
        guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, line.count <= 2_000, context.lines.count <= 24,
              context.lines.allSatisfy({ $0.text.count <= 2_000 }), (context.frontApp?.count ?? 0) <= 200 else { throw DarvisError.invalidRequest }
        return await service.judge(line, context: context)
    }
    private static func shown(_ record: TaskRecord) -> TaskRecord { PhoneTaskFilter.record(record) }

}

public enum HostDecisionPush {
    public struct Binding: Sendable {
        public let away: @MainActor @Sendable () -> Bool
        public let setAway: @MainActor @Sendable (Bool) -> Void
        public init(away: @escaping @MainActor @Sendable () -> Bool, setAway: @escaping @MainActor @Sendable (Bool) -> Void) {
            self.away = away; self.setAway = setAway
        }
    }
    static let unsupported = "이 Mac은 결정 알림 미지원"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var binding: Binding?

    public static var bound: Binding? { lock.withLock { binding } }
    public static func bind(_ next: Binding?) { lock.withLock { binding = next } }
}

public enum HostTodayEvents {
    static let unsupported = "이 Mac은 오늘 일정 미지원"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var driver: (any MacPresenceDriver)?

    public static var bound: (any MacPresenceDriver)? { lock.withLock { driver } }
    public static func bind(_ next: (any MacPresenceDriver)?) { lock.withLock { driver = next } }

    public static func read(from: Date, to: Date, driver: any MacPresenceDriver) async throws -> TodayEvents {
        guard from < to, to.timeIntervalSince(from) <= TodayEvents.maxRange else { throw DarvisError.invalidRequest }
        guard await driver.calendarAccess() else { return .unavailable }
        let read: [CalendarEventInfo]
        do { read = try await driver.events(from: from, to: to) } catch { return .unavailable }
        guard await driver.calendarAccess() else { return .unavailable }
        let events = read.map { TodayEvent(title: $0.title, start: $0.start, end: $0.end, allDay: $0.allDay, location: $0.location) }
        return TodayEvents(events: TodayEvents.overlapping(events, from: from, to: to), available: true)
    }
}
