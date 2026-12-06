import Foundation
import DarvisCore

public enum GoalActor: Sendable, Equatable {
    case alex
    case heartbeat(UUID)
}

public struct GoalChange: Sendable, Equatable {
    public enum Check: Sendable, Equatable { case keep, clear, at(Date) }
    public var state: String?
    public var nextStep: String?
    public var nextCheck: Check
    public var status: Goal.Status?
    public var waiting: Bool?
    public init(state: String? = nil, nextStep: String? = nil, nextCheck: Check = .keep, status: Goal.Status? = nil, waiting: Bool? = nil) {
        self.state = state; self.nextStep = nextStep; self.nextCheck = nextCheck; self.status = status; self.waiting = waiting
    }
}

public enum GoalCreateResult: Sendable, Equatable {
    case made(Goal)
    case existing(Goal)
}

public protocol GoalControlling: Sendable {
    func create(title: String, doneWhen: String, context: String, projectPath: String?, by actor: GoalActor) async throws -> GoalCreateResult
    func goals() async -> [Goal]
    func update(_ id: UUID, _ change: GoalChange, by actor: GoalActor) async throws -> Goal
    func actor(forTurn turn: UUID?) async -> GoalActor
}

public struct GoalSnapshot: Sendable, Equatable {
    public var goals: [Goal]
    public var heartbeatOn: Bool
    public var health: RoutineStoreHealth
    public var running: UUID?
}

public actor GoalHeartbeat: GoalControlling {
    public typealias Run = @Sendable (TaskRequest, @escaping @Sendable (UUID) async -> Void) async -> RoutineRunResult
    public typealias Deliver = @Sendable (Goal, String) async -> Void
    public static let maxTurnsPerHour = 5
    static let deliveryLimit = 200
    static let beatLimit = 120
    public static let waitingLine = "허용 기다리는 중"
    public static let failurePrefix = "실패: "
    public static let cutOffLine = "앱 종료로 확인 끊김 · 다시 누르면 이어서 확인"

    private let store: GoalStore
    private let now: @Sendable () -> Date
    private let timeZone: @Sendable () -> TimeZone
    private let skip: @Sendable () -> String?
    private let runner: Run
    private let deliver: Deliver

    private var pass: Task<Void, Never>?
    private var lastPassHour: Date?
    private var started: (hour: Date, count: Int, goals: Set<UUID>)?
    private var current: (goal: UUID, task: UUID?)?

    public init(store: GoalStore, now: @escaping @Sendable () -> Date = { Date() }, timeZone: @escaping @Sendable () -> TimeZone = { .current },
                skip: @escaping @Sendable () -> String? = { nil }, run: @escaping Run, deliver: @escaping Deliver) {
        self.store = store; self.now = now; self.timeZone = timeZone; self.skip = skip; self.runner = run; self.deliver = deliver
    }

    public func setOnChange(_ handler: (@Sendable () -> Void)?) async {
        await store.setOnChange(handler)
    }

    public func launch() async {
        guard await store.health() == .ok, await store.state().goals.contains(where: { $0.checkStartedAt != nil }) else { return }
        let at = now()
        do {
            try await store.apply { state in
                for index in state.goals.indices where state.goals[index].checkStartedAt != nil {
                    state.goals[index].checkStartedAt = nil
                    if state.goals[index].status == .active { state.goals[index].waitingOnAlex = true }
                    state.goals[index].lastBeat = Goal.Beat(at: at, line: Self.cutOffLine)
                    state.goals[index].updatedAt = at
                }
            }
        } catch {
            FileHandle.standardError.write(Data("goal: cut-off checks not saved: \(error.localizedDescription)\n".utf8))
        }
    }

    public func tick() async {
        guard pass == nil, await store.health() == .ok, await store.state().heartbeatOn else { return }
        let hour = hourStart(now())
        guard lastPassHour != hour else { return }
        lastPassHour = hour
        startPass()
    }

    public func runNow() async {
        guard pass == nil, await store.health() == .ok, await store.state().heartbeatOn else { return }
        lastPassHour = hourStart(now())
        startPass()
    }

    public func idle() async {
        while let pass { await pass.value }
    }

    private func startPass() {
        let at = now()
        let due = Task { await store.state().due(at: at).map(\.id) }
        pass = Task { [weak self] in
            let ids = await due.value
            if !ids.isEmpty { await self?.runPass(ids) }
            await self?.passEnded()
        }
    }

    private func passEnded() { pass = nil }

    private func runPass(_ ids: [UUID]) async {
        for id in ids {
            let state = await store.state()
            guard state.heartbeatOn, await store.health() == .ok else { return }
            let at = now()
            guard let goal = state.goals.first(where: { $0.id == id }), goal.isDue(at: at) else { continue }
            let hour = hourStart(at)
            if started?.hour != hour { started = (hour, 0, []) }
            guard let count = started?.count, count < Self.maxTurnsPerHour else { return }
            guard started?.goals.contains(id) == false else { continue }
            if let reason = skip() {
                await beat(id, line: "건너뜀(한도): " + reason, waiting: false)
                continue
            }
            switch await mark(id, at: at) {
            case true?: break
            case false?: continue
            case nil: return
            }
            started?.count = count + 1
            started?.goals.insert(id)
            current = (id, nil)
            let request = TaskRequest(kind: .conversation, prompt: GoalPrompt.turn(goal, zone: timeZone()), target: "Darvis")
            let result = await runner(request) { [weak self] task in await self?.noteTask(task, goal: id) }
            current = nil
            await finish(goal, result)
        }
    }

    private func mark(_ id: UUID, at: Date) async -> Bool? {
        do {
            return try await store.apply { state -> Bool in
                guard let index = state.goals.firstIndex(where: { $0.id == id }) else { return false }
                state.goals[index].checkStartedAt = at
                return true
            }
        } catch {
            FileHandle.standardError.write(Data("goal: check not started for \(id): \(error.localizedDescription)\n".utf8))
            return nil
        }
    }

    private func noteTask(_ task: UUID, goal: UUID) {
        if current?.goal == goal { current?.task = task }
    }

    private func finish(_ goal: Goal, _ result: RoutineRunResult) async {
        var line: String, news: String?
        var waiting = false
        if result.askedApproval != nil || result.outcome == .needsYou {
            line = Self.waitingLine; waiting = true
        } else if result.outcome == .ok {
            switch RoutineQuiet.parse(result.text)?.marker {
            case .nothing?: line = RoutineQuiet.noUpdateDetail
            case .failed(let reason)?: line = Self.failurePrefix + reason
            case nil:
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty { line = RoutineQuiet.noUpdateDetail } else { line = text; news = text }
            }
        } else {
            line = Self.failurePrefix + (result.text.isEmpty ? result.outcome.title : result.text)
        }
        let stored = await beat(goal.id, line: line, waiting: waiting)
        guard let news else {
            if stored == nil, !waiting { await deliver(goal, "목표 기록 저장 실패: \(goal.title)") } // copy:prompt
            return
        }
        let title = stored?.title ?? goal.title
        let text = RoutineText.clean("\(title) · \(news)", limit: Self.deliveryLimit)
        await deliver(stored ?? goal, stored == nil ? text + " · 기록 저장 실패" : text) // copy:prompt
    }

    @discardableResult
    private func beat(_ id: UUID, line: String, waiting: Bool) async -> Goal? {
        let at = now()
        let cleaned = RoutineText.clean(line.split(whereSeparator: \.isNewline).first.map(String.init) ?? line, limit: Self.beatLimit)
        do {
            return try await store.apply { state -> Goal? in
                guard let index = state.goals.firstIndex(where: { $0.id == id }) else { return nil }
                state.goals[index].lastBeat = Goal.Beat(at: at, line: cleaned)
                state.goals[index].checkStartedAt = nil
                if waiting, state.goals[index].status == .active { state.goals[index].waitingOnAlex = true }
                state.goals[index].updatedAt = at
                return state.goals[index]
            }
        } catch {
            FileHandle.standardError.write(Data("goal: heartbeat line not saved for \(id): \(error.localizedDescription)\n".utf8))
            return nil
        }
    }

    public static func usageSkip(_ snapshot: PlanUsageSnapshot, conversation: ModelPreferences.Conversation, now: Date) -> String? {
        let agent: UsageAgent?
        switch conversation {
        case .gpt: agent = .codex
        case .claude: agent = .claude
        case .antigravity, .local: agent = nil
        }
        return agent.flatMap { UsageGauge.skipReason(snapshot, agent: $0, now: now) }
    }

    private func hourStart(_ date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone()
        return calendar.dateInterval(of: .hour, for: date)?.start ?? date
    }

    public func actor(forTurn turn: UUID?) -> GoalActor {
        guard let current else { return .alex }
        if current.task == nil || turn == nil || current.task == turn { return .heartbeat(current.goal) }
        return .alex
    }

    public func goals() async -> [Goal] { await store.state().goals }

    public func snapshot() async -> GoalSnapshot {
        let state = await store.state()
        return GoalSnapshot(goals: state.goals, heartbeatOn: state.heartbeatOn, health: await store.health(), running: current?.goal)
    }

    static func refuse(_ text: String) -> DarvisError { .unsupported(text) }
    static let notFound = "그런 목표 없음 · list_goals로 id 확인" // copy:prompt

    public func create(title: String, doneWhen: String, context: String, projectPath: String?, by actor: GoalActor) async throws -> GoalCreateResult {
        guard actor == .alex else { throw Self.refuse("목표 확인 중에는 새 목표를 만들지 않아요.") } // copy:prompt
        let title = SecretText.scrub(title).trimmingCharacters(in: .whitespacesAndNewlines)
        let done = SecretText.scrub(doneWhen).trimmingCharacters(in: .whitespacesAndNewlines)
        let context = SecretText.scrub(context).trimmingCharacters(in: .whitespacesAndNewlines)
        let path = projectPath.map { SecretText.scrub($0).trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        guard !title.isEmpty, title.count <= Goal.titleLimit else { throw Self.refuse("목표 이름은 1–\(Goal.titleLimit)자로 써 주세요.") } // copy:prompt
        guard !done.isEmpty, done.count <= Goal.doneLimit else { throw Self.refuse("완료 조건은 1–\(Goal.doneLimit)자로 써 주세요.") } // copy:prompt
        guard context.count <= Goal.contextLimit else { throw Self.refuse("맥락은 \(Goal.contextLimit)자 이하로 써 주세요.") } // copy:prompt
        guard (path?.count ?? 0) <= Goal.projectLimit else { throw Self.refuse("프로젝트 폴더는 \(Goal.projectLimit)자 이하로 써 주세요.") } // copy:prompt
        let at = now()
        let made = Goal(title: title, doneWhen: done, context: context, projectPath: path, createdAt: at)
        let key = Goal.titleKey(title)
        return try await store.apply { state in
            if let existing = state.goals.first(where: { $0.status.isOpen && Goal.titleKey($0.title) == key }) { return .existing(existing) }
            guard state.goals.filter(\.status.isOpen).count < GoalStore.maxOpen else { throw GoalStoreError.full }
            state.goals.append(made)
            return .made(made)
        }
    }

    public func update(_ id: UUID, _ change: GoalChange, by actor: GoalActor) async throws -> Goal {
        let at = now()
        if case .at(let date) = change.nextCheck, date.timeIntervalSince(at) > 366 * 86_400 { throw Self.refuse("다음 확인은 1년 안으로 정해 주세요.") } // copy:prompt
        let state = change.state.map { RoutineText.clean($0.trimmingCharacters(in: .whitespacesAndNewlines), limit: Goal.stateLimit) }
        let next = change.nextStep.map { RoutineText.clean($0.trimmingCharacters(in: .whitespacesAndNewlines), limit: Goal.nextStepLimit) }
        return try await store.apply { stored in
            guard let index = stored.goals.firstIndex(where: { $0.id == id }) else { throw Self.refuse(Self.notFound) }
            var goal = stored.goals[index]
            if case .heartbeat(let checking) = actor {
                guard checking == id else { throw Self.refuse("확인 중인 목표만 바꿀 수 있어요.") } // copy:prompt
                guard goal.status == .active else { throw Self.refuse("목표가 바뀌어 저장하지 않았어요.") } // copy:prompt
                if let status = change.status, ![Goal.Status.active, .completed, .abandoned].contains(status) {
                    throw Self.refuse("멈춤은 Alex만 정해요.") // copy:prompt
                }
                if change.waiting == false, goal.waitingOnAlex { throw Self.refuse("Alex 기다림은 Alex만 풀어요.") } // copy:prompt
            }
            if let state { goal.state = state }
            if let next { goal.nextStep = next }
            switch change.nextCheck {
            case .keep: break
            case .clear: goal.nextCheck = nil
            case .at(let date): goal.nextCheck = date
            }
            if let status = change.status { goal.status = status }
            if let waiting = change.waiting { goal.waitingOnAlex = waiting }
            if actor == .alex, goal.waitingOnAlex, stored.goals[index].waitingOnAlex, change.waiting != true {
                goal.waitingOnAlex = false
                if case .keep = change.nextCheck { goal.nextCheck = nil }
            }
            goal.updatedAt = at
            stored.goals[index] = goal
            return goal
        }
    }

    public func pause(_ id: UUID) async throws -> Goal { try await update(id, GoalChange(status: .paused), by: .alex) }

    public func resume(_ id: UUID) async throws -> Goal {
        let at = now()
        return try await store.apply { state in
            guard let index = state.goals.firstIndex(where: { $0.id == id }) else { throw Self.refuse(Self.notFound) }
            if state.goals[index].waitingOnAlex { state.goals[index].nextCheck = nil }
            state.goals[index].status = .active
            state.goals[index].waitingOnAlex = false
            state.goals[index].updatedAt = at
            return state.goals[index]
        }
    }

    public func abandon(_ id: UUID) async throws -> Goal { try await update(id, GoalChange(status: .abandoned), by: .alex) }

    public func remove(_ id: UUID) async throws {
        try await store.apply { state in
            guard let goal = state.goals.first(where: { $0.id == id }) else { throw Self.refuse(Self.notFound) }
            guard !goal.status.isOpen else { throw Self.refuse("끝난 목표만 지울 수 있어요.") } // copy:prompt
            state.goals.removeAll { $0.id == id }
        }
    }

    public func setHeartbeat(_ on: Bool) async throws {
        try await store.apply { $0.heartbeatOn = on }
    }
}
