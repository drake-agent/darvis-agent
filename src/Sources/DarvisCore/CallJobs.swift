import Foundation
import Observation

public struct CallJob: Identifiable, Equatable, Sendable, Codable {
    public internal(set) var durableID = UUID()
    public internal(set) var detailArtifact: SwarmArtifact?
    public internal(set) var interrupted = false
    public internal(set) var legacyParentTaskID: UUID?
    public internal(set) var openingID = UUID()
    public internal(set) var codingRun: CodingRun?
    public internal(set) var codingFolder: String?
    public internal(set) var origin: SwarmRequestOrigin?
    public internal(set) var botAssignment: BotAssignment?
    public internal(set) var held: Bool?
    public var id: String
    public var state: CallJobState
    public var kind: String
    public var text: String
    public var usesScreen: Bool
    public var steerable: Bool
    public var lane: CallJobLane
    public var summary: String?
    public var result: String?
    public var taskID: UUID?
    public var requestID: UUID?
    public var createdAt: Date
    public var steerText: String?
    public var source: CallJobSource
    public var resultDelivered: Bool
    public var decisionNotified: Bool
    public var pushSent: Bool
    public var pushedState: CallJobState?

    public init(
        id: String,
        state: CallJobState,
        kind: String,
        text: String,
        usesScreen: Bool,
        steerable: Bool,
        lane: CallJobLane = .research,
        summary: String? = nil,
        result: String? = nil,
        taskID: UUID? = nil,
        requestID: UUID? = nil,
        createdAt: Date = Date(),
        steerText: String? = nil,
        source: CallJobSource = .userVoice,
        resultDelivered: Bool = false,
        decisionNotified: Bool = false,
        pushSent: Bool = false,
        pushedState: CallJobState? = nil
    ) {
        self.id = id
        self.state = state
        self.kind = kind
        self.text = text
        self.usesScreen = usesScreen
        self.steerable = steerable
        self.lane = lane
        self.summary = summary
        self.result = result
        self.taskID = taskID
        self.requestID = requestID
        self.createdAt = createdAt
        self.steerText = steerText
        self.source = source
        self.resultDelivered = resultDelivered
        self.decisionNotified = decisionNotified
        self.pushSent = pushSent
        self.pushedState = pushedState
    }
}

public enum CallJobState: String, Equatable, Sendable, Codable {
    case queued
    case running
    case needsApproval
    case done
    case failed
    case cancelled

    public var isActive: Bool {
        switch self {
        case .queued, .running, .needsApproval: return true
        case .done, .failed, .cancelled: return false
        }
    }

    public var isTerminal: Bool {
        switch self {
        case .done, .failed, .cancelled: return true
        case .queued, .running, .needsApproval: return false
        }
    }

    public var title: String {
        switch self {
        case .queued: return StatusWord.waiting
        case .running: return StatusWord.working
        case .needsApproval: return StatusWord.awaitingApproval
        case .done: return StatusWord.done
        case .failed: return StatusWord.failed
        case .cancelled: return StatusWord.stopped
        }
    }

    public var spoken: String {
        switch self {
        case .queued: return "기다리는 중이에요"  // copy:voice
        case .running: return "일하는 중이에요"  // copy:voice
        case .needsApproval: return "허용을 기다려요"  // copy:voice
        case .done: return "끝났어요"  // copy:voice
        case .failed: return "실패했어요"  // copy:voice
        case .cancelled: return "멈췄어요"  // copy:voice
        }
    }
}

public struct CallJobSnapshot: Equatable, Sendable {
    public var id: String
    public var state: CallJobState
    public var text: String
    public var usesScreen: Bool
    public var summary: String?
    public var lane: CallJobLane?
    public var startedAt: Date?
    public var interrupted: Bool

    public init(id: String, state: CallJobState, text: String, usesScreen: Bool, summary: String?, lane: CallJobLane? = nil, startedAt: Date? = nil, interrupted: Bool = false) {
        self.id = id
        self.state = state
        self.text = text
        self.usesScreen = usesScreen
        self.summary = summary
        self.lane = lane
        self.startedAt = startedAt
        self.interrupted = interrupted
    }
}

public enum CallJobLaunch: Equatable, Sendable {
    case run
    case queue

    public static func decide(usesScreen: Bool, screenBusy: Bool) -> CallJobLaunch {
        if usesScreen && screenBusy { return .queue }
        return .run
    }
}

public enum CallJobSummary {
    public static func prefix(_ text: String, limit: Int = 80, raw: String? = nil) -> String {
        guard !CallRecap.holdsSecret(text), !(raw.map(CallRecap.holdsSecret) ?? false) else { return CallRecap.heldText }
        let flat = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit)) + "…"
    }

    package static func restored(_ job: CallJob) -> CallJob {
        guard let summary = job.summary else { return job }
        var job = job
        if CallRecap.holdsSecret(summary) || summary.range(of: SecretText.cutKeyTailPattern, options: .regularExpression) != nil {
            job.summary = CallRecap.heldText
        }
        return job
    }

    public static func whole(_ line: String) -> String {
        CallRecap.holdsSecret(line) ? CallRecap.heldText : SecretText.scrub(line)
    }
}

public enum CallJobScreen {
    public static func usesScreen(_ text: String) -> Bool {
        guard let expression = try? NSRegularExpression(
            pattern: #"화면|스크린|사이드바|(?:^|\s)앱|어플|창(?:을|에|의|이|\s)|윈도우|띄워|가리켜|클릭|눌러|스크롤|열어|크롬|사파리|\b(?:screen|app|window|sidebar|scroll|click|chrome|safari)\b"#,
            options: [.caseInsensitive]
        ) else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.firstMatch(in: text, options: [], range: range) != nil
    }
}

public enum CallJobRef {
    public static let numericReferencePattern = #"(?<![0-9A-Za-z_.+\-])([0-9]+)\s*번(?![째0-9A-Za-z_])"#

    public static func explicitID(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        for (word, number) in SpokenNumber.koreanOrdinals where compact.contains(word) {
            return String(number)
        }
        func number(_ token: String) -> String? {
            guard !token.isEmpty, token.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(token), value > 0 else { return nil }
            return String(value)
        }
        if let whole = number(trimmed) { return whole }
        guard let expression = try? NSRegularExpression(
            pattern: numericReferencePattern,
            options: []
        ) else { return nil }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = expression.firstMatch(in: trimmed, options: [], range: range),
              match.numberOfRanges > 1,
              let hit = Range(match.range(at: 1), in: trimmed) else { return nil }
        return number(String(trimmed[hit]))
    }

    public static func isVague(_ text: String) -> Bool {
        let compact = text.replacingOccurrences(of: " ", with: "")
        if compact.contains("그거") { return true }
        if text.localizedCaseInsensitiveContains("instead") { return true }
        if compact.contains("그작업") { return true }
        return false
    }
}

@MainActor
@Observable
public final class CallJobRegistry {
    public private(set) var botCatalog = BotCatalog() { didSet { onCatalogChange?(botCatalog) } }
    @ObservationIgnored public var onCatalogChange: (@MainActor (BotCatalog) -> Void)?
    public private(set) var jobs: [CallJob] = []
    public private(set) var migrationDraining = false
    package var migrationIdle: Bool {
        persistenceError == nil && CallJobWrap.pending(jobs).isEmpty && jobs.allSatisfy {
            $0.state.isTerminal && !$0.interrupted && ($0.codingRun == nil || $0.codingRun?.phase == .settled)
        }
    }

    package func withMigrationDrain<T: Sendable>(
        _ operation: @MainActor (SwarmStore) async throws -> T
    ) async throws -> T {
        guard !migrationDraining else { throw MigrationPreparationFailure.frozen }
        guard let store, persistenceError == nil, jobs.allSatisfy({ job in
            if job.interrupted || job.state == .queued { return false }
            if job.state.isTerminal { return job.codingRun == nil || job.codingRun?.phase == .settled }
            if let run = job.codingRun { return [.running, .cancelling].contains(run.phase) }
            return job.taskID != nil && job.requestID != nil
        }) else { throw MigrationPreparationFailure.busy }
        try Task.checkCancellation()
        migrationDraining = true
        defer { migrationDraining = false }
        return try await operation(store)
    }
    public var researchFollowUpID: UUID? { swarm.research.contextTaskID }
    public func researchContext(for job: CallJob) -> UUID? { swarm.context(for: job.botAssignment?.botID) }
    public let swarm = SwarmRuntime()
    @ObservationIgnored private var store: SwarmStore?
    public private(set) var persistenceError: String?
    public var isDurable: Bool { store != nil }
    public var namespace: UUID? { store?.namespace }

    public func readDetail(for id: String) throws -> String? {
        guard let store, let job = job(id), let reference = job.detailArtifact else { return nil }
        return try store.read(reference, for: SwarmJobIdentity(namespace: store.namespace, job: job.durableID))
    }
    private var nextNumber = 1
    public var nextSpokenID: String { String(nextNumber) }

    public init() {}

    public func configurePersistence(taskStore: TaskStore, legacy: (() throws -> [CallJobCheckpoint])? = nil) async throws {
        try configurePersistence(directory: taskStore.persistenceDirectory, legacy: legacy)
    }

    public func configurePersistence(directory: URL, legacy: (() throws -> [CallJobCheckpoint])? = nil) throws {
        guard jobs.isEmpty, store == nil, !migrationDraining else {
            persistenceError = "작업 저장소가 준비되기 전에 요청이 들어왔어요. 앱을 다시 열어 주세요."
            throw SwarmStore.Failure.locked
        }
        do {
            let durable = try SwarmStore(directory: directory)
            if !durable.migrationComplete { try durable.migrate(try legacy?() ?? []) }
            try attach(durable)
        } catch {
            persistenceError = "작업 저장소를 열지 못했어요. 기존 작업을 확인해 주세요."
            throw error
        }
    }

    public func closePersistence() {
        store?.release()
        persistenceError = Self.closedNotice
    }

    private static let closedNotice = "앱을 닫는 중이라 작업을 저장하지 않았어요."

    package func attach(_ durable: SwarmStore) throws {
        let restored = try durable.recover()
        store = durable
        try durable.botCatalog.validate()
        botCatalog = durable.botCatalog
        jobs = restored.map(CallJobSummary.restored)
        nextNumber = durable.nextNumber
        swarm.namespace = durable.namespace
        swarm.restore(research: durable.research, coding: durable.coding)
    }

    @discardableResult
    private func persist(dispatching: UUID? = nil, candidate: [CallJob]? = nil) -> Bool {
        guard persistenceError == nil else { return false }
        guard let store else {
            if let candidate { jobs = candidate }
            return true
        }
        let previous = Set(store.entries.map { $0.identity.job })
        var committed = false
        do {
            let result = try store.save(candidate ?? jobs, research: swarm.research, coding: swarm.coding, dispatching: dispatching)
            if let candidate { jobs = candidate }
            committed = true
            if result == .degraded { persistenceError = Self.degradedNotice }
        } catch MigrationPreparationFailure.frozen where candidate != nil {
            return false
        } catch {
            persistenceError = "작업을 저장하지 못했어요. 다시 보내기 전에 기존 작업을 확인해 주세요."
        }
        let entries = Dictionary(uniqueKeysWithValues: store.entries.map { ($0.identity.job, $0) })
        jobs.removeAll { entries[$0.durableID] == nil && (persistenceError == nil || previous.contains($0.durableID)) }
        for index in jobs.indices {
            if let entry = entries[jobs[index].durableID] {
                jobs[index].detailArtifact = entry.output
                if persistenceError != nil, entry.receipt == .accepted {
                    jobs[index].state = .queued
                }
            }
        }
        swarm.restore(research: store.research, coding: store.coding)
        return committed
    }

    private static let degradedNotice = "변경은 저장됐지만 저장소 점검이 필요해요. 실행을 멈췄어요."

    public func saveBotProfile(_ profile: BotProfile) throws {
        try profile.validate()
        var next = botCatalog
        if let index = next.profiles.firstIndex(where: { $0.id == profile.id }) { next.profiles[index] = profile }
        else { next.profiles.append(profile) }
        try saveCatalog(next)
    }

    public func setDefaultBot(_ id: UUID) throws {
        var next = botCatalog
        next.defaultBotID = id
        try saveCatalog(next)
    }

    private func saveCatalog(_ next: BotCatalog) throws {
        guard !migrationDraining else { throw MigrationPreparationFailure.frozen }
        try next.validate()
        guard persistenceError == nil else { throw SwarmStore.Failure.write }
        if let store {
            let result = try store.saveBotCatalog(next)
            botCatalog = store.botCatalog
            if result == .degraded { persistenceError = Self.degradedNotice; throw SwarmStore.Failure.write }
        } else { botCatalog = next }
    }
    private static let pendingNotice = "변경을 저장하지 못했어요. 이전에 받은 작업은 대기 중이며 앱을 다시 열면 실행될 수 있어요."

    private func prepareTerminal(_ job: CallJob) -> Bool {
        guard let store else { return true }
        do {
            if try store.stopReplay(of: job.durableID) == .degraded { persistenceError = Self.degradedNotice }
            return true
        } catch {
            persistenceError = Self.pendingNotice
            storageFailure(job.id)
            return false
        }
    }

    private func storageFailure(_ id: String) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        if let store, let entry = store.entries.first(where: { $0.identity.job == jobs[index].durableID && $0.receipt == .accepted }) {
            var saved = entry.job
            saved.state = .queued
            saved.text = (try? store.read(entry.input, for: entry.identity)) ?? jobs[index].text
            if let steering = entry.steering { saved.steerText = try? store.read(steering, for: entry.identity) }
            saved.summary = Self.pendingNotice
            jobs[index] = saved
            persistenceError = Self.pendingNotice
            return
        }
        jobs[index].state = .failed
        jobs[index].interrupted = true
        jobs[index].summary = persistenceError
    }

    public var screenBusy: Bool {
        jobs.contains { $0.usesScreen && ($0.state == .running || $0.state == .needsApproval || $0.interrupted) }
    }

    public func runningCount(_ lane: CallJobLane) -> Int {
        jobs.filter { $0.lane == lane && ($0.state == .running || $0.state == .needsApproval) }.count
    }

    @discardableResult
    public func add(text: String, kind: String = "conversation", steerable: Bool = true, source: CallJobSource = .userVoice,
                    codingFolder: String? = nil, destination: SwarmSpecialist? = nil, origin: SwarmRequestOrigin? = nil, botID: UUID? = nil) -> CallJob {
        let selection = Result { try botCatalog.select(text: text, botID: botID, destination: destination, workspace: codingFolder) }
        return add(text: text, kind: kind, steerable: steerable, source: source, codingFolder: codingFolder, origin: origin, selection: selection)
    }

    @discardableResult
    public func add(draft: CallJobDraft, source: CallJobSource = .userVoice, held: Bool = false) throws -> CallJob {
        guard !migrationDraining else { throw MigrationPreparationFailure.frozen }
        try draft.validate(in: botCatalog)
        return add(text: draft.text, kind: "conversation", steerable: true, source: source,
                   codingFolder: draft.codingFolder, origin: nil, selection: .success(draft.assignment), held: held)
    }

    private func add(text: String, kind: String, steerable: Bool, source: CallJobSource, codingFolder: String?,
                     origin: SwarmRequestOrigin?, selection: Result<BotAssignment, Error>, held: Bool = false) -> CallJob {
        guard !migrationDraining else {
            return CallJob(id: String(nextNumber), state: .failed, kind: kind, text: text,
                           usesScreen: false, steerable: false, summary: "작업 기록을 준비하고 있어요. 잠시 뒤 다시 요청해 주세요.", source: source)
        }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard nextNumber < Int.max else {
            persistenceError = "작업 번호를 더 만들 수 없어요. 기존 작업을 확인해 주세요."
            return CallJob(id: String(nextNumber), state: .failed, kind: kind, text: words,
                           usesScreen: false, steerable: steerable, summary: persistenceError, source: source)
        }
        let screen = CallJobScreen.usesScreen(words)
        var assignment: BotAssignment?
        var selectionError: String?
        do { assignment = try selection.get() }
        catch { selectionError = error.localizedDescription }
        let lane = assignment?.lane ?? CallJobPool.lane(words)
        let screenWait = CallJobLaunch.decide(usesScreen: screen, screenBusy: screenBusy) == .queue
        let laneWait = runningCount(lane) >= CallJobPool.cap(lane)
        let sensitive = isDurable && SecretText.scrub(words) != words
        let state: CallJobState = sensitive || selectionError != nil ? .failed : ((held || screenWait || laneWait) ? .queued : .running)
        var job = CallJob(
            id: String(nextNumber),
            state: state,
            kind: kind,
            text: words,
            usesScreen: screen,
            steerable: steerable,
            lane: lane,
            summary: selectionError ?? (sensitive ? "비밀 정보가 포함되어 작업을 보내지 않았어요." : nil),
            source: source
        )
        job.codingFolder = lane == .coding ? (codingFolder ?? assignment?.defaultWorkspace) : nil
        job.origin = origin
        job.botAssignment = assignment
        job.held = held && state == .queued ? true : nil
        nextNumber += 1
        let jumpsQueue = source == .userVoice || source == .typed || source == .stop
        if state == .queued, jumpsQueue, let index = jobs.firstIndex(where: { $0.state == .queued }) {
            jobs.insert(job, at: index)
        } else {
            jobs.append(job)
        }
        if !persist() { storageFailure(job.id) }
        return self.job(job.id)!
    }

    public func job(_ id: String) -> CallJob? {
        jobs.first { $0.id == id }
    }

    public func requestSpecialist(from id: String, opening: UUID, to: SwarmSpecialist, text: String, codingFolder: String?, requestID: UUID) -> CallJob? {
        guard !migrationDraining else { return nil }
        guard let source = job(id), source.openingID == opening, source.state != .cancelled,
              SwarmSpecialist(lane: source.lane) != to, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              SecretText.scrub(text) == text, persistenceError == nil else { return nil }
        let detail = source.result ?? (try? readDetail(for: id)) ?? source.summary ?? source.text
        let context = String(SecretText.scrub(detail).prefix(6_000))
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
            + "\n\n참고한 \(source.id)번 작업의 결과:\n" + context
            + (detail.count > 6_000 ? "\n[긴 결과의 앞부분만 전달했어요.]" : "")
        if let existing = jobs.first(where: { $0.origin?.requestID == requestID }) {
            guard existing.origin?.job == source.durableID, existing.origin?.opening == opening,
                  SwarmSpecialist(lane: existing.lane) == to, existing.text == prompt else { return nil }
            return existing
        }
        return add(text: prompt, source: .job, codingFolder: codingFolder, destination: to,
                   origin: SwarmRequestOrigin(job: source.durableID, opening: opening, specialist: SwarmSpecialist(lane: source.lane), requestID: requestID))
    }

    public func job(for record: TaskRecord) -> CallJob? {
        jobs.first { $0.taskID == record.id || $0.requestID == record.requestID }
    }

    public func snapshots(activeOnly: Bool) -> [CallJobSnapshot] {
        jobs.compactMap { job in
            if activeOnly && !job.state.isActive { return nil }
            return CallJobSnapshot(
                id: job.id,
                state: job.state,
                text: job.text,
                usesScreen: job.usesScreen,
                summary: job.summary,
                lane: job.lane,
                startedAt: job.createdAt,
                interrupted: job.interrupted
            )
        }
    }

    public func releaseNext() -> String? {
        guard persistenceError == nil else { return nil }
        guard let index = jobs.firstIndex(where: { job in
            guard job.state == .queued, job.held != true else { return false }
            if job.usesScreen && screenBusy { return false }
            if runningCount(job.lane) >= CallJobPool.cap(job.lane) { return false }
            return true
        }) else { return nil }
        jobs[index].state = .running
        return jobs[index].id
    }

    @discardableResult public func holdUnproven(_ id: String) -> Bool {
        guard persistenceError != nil,
              let index = jobs.firstIndex(where: { $0.id == id && $0.state == .queued && $0.held != true }) else { return false }
        jobs[index].held = true
        do {
            _ = try store?.save(jobs, research: swarm.research, coding: swarm.coding)
            return true
        } catch {
            return false
        }
    }

    public func releaseHold(_ id: String) -> Bool {
        guard persistenceError == nil,
              let index = jobs.firstIndex(where: { $0.id == id && $0.held == true && $0.state == .queued }) else { return false }
        var next = jobs
        next[index].held = nil
        guard persist(candidate: next) else { return false }
        guard persistenceError != nil else { return true }
        if let index = jobs.firstIndex(where: { $0.id == id }) {
            jobs[index].held = true
            do {
                _ = try store?.save(jobs, research: swarm.research, coding: swarm.coding)
            } catch {
                persistenceError = "작업을 저장하지 못했어요. 다시 보내기 전에 기존 작업을 확인해 주세요."
            }
        }
        return false
    }

    public func amendHeld(_ id: String, text: String) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !migrationDraining, persistenceError == nil, !words.isEmpty,
              let index = jobs.firstIndex(where: { $0.id == id && $0.held == true && $0.state == .queued && $0.taskID == nil }),
              !(isDurable && SecretText.scrub(words) != words) else { return false }
        var next = jobs
        next[index].text = words
        next[index].usesScreen = CallJobScreen.usesScreen(words)
        next[index].openingID = UUID()
        return persist(candidate: next) && persistenceError == nil
    }

    public func wouldStart(_ id: String) -> Bool {
        guard let job = job(id), job.state == .queued else { return false }
        if job.usesScreen && screenBusy { return false }
        return runningCount(job.lane) < CallJobPool.cap(job.lane)
    }

    public func startPlan(for id: String) -> CallJobStart? {
        guard let job = job(id) else { return nil }
        return swarm.plan(for: job.lane, botID: job.botAssignment?.botID)
    }

    public func handoff(for id: String) -> SwarmHandoff? {
        guard !migrationDraining else { return nil }
        guard let job = job(id) else { return nil }
        guard job.state == .running, persistenceError == nil else { return nil }
        if let receipt = store?.entries.first(where: { $0.identity.job == job.durableID })?.receipt,
           receipt != .accepted { return nil }
        guard !swarm.hasHandoff(job.id) else { return nil }
        guard persist(dispatching: job.openingID), persistenceError == nil else { storageFailure(id); return nil }
        return swarm.handoff(job)
    }

    public func prepareRequest(id: String, openingID: UUID, requestID: UUID) -> Bool {
        guard !migrationDraining else { return false }
        guard persistenceError == nil,
              let index = jobs.firstIndex(where: { $0.id == id && $0.openingID == openingID && $0.state == .running }) else { return false }
        guard jobs[index].requestID == nil || jobs[index].requestID == requestID else { return false }
        jobs[index].requestID = requestID
        return persist(dispatching: openingID) && persistenceError == nil
    }

    public func prepareLiveSteer(id: String, openingID: UUID) -> Bool {
        guard !migrationDraining else { return false }
        guard let job = job(id), job.openingID == openingID, job.state == .running else { return false }
        return persist(dispatching: openingID) && persistenceError == nil
    }

    public func isCurrentOpening(_ id: String, _ openingID: UUID) -> Bool {
        job(id)?.openingID == openingID
    }

    public func steerPlan(for id: String) -> CallSteerPlan? {
        guard !migrationDraining else { return nil }
        guard let job = job(id) else { return nil }
        if job.state == .queued { return .held }
        if job.lane == .coding { return .coding }
        if job.state == .running, job.steerable { return .turnSteer }
        if job.state.isTerminal, let parent = job.taskID ?? swarm.context(for: job.botAssignment?.botID) { return .followUp(parent) }
        if let parent = swarm.context(for: job.botAssignment?.botID) { return .followUp(parent) }
        return .held
    }

    @discardableResult
    public func reopen(_ id: String, parent: UUID? = nil) -> SwarmHandoff? {
        guard !migrationDraining else { return nil }
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].state != .cancelled else { return nil }
        let job = jobs[index]
        guard job.state != .queued else { return nil }
        let others = jobs.filter { $0.id != id }
        guard !job.usesScreen || !others.contains(where: {
            $0.usesScreen && ($0.state == .running || $0.state == .needsApproval || $0.interrupted)
        }), others.filter({
            $0.lane == job.lane && ($0.state == .running || $0.state == .needsApproval)
        }).count < CallJobPool.cap(job.lane) else { return nil }
        let followUpParent = parent ?? jobs[index].taskID ?? swarm.context(for: job.botAssignment?.botID)
        guard persistenceError == nil else { return nil }
        guard store == nil || SecretText.scrub(jobs[index].steerText ?? jobs[index].text) == (jobs[index].steerText ?? jobs[index].text) else { return nil }
        jobs[index].interrupted = false
        jobs[index].openingID = UUID()
        jobs[index].state = .running
        jobs[index].taskID = nil
        jobs[index].requestID = nil
        jobs[index].summary = nil
        jobs[index].result = nil
        jobs[index].resultDelivered = false
        jobs[index].decisionNotified = false
        jobs[index].pushSent = false
        jobs[index].pushedState = nil
        let plan: CallJobStart
        if jobs[index].lane == .research, let followUpParent {
            plan = .followUpResearch(followUpParent)
        } else {
            plan = swarm.plan(for: jobs[index].lane, botID: jobs[index].botAssignment?.botID)
        }
        guard persist(dispatching: jobs[index].openingID) else {
            if let index = jobs.firstIndex(where: { $0.durableID == job.durableID }) { jobs[index] = job }
            if store?.entries.first(where: { $0.identity.job == job.durableID })?.receipt == .accepted {
                storageFailure(id)
            }
            return nil
        }
        swarm.reopen(id)
        guard persistenceError == nil else { storageFailure(id); return nil }
        guard let reopened = jobs.first(where: { $0.durableID == job.durableID }) else { return nil }
        return swarm.handoff(reopened, plan: plan)
    }

    @discardableResult
    public func finishCoding(_ id: String, summary: String) -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return false }
        var job = jobs[index]
        guard !job.state.isTerminal else { return false }
        guard prepareTerminal(job) else { return false }
        job.state = .done
        job.summary = CallJobSummary.prefix(summary)
        job.result = summary
        jobs[index] = job
        swarm.finish(job)
        persist()
        return true
    }

    public func restore(_ checkpoints: [CallJobCheckpoint]) {
        guard store == nil, persistenceError == nil else { return }
        for item in CallJobJournal.replay(checkpoints) {
            if let parent = item.parentTaskID { swarm.restoreResearchContext(parent) }
            let number = Int(item.id) ?? nextNumber
            if number >= nextNumber { nextNumber = number == Int.max ? Int.max : number + 1 }
            if jobs.contains(where: { $0.id == item.id }) { continue }
            jobs.append(CallJob(
                id: item.id,
                state: .queued,
                kind: item.kind,
                text: item.text,
                usesScreen: item.usesScreen,
                steerable: true,
                lane: item.lane
            ))
        }
    }

    public func fail(_ id: String, _ summary: String) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        var job = jobs[index]
        guard !job.state.isTerminal else { return }
        guard prepareTerminal(job) else { return }
        job.state = .failed
        job.summary = CallJobSummary.prefix(isDurable ? SecretText.scrub(summary) : summary, raw: summary)
        jobs[index] = job
        swarm.finish(job)
        persist()
    }

    @discardableResult
    public func markCancelled(_ id: String) -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return false }
        var job = jobs[index]
        guard !job.state.isTerminal || job.interrupted else { return false }
        guard prepareTerminal(job) else { return false }
        job.interrupted = false
        job.state = .cancelled
        jobs[index] = job
        swarm.finish(job)
        persist()
        return true
    }

    @discardableResult
    public func markDelivered(_ id: String) -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return false }
        guard !jobs[index].resultDelivered else { return true }
        var next = jobs
        next[index].resultDelivered = true
        return persist(candidate: next)
    }

    public func markDecisionNotified(_ id: String) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        guard !jobs[index].decisionNotified else { return }
        jobs[index].decisionNotified = true
        persist()
    }

    public func markPushed(_ id: String, state: CallJobState) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        guard !jobs[index].pushSent || jobs[index].pushedState != state else { return }
        jobs[index].pushSent = true
        jobs[index].pushedState = state
        persist()
    }

    @discardableResult
    public func noteSteer(_ id: String, _ text: String) -> Bool {
        guard !migrationDraining, let index = jobs.firstIndex(where: { $0.id == id }) else { return false }
        guard store == nil || SecretText.scrub(text) == text else { return false }
        let previous = jobs[index].steerText
        guard previous != text else { return false }
        let durableID = jobs[index].durableID
        jobs[index].steerText = text
        let committed = persist()
        if !committed, let index = jobs.firstIndex(where: { $0.durableID == durableID }) {
            jobs[index].steerText = previous
        }
        return committed
    }

    @discardableResult
    public func bind(id: String, taskID: UUID, requestID: UUID, openingID: UUID? = nil) -> Bool {
        guard persistenceError == nil, let index = jobs.firstIndex(where: { $0.id == id }) else { return false }
        var job = jobs[index]
        guard !job.state.isTerminal, job.state != .queued, openingID == nil || openingID == job.openingID,
              job.taskID == nil || job.taskID == taskID, job.requestID == nil || job.requestID == requestID else { return false }
        guard job.taskID != taskID || job.requestID != requestID else { return true }
        job.taskID = taskID
        job.requestID = requestID
        jobs[index] = job
        persist()
        return true
    }

    @discardableResult
    public func apply(_ record: TaskRecord) -> Bool {
        guard let index = jobs.firstIndex(where: {
            $0.taskID == record.id || $0.requestID == record.requestID
        }) else { return false }
        var job = jobs[index]
        if job.state.isTerminal { return false }
        if job.taskID == nil, job.requestID == record.requestID { job.taskID = record.id }
        if (record.conversationSteps ?? []).contains(where: { $0.usesScreen }) {
            job.usesScreen = true
        }
        switch record.status {
        case .awaitingApproval, .awaitingInput:
            job.state = .needsApproval
        case .completed:
            job.state = .done
            job.result = record.result
            if let result = record.result, !result.isEmpty {
                job.summary = CallJobSummary.prefix(result)
            }
        case .failed:
            job.state = .failed
            job.summary = CallJobSummary.prefix(isDurable ? SecretText.scrub(record.error ?? "실패") : (record.error ?? "실패"), raw: record.error)
        case .cancelled:
            job.state = .cancelled
        case .unknown:
            job.state = .failed
            job.interrupted = job.usesScreen
            job.summary = "상태 확인 필요"
        case .queued, .running, .cancelling:
            if job.state == .running || job.state == .needsApproval {
                job.state = .running
            }
        }
        let finished = job.state.isTerminal
        guard job != jobs[index] else { return false }
        if finished, !prepareTerminal(job) { return false }
        jobs[index] = job
        if finished && !job.interrupted { swarm.finish(job) }
        persist()
        return finished
    }
}
