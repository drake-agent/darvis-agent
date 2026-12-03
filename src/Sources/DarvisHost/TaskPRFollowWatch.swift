import Foundation
import Observation
import DarvisCore

@MainActor @Observable
public final class TaskPRFollowWatch {
    public private(set) var records: [AgentPRReturnRecord] = []
    public private(set) var follows: [TaskPRFollow.Follow] = []
    public private(set) var status: String?

    @ObservationIgnored public var tasks: @MainActor () -> [TaskRecord] = { [] }
    @ObservationIgnored public var steer: @MainActor (UUID, String, UUID) async throws -> Void = { _, _, _ in }
    @ObservationIgnored public var policy: @MainActor () -> AgentAsk.Policy = { .approve }
    @ObservationIgnored public var ghPath: @MainActor () -> String? = { GitHubCLI.locateGH() }
    @ObservationIgnored public var now: @MainActor () -> Date = { Date() }
    @ObservationIgnored public var onHeld: @MainActor (AgentPRReturnRecord) -> Void = { _ in }
    @ObservationIgnored public var onChange: @MainActor () -> Void = {}
    @ObservationIgnored public var tick: Duration = .seconds(2)
    @ObservationIgnored package var autoPump = true

    @ObservationIgnored private let run: ChildProcess.Run
    @ObservationIgnored private var explicit: [String: [TaskPRFollow.Target]] = [:]
    @ObservationIgnored private var removed: [String: Set<TaskPRFollow.Target>] = [:]
    @ObservationIgnored private var branchMemo: [String: (read: String, target: TaskPRFollow.Target)] = [:]
    @ObservationIgnored private var branchTargets: [String: TaskPRFollow.Target] = [:]
    @ObservationIgnored private var baselines: [String: PRFollowBaseline] = [:]
    @ObservationIgnored private var dormant: [String: PRFollowBaseline] = [:]
    @ObservationIgnored private let store: PRFollowStore?
    @ObservationIgnored private var readAt: [String: Date] = [:]
    @ObservationIgnored private var lastPoll: Date?
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var delivering: Set<String> = []
    @ObservationIgnored private var generation = 0

    public init(run: @escaping ChildProcess.Run, store: PRFollowStore? = nil) {
        self.run = run
        self.store = store
        guard let snapshot = store?.loaded else { return }
        explicit = snapshot.explicit
        removed = snapshot.removed.mapValues(Set.init)
        records = snapshot.records
        dormant = snapshot.baselines
    }

    @discardableResult
    private func save() -> Bool {
        guard let store else { return true }
        let cutoff = now().addingTimeInterval(-PRFollowStore.dormantLimit)
        dormant = dormant.filter { $0.value.at >= cutoff && baselines[$0.key] == nil }
        if baselines.count + dormant.count > PRFollowStore.maxBaselines {
            let room = max(PRFollowStore.maxBaselines - baselines.count, 0)
            dormant = Dictionary(uniqueKeysWithValues: dormant.sorted { $0.value.at > $1.value.at }.prefix(room).map { ($0.key, $0.value) })
        }
        let snapshot = PRFollowSnapshot(explicit: explicit, removed: removed.mapValues { $0.sorted() },
                                        baselines: dormant.merging(baselines) { _, live in live }, records: records.map(\.forStore))
        do {
            try store.save(snapshot)
            if status == Self.saveFailed { status = nil }
            return true
        } catch {
            status = Self.saveFailed
            return false
        }
    }

    public static let saveFailed = "구독 기록 저장 실패"

    private func commit() {
        save()
        onChange()
    }

    private func setAside(_ keys: some Sequence<String>) {
        for key in keys { if var baseline = baselines.removeValue(forKey: key) { baseline.at = now(); dormant[key] = baseline } }
    }

    public func follow(_ task: TaskRecord, _ target: TaskPRFollow.Target) {
        let key = TaskPRFollow.workerKey(task, in: tasks())
        removed[key]?.remove(target)
        if !(explicit[key]?.contains(target) ?? false) { explicit[key, default: []].append(target) }
        save()
    }

    public func unfollow(_ task: TaskRecord, _ target: TaskPRFollow.Target) {
        let key = TaskPRFollow.workerKey(task, in: tasks())
        explicit[key]?.removeAll { $0 == target }
        removed[key, default: []].insert(target)
        follows.removeAll { $0.worker == key && $0.target == target }
        cancelOpen { $0.agentPane == key && $0.repo == target.repo && $0.number == target.number }
        commit()
    }

    public func route(_ target: TaskPRFollow.Target) -> PRLineNote.Route {
        let all = tasks()
        let current = TaskPRFollow.follows(tasks: all, explicit: explicit, branch: branchTargets, removed: removed)
        return PRLineNote.route(target, follows: current, tasks: all)
    }

    public func summary(for task: TaskRecord) -> TaskPRFollowSummary? {
        let all = tasks()
        let key = TaskPRFollow.workerKey(task, in: all)
        let targets = follows.filter { $0.worker == key }.map(\.target)
        let rows = records.filter { $0.agentPane == key }.sorted { $0.createdAt > $1.createdAt }.map(TaskPRFollowSummary.row)
        guard !targets.isEmpty || !rows.isEmpty else { return nil }
        return TaskPRFollowSummary(targets: targets, rows: rows)
    }

    public func summaries() -> [UUID: TaskPRFollowSummary] {
        var result: [UUID: TaskPRFollowSummary] = [:]
        for task in tasks() where task.kind == .codex { if let summary = summary(for: task) { result[task.id] = summary } }
        return result
    }

    package func preview(records: [AgentPRReturnRecord], follows: [TaskPRFollow.Follow]) {
        self.records = records; self.follows = follows
    }

    public func start() {
        guard autoPump, pump == nil else { return }
        pump = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.lastPoll.map({ self.now().timeIntervalSince($0) >= AgentPRReturn.pollInterval }) ?? true {
                    self.lastPoll = self.now()
                    await self.poll()
                }
                await self.step()
                try? await Task.sleep(for: self.tick)
            }
        }
    }

    public func stop() {
        dropAll()
        pump?.cancel(); pump = nil
    }

    private func dropAll() {
        generation += 1
        cancelOpen { _ in true }
        setAside(Array(baselines.keys)); readAt = [:]; lastPoll = nil
        if status != nil { status = nil }
        commit()
    }

    public func approve(_ id: String) {
        guard policy() != .off, let index = records.firstIndex(where: { $0.id == id }), records[index].state == .held else { return }
        records[index].approved = true
        records[index].state = .queued
        records[index].queuedAt = now()
        commit()
    }

    public func refuse(_ id: String) {
        close(id, as: .refused(TaskPRFollow.refusedByAlex), when: { $0 == .held })
    }

    private func close(_ id: String, as state: AgentPRReturnRecord.State, when allowed: (AgentPRReturnRecord.State) -> Bool) {
        guard let index = records.firstIndex(where: { $0.id == id }), allowed(records[index].state) else { return }
        records[index].state = state
        records[index].closedAt = now()
        commit()
    }

    private func cancelOpen(_ matches: (AgentPRReturnRecord) -> Bool) {
        for index in records.indices where records[index].state.isOpen && matches(records[index]) {
            records[index].state = .cancelled
            records[index].closedAt = now()
        }
    }

    package func poll() async {
        guard policy() != .off else { return dropAll() }
        let started = generation
        let all = tasks()
        let workers = TaskPRFollow.workers(all)
        guard !workers.isEmpty else {
            follows = []
            cancelOpen { _ in true }
            setAside(Array(baselines.keys))
            status = nil
            return commit()
        }
        guard let gh = ghPath() else { status = AgentPRWatch.ghMissing; return commit() }
        var branchTargets: [String: TaskPRFollow.Target] = [:]
        var memo: [String: (read: String, target: TaskPRFollow.Target)] = [:]
        var branchReads: [String: AgentPRWatch.Read] = [:]
        var problem: String?
        let keyOf = TaskPRFollow.workerKeys(in: all)
        for worker in workers {
            guard let path = worker.projectPath, !path.isEmpty,
                  let branch = AgentBranch.badge(await git(path, ["branch", "--show-current"])),
                  let repo = await git(path, ["remote", "get-url", "origin"]).flatMap(AgentPRReturn.githubRepo(remote:)) else { continue }
            guard alive(started) else { return }
            let readKey = "\(repo)|\(branch)"
            if branchReads[readKey] == nil {
                branchReads[readKey] = await AgentPRWatch.read(repo: repo, branch: branch, gh: gh, run: run, proceed: { [weak self] in self?.alive(started) ?? false })
                guard alive(started) else { return }
            }
            let key = keyOf(worker)
            if case .pr(let pr)? = branchReads[readKey], pr.isOpen {
                branchTargets[key] = .init(repo: repo, number: pr.number)
                memo[key] = (readKey, .init(repo: repo, number: pr.number))
            } else if branchReads[readKey] == .failed {
                problem = AgentPRWatch.readFailed
                if let last = branchMemo[key], last.read == readKey { branchTargets[key] = last.target; memo[key] = last }
            }
        }
        self.branchTargets = branchTargets
        branchMemo = memo
        follows = TaskPRFollow.follows(tasks: all, explicit: explicit, branch: branchTargets, removed: removed)
        var followers: [String: Set<String>] = [:]
        for follow in follows { followers[follow.target.key, default: []].insert(follow.worker) }
        cancelOpen { record in !(followers["\(record.repo)#\(record.number)"]?.contains(record.agentPane) ?? false) }
        setAside(baselines.keys.filter { followers[$0] == nil })
        var shared = false
        for target in Set(follows.map(\.target)).sorted() {
            let key = target.key
            if let at = readAt[key], now().timeIntervalSince(at) < AgentPRReturn.pollInterval { continue }
            readAt[key] = now()
            let read = await AgentPRWatch.readWithComments(repo: target.repo, number: target.number, gh: gh, run: run,
                                                           proceed: { [weak self] in self?.alive(started) ?? false })
            guard alive(started) else { return }
            switch read {
            case .failed:
                problem = AgentPRWatch.readFailed
            case .noPR:
                cancelOpen { $0.repo == target.repo && $0.number == target.number }
                baselines[key] = nil; dormant[key] = nil
            case .pr(let pr) where !pr.isOpen:
                cancelOpen { $0.repo == target.repo && $0.number == target.number }
                baselines[key] = nil; dormant[key] = nil
            case .pr(let pr):
                if baselines[key] == nil, let resumed = dormant.removeValue(forKey: key) { baselines[key] = resumed }
                let previous = baselines[key]
                let seen = previous?.seen ?? []
                let fresh = AgentPRReturn.diff(baseline: previous.map { (number: $0.number, keys: $0.keys) }, current: pr, seen: seen)
                let retry = AgentPRReturn.events(of: pr).filter { event in
                    (previous?.deferred ?? []).contains(event.key) && !fresh.contains { $0.key == event.key }
                }
                let events = retry + fresh
                let keys = Set(events.map(\.key))
                let everything = seen.union(AgentPRReturn.seenKeys(pr))
                let workerKeys = followers[key] ?? []
                func Baseline(state: PRState, seen: Set<String>, deferred: Set<String> = []) -> PRFollowBaseline {
                    PRFollowBaseline(number: state.number, keys: AgentPRReturn.seenKeys(state), seen: seen, deferred: deferred, at: now())
                }
                if workerKeys.count > 1 {
                    shared = true
                    cancelOpen { $0.repo == target.repo && $0.number == target.number }
                    baselines[key] = Baseline(state: pr, seen: everything.union(keys))
                } else if events.isEmpty {
                    baselines[key] = Baseline(state: pr, seen: everything)
                } else if let worker = workerKeys.first, let task = TaskPRFollow.latest(worker: worker, in: all), keep(events, pr: pr, worker: worker, task: task, target: target) {
                    baselines[key] = Baseline(state: pr, seen: everything.union(keys))
                } else {
                    problem = problem ?? AgentPRWatch.tooMany
                    baselines[key] = Baseline(state: pr, seen: everything.subtracting(keys), deferred: keys)
                }
            }
        }
        let next = problem ?? (shared ? AgentPRWatch.shared : nil)
        if status != next { status = next }
        commit()
    }

    private func alive(_ started: Int) -> Bool { generation == started && policy() != .off }

    private func git(_ path: String, _ arguments: [String]) async -> String? {
        let command = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", path] + arguments,
                                           environment: GitHubCLI.commandEnvironment(), input: Data())
        let result = await run(command, AgentPRReturn.readTimeout)
        return result.status == 0 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    private func evictable(_ record: AgentPRReturnRecord) -> Bool {
        guard !record.state.isOpen else { return false }
        if record.state == .sent, now().timeIntervalSince(record.sentAt ?? record.createdAt) < 60 * 60 { return false }
        return true
    }

    static func framing(id: String, target: TaskPRFollow.Target, events: [AgentPREvent]) -> String {
        var limit = AgentAsk.maxQuestion
        var text = AgentPRReturn.framing(id: id, repo: target.repo, number: target.number, events: events, limit: limit)
        while text.utf8.count > SteerNote.maxBytes && limit > 200 {
            limit -= 100
            text = AgentPRReturn.framing(id: id, repo: target.repo, number: target.number, events: events, limit: limit)
        }
        return text
    }

    private func keep(_ events: [AgentPREvent], pr: PRState, worker: String, task: TaskRecord, target: TaskPRFollow.Target) -> Bool {
        if AgentPRReturn.refusal(events) == nil,
           let index = records.firstIndex(where: { $0.state.isOpen && !$0.approved && $0.agentPane == worker
                                                   && $0.repo == target.repo && $0.number == target.number }) {
            let merged = records[index].events + events
            let text = Self.framing(id: records[index].id, target: target, events: merged)
            if !SecretText.Strict.trips(text) {
                records[index].events = merged
                records[index].text = text
                return true
            }
        }
        guard records.count < AgentPRReturn.maxRecords || records.contains(where: evictable) else { return false }
        var id = AgentPRReturnRecord.newID()
        while records.contains(where: { $0.id == id }) { id = AgentPRReturnRecord.newID() }
        var record = AgentPRReturnRecord(id: id, agentPane: worker, agentName: task.title, repo: target.repo, branch: pr.headRefName,
                                         number: pr.number, url: pr.url, events: events, text: "", createdAt: now(), state: .held)
        var reason = AgentPRReturn.refusal(events)
        if reason == nil {
            record.text = Self.framing(id: id, target: target, events: events)
            if SecretText.Strict.trips(record.text) { reason = AgentPRReturn.secretReason }
        }
        if let reason {
            record.events = events.map(\.withoutText)
            record.text = ""
            record.state = .refused(reason)
            record.closedAt = now()
        } else if policy() == .direct {
            record.state = .queued
            record.queuedAt = now()
        }
        records.append(record)
        while records.count > AgentPRReturn.maxRecords,
              let index = records.indices.filter({ evictable(records[$0]) })
                .min(by: { (records[$0].closedAt ?? records[$0].createdAt) < (records[$1].closedAt ?? records[$1].createdAt) }) {
            records.remove(at: index)
        }
        if record.state == .held { onHeld(record) }
        return true
    }

    package func step() async {
        let now = now()
        var changed = settleIntents()
        for record in records.sorted(by: { $0.createdAt < $1.createdAt }) where record.state.isOpen {
            guard let index = records.firstIndex(where: { $0.id == record.id }), records[index].state == record.state else { continue }
            switch record.state {
            case .held where now.timeIntervalSince(record.createdAt) > AgentAsk.heldLimit,
                 .queued where now.timeIntervalSince(record.queuedAt ?? record.createdAt) > AgentPRReturn.queueLimit:
                records[index].state = .expired
                records[index].closedAt = now
                changed = true
            case .queued:
                await deliver(record.id)
            default:
                break
            }
        }
        if changed { commit() }
    }

    func deliver(_ id: String) async {
        guard !delivering.contains(id), let record = records.first(where: { $0.id == id }), record.state == .queued else { return }
        switch policy() {
        case .off: return
        case .approve where !record.approved: return rehold(id)
        default: break
        }
        var all = tasks()
        if let waiting = TaskPRFollow.latest(worker: record.agentPane, in: all), !waiting.status.isTerminal,
           !waiting.canSteer || !AgentPRReturn.mayDeliver(record, records: records, now: self.now()) { return }
        let derived = TaskPRFollow.follows(tasks: all, explicit: explicit, branch: branchTargets, removed: removed)
        if derived.contains(where: { $0.worker == record.agentPane && $0.target.repo == record.repo && $0.target.number == record.number && $0.origin == .branch }) {
            delivering.insert(id)
            let holds = await branchHolds(record, in: all)
            delivering.remove(id)
            guard holds else {
                branchTargets[record.agentPane] = nil
                follows.removeAll { $0.worker == record.agentPane && $0.target.repo == record.repo && $0.target.number == record.number && $0.origin == .branch }
                return close(id, as: .cancelled, when: { $0 == .queued })
            }
            guard policy() != .off, records.first(where: { $0.id == id })?.state == .queued else { return }
            all = tasks()
        }
        guard follows.contains(where: { $0.worker == record.agentPane && $0.target.repo == record.repo && $0.target.number == record.number }) else {
            return close(id, as: .cancelled, when: { $0 == .queued })
        }
        let now = TaskPRFollow.follows(tasks: all, explicit: explicit, branch: branchTargets, removed: removed)
        let others = now.filter { $0.target.repo == record.repo && $0.target.number == record.number && $0.worker != record.agentPane }
        guard others.isEmpty else { return close(id, as: .refused(TaskPRFollow.sharedReason), when: { $0 == .queued }) }
        guard let task = TaskPRFollow.latest(worker: record.agentPane, in: all) else {
            return close(id, as: .refused(TaskPRFollow.lostReason), when: { $0 == .queued })
        }
        if task.status.isTerminal { return close(id, as: .refused(TaskPRFollow.endedReason), when: { $0 == .queued }) }
        guard task.canSteer, AgentPRReturn.mayDeliver(record, records: records, now: self.now()) else { return }
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        delivering.insert(id)
        defer { delivering.remove(id) }
        let note = records[index].steerID ?? UUID()
        let text = records[index].text
        records[index].steerID = note
        records[index].sendConfirmed = false
        records[index].state = .sent
        records[index].sentAt = self.now()
        records[index].closedAt = self.now()
        guard save() else {
            records[index].state = .queued
            records[index].sentAt = nil
            records[index].closedAt = nil
            return onChange()
        }
        onChange()
        do {
            try await steer(task.id, text, note)
            if let sent = records.firstIndex(where: { $0.id == id }), records[sent].state == .sent {
                records[sent].sendConfirmed = true
                commit()
            }
        } catch {
            close(id, as: .refused("보내기 실패"), when: { $0 == .sent })
        }
    }

    private func settleIntents() -> Bool {
        let all = tasks()
        var changed = false
        for index in records.indices where records[index].awaitsConfirmation && !delivering.contains(records[index].id) {
            let record = records[index]
            if let note = all.lazy.compactMap({ $0.steerNotes?.first { $0.id == record.steerID } }).first {
                if note.sentAt != nil { records[index].sendConfirmed = true } else if let failure = note.failure {
                    records[index].state = .refused(failure)
                    records[index].closedAt = now()
                } else { continue }
            } else if TaskPRFollow.latest(worker: record.agentPane, in: all) != nil {
                records[index].state = .queued
                records[index].queuedAt = now()
                records[index].sentAt = nil
                records[index].closedAt = nil
            } else { continue }
            changed = true
        }
        return changed
    }

    private func branchHolds(_ record: AgentPRReturnRecord, in all: [TaskRecord]) async -> Bool {
        guard let last = branchMemo[record.agentPane], last.target == .init(repo: record.repo, number: record.number),
              let path = TaskPRFollow.latest(worker: record.agentPane, in: all)?.projectPath, !path.isEmpty,
              let branch = AgentBranch.badge(await git(path, ["branch", "--show-current"])),
              let repo = await git(path, ["remote", "get-url", "origin"]).flatMap(AgentPRReturn.githubRepo(remote:)) else { return false }
        return last.read == "\(repo)|\(branch)"
    }

    private func rehold(_ id: String) {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].state == .queued else { return }
        records[index].state = .held
        onHeld(records[index])
        commit()
    }
}
