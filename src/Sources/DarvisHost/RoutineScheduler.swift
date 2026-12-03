import Foundation
import DarvisCore

public struct RoutineRunResult: Sendable, Equatable {
    public var outcome: RoutineOutcome
    public var text: String
    public var askedApproval: String?
    public init(outcome: RoutineOutcome, text: String, askedApproval: String? = nil) {
        self.outcome = outcome; self.text = text; self.askedApproval = askedApproval
    }
}

public struct RoutineHost: Sendable {
    public var submit: @Sendable (TaskRequest, Bool) async throws -> TaskRecord
    public var cancel: @Sendable (UUID) async -> Void
    public var record: @Sendable (UUID) async -> TaskRecord?
    public var changes: @Sendable () -> AsyncStream<Void>
    public var allowedProjects: @Sendable () async -> [String]
    public init(submit: @escaping @Sendable (TaskRequest, Bool) async throws -> TaskRecord, cancel: @escaping @Sendable (UUID) async -> Void,
                record: @escaping @Sendable (UUID) async -> TaskRecord?, changes: @escaping @Sendable () -> AsyncStream<Void>,
                allowedProjects: @escaping @Sendable () async -> [String]) {
        self.submit = submit; self.cancel = cancel; self.record = record; self.changes = changes; self.allowedProjects = allowedProjects
    }

    public static func live(client: HostClient, store: TaskStore) -> RoutineHost {
        RoutineHost(submit: { request, standing in try await client.submit(request, standingRules: standing) },
                    cancel: { id in _ = try? await client.cancel(id) },
                    record: { id in await store.get(id) },
                    changes: { client.changes() },
                    allowedProjects: { await client.allowedProjectPaths() })
    }
}

public final class RoutineChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    private var reads = 0
    private var nextID: UInt64 = 0
    private var waiter: (id: UInt64, continuation: CheckedContinuation<Void, Never>)?
    public init() {}
    public var checks: Int { lock.withLock { reads } }

    public func raise() {
        let parked = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard let waiter else { raised = true; return nil }
            self.waiter = nil
            return waiter.continuation
        }
        parked?.resume()
    }

    public func wait(upTo interval: Duration) async {
        let deadline = ContinuousClock.now + interval
        let id = lock.withLock { nextID += 1; return nextID }
        let timer = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            self?.wake(id)
        }
        defer { timer.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let (now, previous) = lock.withLock { () -> (Bool, CheckedContinuation<Void, Never>?) in
                    reads += 1
                    if raised { raised = false; return (true, nil) }
                    if Task.isCancelled || ContinuousClock.now >= deadline { return (true, nil) }
                    let previous = waiter?.continuation
                    waiter = (id, continuation)
                    return (false, previous)
                }
                previous?.resume()
                if now { continuation.resume() }
            }
        } onCancel: { [weak self] in
            self?.wake(id)
        }
    }

    private func wake(_ id: UInt64) {
        let parked = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard let waiter, waiter.id == id else { return nil }
            self.waiter = nil
            return waiter.continuation
        }
        parked?.resume()
    }
}

public struct RoutineExecutor: Sendable {
    public static let timeoutText = "20분 안에 끝나지 않았어요"
    let host: RoutineHost
    let pollInterval: Duration
    let timeout: Duration
    let cancelWait: Duration
    let usage: @Sendable () -> PlanUsageSnapshot
    let now: @Sendable () -> Date
    let playbooks: @Sendable () -> [Playbook]

    public static let promptPrefix = "[루틴 · " // copy:prompt

    public init(host: RoutineHost, pollInterval: Duration = .seconds(2), timeout: Duration = .seconds(1_200), cancelWait: Duration = .seconds(30),
                usage: @escaping @Sendable () -> PlanUsageSnapshot = { .empty }, now: @escaping @Sendable () -> Date = Date.init,
                playbooks: @escaping @Sendable () -> [Playbook] = { PlaybookCatalog.builtIn }) {
        self.host = host; self.pollInterval = pollInterval; self.timeout = timeout; self.cancelWait = cancelWait
        self.usage = usage; self.now = now; self.playbooks = playbooks
    }

    public func run(_ routine: Routine, onTask: @escaping @Sendable (UUID) async -> Void) async -> RoutineRunResult {
        let prefix = Self.promptPrefix + "\(routine.title)] "
        let request: TaskRequest
        switch routine.action {
        case .remind(let text):
            return RoutineRunResult(outcome: .ok, text: text)
        case .ask(let prompt):
            var turn = prefix + prompt + "\n" + RoutineQuiet.instruction
            if let reference = routine.playbook {
                guard let playbook = PlaybookCatalog.playbook(reference.id, in: playbooks()) else {
                    return RoutineRunResult(outcome: .failed, text: PlaybookCatalog.missing)
                }
                turn = Self.playbookTurn(routine.title, playbook, settings: reference.settings)
            }
            request = TaskRequest(kind: .conversation, prompt: turn, target: "Darvis")
        case .agent(let prompt, let projectPath):
            if let reason = UsageGauge.skipReason(usage(), agent: .codex, now: now()) {
                return RoutineRunResult(outcome: .skippedLimit, text: reason)
            }
            request = TaskRequest(kind: .codex, prompt: prefix + prompt + "\n" + RoutineQuiet.instruction, target: "Mac", projectPath: projectPath)
        }
        return await follow(request, onTask: onTask)
    }

    static func playbookTurn(_ title: String, _ playbook: Playbook, settings: String) -> String {
        promptPrefix + "\(title)] " + PlaybookCatalog.prompt(playbook, settings: settings) + "\n" + RoutineQuiet.instruction
    }

    public func follow(_ request: TaskRequest, onTask: @escaping @Sendable (UUID) async -> Void) async -> RoutineRunResult {
        let record: TaskRecord
        do { record = try await host.submit(request, false) }
        catch {
            if let reason = RoutineLogin.reason(error.localizedDescription) { return RoutineRunResult(outcome: .skippedLogin, text: reason) }
            return RoutineRunResult(outcome: .failed, text: error.localizedDescription)
        }
        await onTask(record.id)
        let flag = RoutineChangeFlag()
        let changes = host.changes
        let listener = Task { for await _ in changes() { flag.raise() } }
        defer { listener.cancel() }
        var asked: String?
        var deadline = ContinuousClock.now + timeout
        var lastTick = ContinuousClock.now
        while true {
            let current = await host.record(record.id)
            let tick = ContinuousClock.now
            if current?.status == .awaitingInput { deadline += tick - lastTick }
            lastTick = tick
            if asked == nil { asked = current.flatMap(Self.approvalLine) }
            guard let current else { return RoutineRunResult(outcome: .failed, text: "작업 기록을 찾지 못했어요", askedApproval: asked) }
            if current.status.isTerminal { return Self.result(current, asked: asked) }
            if Task.isCancelled {
                await host.cancel(record.id)
                _ = await waitTerminal(record.id)
                return RoutineRunResult(outcome: .cancelled, text: "루틴을 지워 실행을 멈췄어요", askedApproval: asked)
            }
            if ContinuousClock.now >= deadline {
                await host.cancel(record.id)
                var final: TaskRecord?
                while !Task.isCancelled {
                    if let current = await host.record(record.id), current.status.isTerminal { final = current; break }
                    await flag.wait(upTo: pollInterval)
                }
                if asked == nil { asked = final.flatMap(Self.approvalLine) }
                return RoutineRunResult(outcome: .failed, text: Self.timeoutText, askedApproval: asked)
            }
            await flag.wait(upTo: pollInterval)
        }
    }

    func waitTerminal(_ id: UUID) async -> TaskRecord? {
        let deadline = ContinuousClock.now + cancelWait
        while ContinuousClock.now < deadline {
            if let record = await host.record(id), record.status.isTerminal { return record }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    static func result(_ record: TaskRecord, asked: String?) -> RoutineRunResult {
        let asked = asked ?? approvalLine(record)
        switch record.status {
        case .completed:
            return RoutineRunResult(outcome: asked == nil ? .ok : .needsYou, text: record.result ?? record.progress, askedApproval: asked)
        case .cancelled:
            return RoutineRunResult(outcome: .cancelled, text: record.progress, askedApproval: asked)
        case .failed where asked == nil, .unknown where asked == nil:
            if let error = record.error, !error.hasPrefix(ProviderRun.unconfirmedStart), let reason = RoutineLogin.reason(error) {
                return RoutineRunResult(outcome: .skippedLogin, text: reason)
            }
            return RoutineRunResult(outcome: .failed, text: record.error ?? record.progress)
        default:
            return RoutineRunResult(outcome: .failed, text: record.error ?? record.progress, askedApproval: asked)
        }
    }

    static func approvalLine(_ record: TaskRecord) -> String? {
        let approval = record.pendingApproval ?? record.approvalHistory?.first { $0.automatic != true }?.approval
        guard let approval else { return nil }
        let what = approval.command ?? approval.files.map(\.path).joined(separator: ", ")
        let line = (what.split(separator: "\n").first.map(String.init) ?? what) + (approval.cwd.map { " (\($0))" } ?? "")
        return RoutineText.clean(line, limit: 200)
    }
}

public protocol RoutineControlling: Sendable {
    func create(title: String, schedule: RoutineSchedule, action: RoutineAction, delivery: RoutineDelivery) async throws -> Routine
    func routines() async -> [Routine]
    func currentRoutines() -> [Routine]
    func pause(_ id: UUID) async throws -> Routine
    func resume(_ id: UUID) async throws -> Routine
    func delete(_ id: UUID) async throws
    func test(_ id: UUID) async throws
    func allowedProjects() async -> [String]
    func adopt(_ playbook: Playbook, schedule: RoutineSchedule?, settings: String?, replace: Bool) async throws -> PlaybookAdoption
}

public extension RoutineControlling {
    func adopt(_ playbook: Playbook, schedule: RoutineSchedule?, settings: String?, replace: Bool) async throws -> PlaybookAdoption {
        throw DarvisError.unsupported("이 Darvis는 절차서를 채택하지 못해요.") // copy:prompt
    }
}

public enum PlaybookAdoption: Sendable, Equatable {
    case created(Routine), replaced(Routine), exists(Routine)
}

public struct RoutineSnapshot: Sendable {
    public var routines: [Routine]
    public var runs: [RoutineRun]
    public var inFlight: Set<UUID>
    public var health: RoutineStoreHealth
    public init(routines: [Routine], runs: [RoutineRun], inFlight: Set<UUID>, health: RoutineStoreHealth) {
        self.routines = routines; self.runs = runs; self.inFlight = inFlight; self.health = health
    }
}

final class RoutineMirror: @unchecked Sendable {
    private let lock = NSLock()
    private var routines: [Routine] = []
    func set(_ value: [Routine]) { lock.withLock { routines = value } }
    var value: [Routine] { lock.withLock { routines } }
}

public actor RoutineScheduler: RoutineControlling {
    public typealias Run = @Sendable (Routine, @escaping @Sendable (UUID) async -> Void) async -> RoutineRunResult
    public typealias Deliver = @Sendable (Routine, String) async -> Void
    public static let launchPauseNote = "앱이 실행 중에 꺼져 멈췄어요. 이전 실행이 끝났는지 확인한 뒤 재개하세요."
    static let lateThreshold: TimeInterval = 120
    static let deliveryLimit = 200

    private struct Flight {
        var runID: UUID
        var task: Task<Void, Never>?
        var taskID: UUID?
        var batch: String?
    }

    private let store: RoutineStore
    private let host: RoutineHost?
    private let now: @Sendable () -> Date
    private let timeZone: @Sendable () -> TimeZone
    private let allowTestIntervals: Bool
    private let cancelWait: Duration
    private let cancelPoll: Duration
    private let runner: Run
    private let deliver: Deliver
    private var inFlight: [UUID: Flight] = [:]
    private var settling: Set<UUID> = []
    private var closing: Set<UUID> = []
    private nonisolated let mirror = RoutineMirror()

    public init(store: RoutineStore, host: RoutineHost? = nil, now: @escaping @Sendable () -> Date = { Date() },
                timeZone: @escaping @Sendable () -> TimeZone = { .current }, allowTestIntervals: Bool = false,
                cancelWait: Duration = .seconds(30), cancelPoll: Duration = .milliseconds(200),
                run: @escaping Run, deliver: @escaping Deliver) {
        self.store = store; self.host = host; self.now = now; self.timeZone = timeZone
        self.allowTestIntervals = allowTestIntervals; self.cancelWait = cancelWait; self.cancelPoll = cancelPoll
        self.runner = run; self.deliver = deliver
    }

    public func launch() async {
        await refresh()
        let state = await store.state()
        let cut = Set(state.runs.filter { $0.endedAt == nil }.map(\.routineID))
        let pausing = state.routines.filter { cut.contains($0.id) && $0.action.usesHost && !$0.paused }
        if !cut.isEmpty {
            let at = now()
            let ids = Set(pausing.map(\.id))
            do {
                try await store.apply { state in
                    for index in state.runs.indices where state.runs[index].endedAt == nil {
                        state.runs[index].endedAt = at
                        if state.runs[index].outcome == .waiting { state.runs[index].outcome = .failed }
                    }
                    for index in state.routines.indices where ids.contains(state.routines[index].id) {
                        state.routines[index].paused = true
                        state.routines[index].note = Self.launchPauseNote
                    }
                }
            } catch {
                for routine in (pausing.isEmpty ? state.routines.filter { cut.contains($0.id) } : pausing) { await saveFailed(routine) }
                await refresh()
                return
            }
            for routine in pausing { await deliver(routine, "루틴 멈춤: \(routine.title) · 앱 종료로 이전 실행 확인 필요") }
        }
        await timeZoneChanged()
    }

    public func wake() async { await tick() }

    public func tick() async {
        guard await store.health() == .ok else { return }
        let at = now(), zone = timeZone()
        for routine in await store.state().routines where !routine.paused {
            guard let fire = routine.nextFire, fire <= at else { continue }
            guard await handleDue(routine, fire: fire, now: at, zone: zone) else { break }
        }
        await syncWaiting()
        await refresh()
    }

    private func syncWaiting() async {
        guard let host else { return }
        let flights = inFlight.values.compactMap { flight in flight.taskID.map { (runID: flight.runID, taskID: $0) } }
        guard !flights.isEmpty else { return }
        var want: [UUID: Bool] = [:]
        for flight in flights where !settling.contains(flight.runID) && !closing.contains(flight.runID) {
            let status = await host.record(flight.taskID)?.status
            want[flight.runID] = status == .awaitingInput || status == .awaitingApproval
        }
        let rows = await store.state().runs
        let changes = want.filter { runID, waiting in
            guard let row = rows.first(where: { $0.id == runID }), row.endedAt == nil else { return false }
            return (row.outcome == .waiting) != waiting
        }
        guard !changes.isEmpty, await store.health() == .ok else { return }
        _ = try? await store.apply(keepOnFailure: true) { state in
            for (runID, waiting) in changes {
                guard let index = state.runs.firstIndex(where: { $0.id == runID }), state.runs[index].endedAt == nil else { continue }
                state.runs[index].outcome = waiting ? .waiting : .failed
            }
        }
    }

    public func timeZoneChanged() async {
        await tick()
        guard await store.health() == .ok else { return }
        let at = now(), zone = timeZone()
        _ = try? await store.apply { state in
            for index in state.routines.indices where !state.routines[index].paused && state.routines[index].nextFire != nil {
                if case .once = state.routines[index].schedule { continue }
                state.routines[index].nextFire = state.routines[index].next(after: at, in: zone)
            }
        }
        await refresh()
    }

    private func handleDue(_ routine: Routine, fire: Date, now at: Date, zone: TimeZone) async -> Bool {
        let id = routine.id
        let next = routine.next(after: at, in: zone)
        let slots = routine.dueSlots(from: fire, to: at, in: zone)
        @Sendable func claim(_ state: inout RoutineState, _ rows: [RoutineRun]) -> Bool {
            guard let index = state.routines.firstIndex(where: { $0.id == id && !$0.paused && $0.nextFire == fire }) else { return false }
            state.routines[index].nextFire = next
            state.runs.append(contentsOf: rows)
            return true
        }
        func missedRow(_ count: Int) -> RoutineRun {
            RoutineRun(routineID: id, routineTitle: routine.title, scheduledFor: fire, startedAt: at, endedAt: at,
                       outcome: .missed, detail: RoutineText.clean("놓친 루틴: \(routine.title) (\(count)번)", limit: Self.deliveryLimit),
                       missedCount: count)
        }
        if inFlight[id] != nil {
            let row = RoutineRun(routineID: id, routineTitle: routine.title, scheduledFor: fire, startedAt: at, endedAt: at,
                                 outcome: .skippedOverlap, detail: "앞 실행이 아직 끝나지 않아 건너뛰었어요")
            do { try await store.apply { claim(&$0, [row]) } } catch { await saveFailed(routine); return false }
            return true
        }
        if at.timeIntervalSince(slots.latest) > routine.grace {
            let row = missedRow(slots.count)
            let applied: Bool
            do { applied = try await store.apply { claim(&$0, [row]) } } catch { await saveFailed(routine); return false }
            if applied { await deliver(routine, row.detail) }
            return true
        }
        let runID = UUID()
        inFlight[id] = Flight(runID: runID)
        var rows = slots.count > 1 ? [missedRow(slots.count - 1)] : []
        rows.append(RoutineRun(id: runID, routineID: id, routineTitle: routine.title, scheduledFor: slots.latest, startedAt: at,
                               outcome: .failed, detail: RoutineRun.unfinishedDetail))
        let claimed = rows
        let applied: Bool
        do { applied = try await store.apply(protecting: runID) { claim(&$0, claimed) } }
        catch { inFlight.removeValue(forKey: id); await saveFailed(routine); return false }
        guard applied else { inFlight.removeValue(forKey: id); return true }
        start(routine, runID: runID, late: at.timeIntervalSince(slots.latest))
        return true
    }

    private func start(_ routine: Routine, runID: UUID, late: TimeInterval) {
        let runner = self.runner
        let task = Task { [weak self] in
            let result = await runner(routine) { taskID in await self?.recordTask(taskID, runID: runID, routineID: routine.id) }
            await self?.finish(routine, runID: runID, result: result, late: late)
        }
        if inFlight[routine.id]?.runID == runID { inFlight[routine.id]?.task = task }
    }

    private func recordTask(_ taskID: UUID, runID: UUID, routineID: UUID) async {
        guard inFlight[routineID]?.runID == runID else { return }
        inFlight[routineID]?.taskID = taskID
        _ = try? await store.apply(keepOnFailure: true) { state in
            if let index = state.runs.firstIndex(where: { $0.id == runID }) { state.runs[index].taskID = taskID }
        }
    }

    private func finish(_ routine: Routine, runID: UUID, result: RoutineRunResult, late: TimeInterval) async {
        guard inFlight[routine.id]?.runID == runID, !closing.contains(runID) else { return }
        guard settling.insert(runID).inserted else { return }
        let batch = inFlight[routine.id]?.batch
        defer {
            inFlight.removeValue(forKey: routine.id)
            settling.remove(runID)
        }
        let asked = result.askedApproval.map { RoutineText.clean($0, limit: 200) }
        var outcome: RoutineOutcome = result.outcome == .ok && asked != nil ? .needsYou : result.outcome
        var text = result.text
        var quiet = false
        if routine.action.usesHost, outcome == .ok || outcome == .needsYou, let parsed = RoutineQuiet.parse(result.text) {
            switch parsed.marker {
            case .nothing where outcome == .ok:
                quiet = true
                text = RoutineQuiet.noUpdateDetail
            case .nothing:
                text = parsed.rest
            case .failed(let reason):
                if outcome == .ok { outcome = .failed }
                text = reason
            }
        }
        let detail = quiet ? RoutineQuiet.noUpdateDetail : Self.detail(routine, outcome: outcome, text: text, asked: asked, late: late)
        let at = now()
        var saved = true
        do {
            try await store.apply(releasing: runID, keepOnFailure: true) { state in
                guard let index = state.runs.firstIndex(where: { $0.id == runID }) else { return }
                state.runs[index].endedAt = at
                state.runs[index].outcome = outcome
                state.runs[index].detail = detail
                state.runs[index].askedApproval = asked
                if let batch, var triggers = state.macTriggers {
                    MacTriggers.finished(batch, succeeded: outcome == .ok || outcome == .needsYou || outcome == .skippedLimit,
                                         detail: detail, state: &triggers, now: at)
                    state.macTriggers = triggers
                }
            }
        } catch {
            saved = false
            FileHandle.standardError.write(Data("routine: run row not saved for \(routine.id): \(error.localizedDescription)\n".utf8))
        }
        if quiet && saved { return await refresh() }
        await deliver(routine, saved ? detail : detail + " · 기록 저장 실패")
        await refresh()
    }

    static func detail(_ routine: Routine, outcome: RoutineOutcome, text: String, asked: String?, late: TimeInterval) -> String {
        let main: String
        switch outcome {
        case .needsYou: main = "확인 요청이 있었어요: \(asked ?? "") · \(text)"
        case .failed: main = "루틴 실패: \(routine.title) · \(text)" + (asked.map { " · 확인 요청: \($0)" } ?? "")
        case .cancelled: main = "루틴 중단됨: \(routine.title) · \(text)"
        case .skippedLimit: main = "루틴 건너뜀(한도): \(routine.title) · \(text)"
        case .skippedLogin: main = "루틴 건너뜀(로그인 필요): \(routine.title) · \(text)"
        default: main = text
        }
        let mark = late > lateThreshold ? " · \(Int(late / 60))분 늦게 실행" : ""
        return RoutineText.clean(main, limit: deliveryLimit - mark.count) + mark
    }

    private func saveFailed(_ routine: Routine) async {
        await deliver(routine, "루틴 기록 저장 실패: \(routine.title) · 루틴을 멈췄어요")
    }

    private func refresh() async { mirror.set(await store.state().routines) }

    public func snapshot() async -> RoutineSnapshot {
        let state = await store.state()
        return RoutineSnapshot(routines: state.routines, runs: state.runs, inFlight: Set(inFlight.keys), health: await store.health())
    }

    public func routines() async -> [Routine] {
        let list = await store.state().routines
        mirror.set(list)
        return list
    }

    public nonisolated func currentRoutines() -> [Routine] { mirror.value }

    public func allowedProjects() async -> [String] { await host?.allowedProjects() ?? [] }

    static func notFound() -> DarvisError { .unsupported("그런 루틴이 없어요") }

    public func create(title: String, schedule: RoutineSchedule, action: RoutineAction, delivery: RoutineDelivery) async throws -> Routine {
        let title = SecretText.scrub(title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= Routine.titleLimit else { throw DarvisError.unsupported("루틴 이름은 1–\(Routine.titleLimit)자로 써 주세요.") } // copy:prompt
        try Routine.validate(schedule, allowTestInterval: allowTestIntervals)
        let at = now(), zone = timeZone()
        let cleaned: RoutineAction
        switch action {
        case .remind(let text): cleaned = .remind(text: SecretText.scrub(text))
        case .ask(let prompt): cleaned = .ask(prompt: SecretText.scrub(prompt))
        case .agent(let prompt, let path):
            func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
            let allowed = await allowedProjects()
            guard path.hasPrefix("/"), allowed.map(resolved).contains(resolved(path)) else {
                throw DarvisError.unsupported("이 프로젝트는 허용된 코딩 폴더가 아니에요. 허용된 폴더: " // copy:prompt
                                              + (allowed.isEmpty ? "없음(설정 → 연결에서 고르기)" : allowed.joined(separator: ", ")))
            }
            cleaned = .agent(prompt: SecretText.scrub(prompt), projectPath: path)
        }
        switch cleaned {
        case .remind(let text), .ask(let text), .agent(let text, _):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= Routine.textLimit else {
                throw DarvisError.unsupported("할 일은 1–\(Routine.textLimit)자로 써 주세요.") // copy:prompt
            }
        }
        if case .once(let instant) = schedule, instant <= at { throw DarvisError.unsupported("지난 시각에는 한 번짜리 루틴을 만들 수 없어요.") } // copy:prompt
        var routine = Routine(title: title, schedule: schedule, action: cleaned, delivery: delivery, createdAt: at)
        routine.nextFire = routine.next(after: at, in: zone)
        let made = routine
        try await store.apply { state in
            guard state.routines.count < RoutineStore.maxRoutines else { throw RoutineStoreError.full }
            state.routines.append(made)
        }
        await refresh()
        return made
    }

    public func adopt(_ playbook: Playbook, schedule: RoutineSchedule?, settings: String?, replace: Bool) async throws -> PlaybookAdoption {
        let settings = settings.map { SecretText.scrub($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        if let settings, settings.count > Playbook.settingsLimit {
            throw DarvisError.unsupported("설정은 \(Playbook.settingsLimit)자 이하로, 기본과 다른 점만 써 주세요.") // copy:prompt
        }
        if let schedule {
            try Routine.validate(schedule, allowTestInterval: allowTestIntervals)
            if case .once(let instant) = schedule, instant <= now() { throw DarvisError.unsupported("지난 시각에는 한 번짜리 루틴을 만들 수 없어요.") } // copy:prompt
        }
        let at = now(), zone = timeZone()
        @Sendable func stored(_ settings: String) -> RoutineAction {
            .ask(prompt: playbook.title + ": " + playbook.summary + (settings.isEmpty ? "" : "\n설정: " + settings))
        }
        let result = try await store.apply { state -> PlaybookAdoption in
            if let index = state.routines.firstIndex(where: { $0.playbook?.id == playbook.id }) {
                guard replace else { return .exists(state.routines[index]) }
                var routine = state.routines[index]
                let kept = settings ?? routine.playbook?.settings ?? ""
                routine.playbook = PlaybookReference(id: playbook.id, settings: kept)
                routine.action = stored(kept)
                if let schedule, schedule != routine.schedule {
                    routine.schedule = schedule
                    if !routine.paused { routine.nextFire = routine.next(after: at, in: zone) }
                }
                state.routines[index] = routine
                return .replaced(routine)
            }
            guard state.routines.count < RoutineStore.maxRoutines else { throw RoutineStoreError.full }
            var routine = Routine(title: playbook.title, schedule: schedule ?? playbook.defaultSchedule, action: stored(settings ?? ""),
                                  createdAt: at, playbook: PlaybookReference(id: playbook.id, settings: settings ?? ""))
            routine.nextFire = routine.next(after: at, in: zone)
            state.routines.append(routine)
            return .created(routine)
        }
        await refresh()
        return result
    }

    public func pause(_ id: UUID) async throws -> Routine {
        let routine = try await store.apply { state -> Routine in
            guard let index = state.routines.firstIndex(where: { $0.id == id }) else { throw Self.notFound() }
            state.routines[index].paused = true
            return state.routines[index]
        }
        await refresh()
        return routine
    }

    public func setGrace(_ id: UUID, minutes: Int?) async throws -> Routine {
        if let minutes, !Routine.graceRange.contains(minutes) {
            throw DarvisError.unsupported("늦은 실행 허용은 1분부터 2880분(이틀)까지예요.") // copy:prompt
        }
        let routine = try await store.apply { state -> Routine in
            guard let index = state.routines.firstIndex(where: { $0.id == id }) else { throw Self.notFound() }
            state.routines[index].graceMinutes = minutes
            return state.routines[index]
        }
        await refresh()
        return routine
    }

    public func resume(_ id: UUID) async throws -> Routine {
        let at = now(), zone = timeZone()
        let routine = try await store.apply { state -> Routine in
            guard let index = state.routines.firstIndex(where: { $0.id == id }) else { throw Self.notFound() }
            state.routines[index].paused = false
            state.routines[index].note = nil
            state.routines[index].nextFire = state.routines[index].next(after: at, in: zone)
            return state.routines[index]
        }
        await refresh()
        return routine
    }

    public func delete(_ id: UUID) async throws {
        guard await store.state().routines.contains(where: { $0.id == id }) else { throw Self.notFound() }
        if let flight = inFlight[id] {
            let runID = flight.runID
            closing.insert(runID)
            flight.task?.cancel()
            var confirmed = false
            let deadline = ContinuousClock.now + cancelWait
            var cancelled: UUID?
            while ContinuousClock.now < deadline {
                if let taskID = inFlight[id]?.taskID, let host {
                    if cancelled != taskID { await host.cancel(taskID); cancelled = taskID }
                    if await host.record(taskID)?.status.isTerminal == true { confirmed = true; break }
                } else if host == nil || !routineUsesHost(id) {
                    confirmed = true; break
                }
                try? await Task.sleep(for: cancelPoll)
            }
            inFlight.removeValue(forKey: id)
            let at = now()
            let detail = confirmed ? "루틴을 지워 실행을 멈췄어요" : "취소 확인 안 됨"
            _ = try? await store.apply(releasing: runID, keepOnFailure: true) { state in
                guard let index = state.runs.firstIndex(where: { $0.id == runID }) else { return }
                state.runs[index].endedAt = at
                state.runs[index].outcome = .cancelled
                state.runs[index].detail = detail
            }
        }
        let at = now()
        try await store.apply { state in
            state.routines.removeAll { $0.id == id }
            if let triggers = state.macTriggers { state.macTriggers = MacTriggers.remove({ $0.routineID == id }, state: triggers, now: at) }
        }
        await refresh()
    }

    public enum TriggeredStart: Sendable, Equatable {
        case started
        case busy
        case consumed(String)
        case storeFailed
    }

    public func startTriggered(batch batchID: String, routineID: UUID) async -> TriggeredStart {
        guard await store.health() == .ok else { return .storeFailed }
        guard inFlight[routineID] == nil else { return .busy }
        let runID = UUID(), at = now()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone()
        let days = calendar
        inFlight[routineID] = Flight(runID: runID, batch: batchID)
        let claimed: (MacTriggerClaim, Routine?)
        do {
            claimed = try await store.apply(protecting: runID) { state -> (MacTriggerClaim, Routine?) in
                var triggers = state.macTriggers ?? MacTriggerState()
                guard triggers.batches.contains(where: { batch in
                    batch.id == batchID && triggers.triggers.contains { $0.id == batch.triggerID && $0.routineID == routineID }
                }) else { return (.consumed(code: "unknown_trigger"), nil) }
                let claim = MacTriggers.claim(batchID, state: &triggers, routines: state.routines, now: at, calendar: days)
                state.macTriggers = triggers
                guard case .start = claim, let routine = state.routines.first(where: { $0.id == routineID }) else { return (claim, nil) }
                state.runs.append(RoutineRun(id: runID, routineID: routineID, routineTitle: routine.title, scheduledFor: at, startedAt: at,
                                             outcome: .failed, detail: RoutineRun.unfinishedDetail))
                return (claim, routine)
            }
        } catch {
            inFlight.removeValue(forKey: routineID)
            return .storeFailed
        }
        guard case .start(let line) = claimed.0, let routine = claimed.1 else {
            inFlight.removeValue(forKey: routineID)
            _ = try? await store.apply(releasing: runID) { _ in }
            if case .consumed(let code) = claimed.0 { return .consumed(code) }
            return .consumed("")
        }
        start(Self.withInput(routine, line), runID: runID, late: 0)
        return .started
    }

    static func withInput(_ routine: Routine, _ line: String) -> Routine {
        var copy = routine
        switch routine.action {
        case .remind(let text): copy.action = .remind(text: text + "\n" + line)
        case .ask(let prompt): copy.action = .ask(prompt: prompt + "\n" + line)
        case .agent(let prompt, let path): copy.action = .agent(prompt: prompt + "\n" + line, projectPath: path)
        }
        return copy
    }

    @discardableResult
    public func applyTriggers<T: Sendable>(_ change: @escaping @Sendable (inout MacTriggerState, [Routine]) throws -> T) async throws -> T {
        try await store.apply { state in
            var triggers = state.macTriggers ?? MacTriggerState()
            let result = try change(&triggers, state.routines)
            state.macTriggers = triggers
            return result
        }
    }

    public func triggerState() async -> (MacTriggerState, [Routine], Set<UUID>) {
        let state = await store.state()
        return (state.macTriggers ?? MacTriggerState(), state.routines, Set(inFlight.keys))
    }

    private func routineUsesHost(_ id: UUID) -> Bool { mirror.value.first { $0.id == id }?.action.usesHost ?? false }

    public func test(_ id: UUID) async throws {
        guard let routine = await store.state().routines.first(where: { $0.id == id }) else { throw Self.notFound() }
        guard !routine.paused else { throw DarvisError.unsupported("일시정지한 루틴 · 재개 후 테스트") }
        guard inFlight[id] == nil else { throw DarvisError.unsupported("루틴 실행 중 · 끝난 뒤 다시") }
        if let message = await store.health().message { throw DarvisError.unsupported(message) }
        let runID = UUID(), at = now()
        inFlight[id] = Flight(runID: runID)
        let row = RoutineRun(id: runID, routineID: id, routineTitle: routine.title, scheduledFor: at, startedAt: at,
                             outcome: .failed, detail: RoutineRun.unfinishedDetail, test: true)
        do {
            try await store.apply(protecting: runID) { state in
                guard state.routines.contains(where: { $0.id == id && !$0.paused }) else { throw Self.notFound() }
                state.runs.append(row)
            }
        } catch {
            inFlight.removeValue(forKey: id)
            throw error
        }
        start(routine, runID: runID, late: 0)
    }
}
