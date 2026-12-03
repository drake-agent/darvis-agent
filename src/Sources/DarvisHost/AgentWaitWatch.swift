import Foundation
import DarvisCore

public struct AgentWaitRequest: Sendable, Equatable {
    public var thread: String
    public var event: String
    public var target: String
    public var request: String
    public var hours: Double
    public init(thread: String, event: String, target: String, request: String, hours: Double) {
        self.thread = thread; self.event = event; self.target = target; self.request = request; self.hours = hours
    }
}

public struct AgentWaitHost: Sendable {
    public var tasks: @Sendable () async -> [TaskRecord]
    public var followUp: @Sendable (UUID, String, UUID) async throws -> UUID
    public var readPR: @Sendable (String, Int) async -> PRState?
    public var notify: @Sendable (String) async -> Void
    public var delivered: @Sendable () async -> [AgentPRReturnRecord]
    public init(tasks: @escaping @Sendable () async -> [TaskRecord], followUp: @escaping @Sendable (UUID, String, UUID) async throws -> UUID,
                readPR: @escaping @Sendable (String, Int) async -> PRState?, notify: @escaping @Sendable (String) async -> Void,
                delivered: @escaping @Sendable () async -> [AgentPRReturnRecord] = { [] }) {
        self.tasks = tasks; self.followUp = followUp; self.readPR = readPR; self.notify = notify; self.delivered = delivered
    }

    public static func live(store: TaskStore, client: @escaping @Sendable () -> HostClient?, run: @escaping ChildProcess.Run,
                            notify: @escaping @Sendable (String) async -> Void,
                            delivered: @escaping @Sendable () async -> [AgentPRReturnRecord] = { [] }) -> AgentWaitHost {
        AgentWaitHost(tasks: { await store.all() }, followUp: { id, text, requestID in
            guard let client = client() else { throw DarvisError.unsupported("Darvis 준비 중 · 기다림 보내기 실패") }
            return try await client.followUp(id, text: text, requestID: requestID).id
        }, readPR: { repo, number in
            guard let gh = await GitHubCLI.locateGH(),
                  case .pr(let state) = await AgentPRWatch.readWithComments(repo: repo, number: number, gh: gh, run: run) else { return nil }
            return state
        }, notify: notify, delivered: delivered)
    }
}

public protocol AgentWaitControlling: Sendable {
    func awaitEvent(_ request: AgentWaitRequest) async -> String
    func listWaits() async -> String
    func closeWait(_ target: String) async -> String
}

public actor AgentWaitWatch: AgentWaitControlling {
    private let store: AgentWaitStore
    private let host: AgentWaitHost
    private let now: @Sendable () -> Date
    private var lastRead: Date?
    private var ticking = false
    private var loop: Task<Void, Never>?
    private var seenComments: [String: [String]] = [:]

    public init(store: AgentWaitStore, host: AgentWaitHost, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store; self.host = host; self.now = now
    }

    public func launch() async {
        let cut = await store.state().waits.filter { $0.state == .fired && $0.followUpTaskID == nil && $0.failure == nil }
        guard !cut.isEmpty else { return }
        let tasks = await host.tasks()
        for wait in cut {
            if let child = tasks.first(where: { $0.requestID == wait.requestID }) {
                _ = try? await record(wait.id, child: child.id, failure: nil)
            } else if (try? await record(wait.id, child: nil, failure: AgentWaits.shutdownFailure)) == true {
                await host.notify("기다림 못 보냄: \(AgentWaits.what(wait)) · \(AgentWaits.shutdownFailure)")
            }
        }
    }

    public func start(every interval: Duration = .seconds(5)) {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pump()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() { loop?.cancel(); loop = nil }

    private func pump() async {
        let due = lastRead.map { now().timeIntervalSince($0) >= AgentWaits.pollInterval } ?? true
        await tick(readPRs: due)
    }

    public func tick(readPRs: Bool) async {
        guard !ticking, await store.health() == .ok else { return }
        ticking = true
        defer { ticking = false }
        let at = now()
        let expiring = await store.state().waits.filter { $0.state == .open && at >= $0.expiresAt }
        if !expiring.isEmpty {
            let ids = Set(expiring.map(\.id))
            let expired: Void? = try? await store.apply { state in
                for index in state.waits.indices where ids.contains(state.waits[index].id) && state.waits[index].state == .open {
                    state.waits[index].state = .expired
                    state.waits[index].endedAt = at
                }
            }
            if expired != nil {
                for wait in expiring { await host.notify("기다림 끝남: \(AgentWaits.what(wait))") }
            }
        }
        if readPRs {
            lastRead = at
            let open = Set(await store.state().waits.filter { $0.state == .open }.map(\.id))
            seenComments = seenComments.filter { open.contains($0.key) }
            let targets = Set(await store.state().waits.filter { $0.state == .open }.compactMap { wait -> String? in
                wait.kind == .taskFinished ? nil : wait.prKey
            })
            for key in targets.sorted() {
                guard let wait = await store.state().waits.first(where: { $0.prKey == key }), let repo = wait.repo, let number = wait.number,
                      let pr = await host.readPR(repo, number) else { continue }
                for wait in await store.state().waits where wait.state == .open && wait.prKey == key && wait.kind == .reviewPosted && wait.seen == nil {
                    if let baseline = wait.baseline { seenComments[wait.id] = AgentWaits.freshComments(baseline: baseline, pr: pr).map(\.id) }
                }
                await observe { $0.state == .open && $0.prKey == key ? AgentWaits.observe($0, pr: pr) : $0 }
            }
        }
        let tasks = await host.tasks()
        let taskIndex = AgentWaits.ThreadIndex(tasks: tasks)
        await observe { AgentWaits.observe($0, index: taskIndex) }
        var busy: Set<String> = []
        for wait in await store.state().waits.filter({ $0.state == .open && $0.seen != nil }).sorted(by: { $0.createdAt < $1.createdAt }) {
            let thread = taskIndex.threadKey(task: wait.originTask, stored: wait.thread) ?? wait.thread
            guard busy.insert(thread).inserted else { continue }
            let latest = taskIndex.latest(thread: thread)
            if let latest, !latest.status.isTerminal { continue }
            var ready = wait
            var red = false
            if wait.kind == .ciFinished {
                guard let repo = wait.repo, let number = wait.number, let pr = await host.readPR(repo, number) else { continue }
                await observe { $0.id == wait.id ? AgentWaits.observe($0, pr: pr) : $0 }
                guard let fresh = await store.state().waits.first(where: { $0.id == wait.id }), fresh.seen != nil else { continue }
                ready = fresh
                red = fresh.seen?.head == pr.headRefOid && pr.checks.contains(where: \.isFailed)
            }
            let now = AgentWaits.latest(thread: thread, in: await host.tasks())
            if let now, !now.status.isTerminal { continue }
            if AgentWaits.answered(ready, thread: thread, red: red, comments: seenComments[wait.id], records: await host.delivered()) {
                await answer(ready)
                continue
            }
            await fire(ready, latest: now)
        }
    }

    private func answer(_ wait: AgentWait) async {
        let at = now()
        let seen = wait.seen
        guard (try? await store.apply({ state -> Bool in
            guard let index = state.waits.firstIndex(where: { $0.id == wait.id }), state.waits[index].state == .open,
                  at < state.waits[index].expiresAt, seen != nil, state.waits[index].seen == seen else { return false }
            state.waits[index].state = .closed
            state.waits[index].endedAt = at
            return true
        })) == true else { return }
        seenComments[wait.id] = nil
        await host.notify(AgentWaits.answeredLine(wait))
    }

    private func observe(_ change: @escaping @Sendable (AgentWait) -> AgentWait) async {
        let waits = await store.state().waits
        var changed = false
        for wait in waits where change(wait) != wait { changed = true; break }
        guard changed else { return }
        _ = try? await store.apply { state in state.waits = state.waits.map(change) }
    }

    private func fire(_ wait: AgentWait, latest: TaskRecord?) async {
        let at = now()
        let seen = wait.seen
        guard let fired = try? await store.apply({ state -> AgentWait? in
            guard let index = state.waits.firstIndex(where: { $0.id == wait.id }), state.waits[index].state == .open,
                  at < state.waits[index].expiresAt, seen != nil, state.waits[index].seen == seen else { return nil }
            state.waits[index].state = .fired
            state.waits[index].endedAt = at
            return state.waits[index]
        }), let text = AgentWaits.text(fired) else { return }
        var failure: String?
        var child: UUID?
        if let latest, latest.kind == .codex {
            do { child = try await host.followUp(latest.id, text, fired.requestID) }
            catch DarvisError.followUpRefused(let message) {
                let tasks = await host.tasks()
                let now = AgentWaits.latest(thread: AgentWaits.threadKey(task: fired.originTask, stored: fired.thread, in: tasks) ?? fired.thread,
                                            in: tasks)
                if let now, now.id != latest.id || !now.status.isTerminal, (try? await reopen(fired.id)) == true { return }
                failure = String(SecretText.scrub(message).prefix(200))
            }
            catch { failure = String(SecretText.scrub(error.localizedDescription).prefix(200)) }
        } else {
            failure = latest == nil ? AgentWaits.missingFailure : AgentWaits.kindFailure
        }
        _ = try? await record(fired.id, child: child, failure: failure)
        if let failure { await host.notify("기다림 못 보냄: \(AgentWaits.what(fired)) · \(failure)") }
    }

    private func reopen(_ id: String) async throws -> Bool {
        try await store.apply { state in
            guard let index = state.waits.firstIndex(where: { $0.id == id }), state.waits[index].state == .fired,
                  state.waits[index].followUpTaskID == nil, state.waits[index].failure == nil else { return false }
            state.waits[index].state = .open
            state.waits[index].endedAt = nil
            return true
        }
    }

    private func record(_ id: String, child: UUID?, failure: String?) async throws -> Bool {
        try await store.apply { state in
            guard let index = state.waits.firstIndex(where: { $0.id == id }), state.waits[index].state == .fired else { return false }
            state.waits[index].followUpTaskID = child
            state.waits[index].failure = failure
            return true
        }
    }

    public static let codexOnly = "Codex 코딩 작업만 기다렸다 이어갈 수 있어요. Claude Code나 다른 작업은 직접 다시 맡겨 주세요."
    public static let noThread = "이어갈 Codex 코딩 작업을 찾지 못했어요. 어느 작업인지 알려 주세요."
    public static let badEvent = "기다릴 일은 ci_finished, review_posted, task_finished 중 하나예요."
    public static let badPR = "PR 주소(https://github.com/owner/repo/pull/12)나 owner/repo#12로 알려 주세요."
    public static let badTask = "기다릴 다른 작업을 찾지 못했어요. 작업 id를 알려 주세요."

    public func awaitEvent(_ request: AgentWaitRequest) async -> String {
        if let damaged = await damagedLine() { return damaged }
        let tasks = await host.tasks()
        let chosen: TaskRecord?
        if request.thread.trimmingCharacters(in: .whitespaces).isEmpty {
            chosen = CodexTaskThreads.latest(in: tasks, kind: .codex).first { $0.agentConversation != true }
        } else {
            chosen = UUID(uuidString: request.thread.trimmingCharacters(in: .whitespaces)).flatMap { id in tasks.first { $0.id == id } }
        }
        guard let chosen else { return Self.noThread }
        let thread = AgentWaits.key(of: chosen, in: tasks)
        let latest = AgentWaits.latest(thread: thread, in: tasks) ?? chosen
        guard chosen.kind == .codex, latest.kind == .codex, latest.agentConversation != true else { return Self.codexOnly }
        guard let kind = AgentWait.Kind(rawValue: request.event) else { return Self.badEvent }
        let at = now()
        let hours = request.hours > 0 ? request.hours : AgentWaits.defaultTimeout / 3600
        let words = SecretText.scrub(request.request.trimmingCharacters(in: .whitespacesAndNewlines))
        var wait = AgentWait(id: AgentWaits.newID(), thread: thread, originTask: chosen.id,
                             request: String((words.isEmpty ? latest.prompt : words).prefix(AgentWaits.requestLimit)), kind: kind,
                             createdAt: at, expiresAt: at.addingTimeInterval(min(hours * 3600, AgentWaits.longestTimeout)))
        let target = request.target.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .taskFinished {
            guard let id = UUID(uuidString: target), let other = tasks.first(where: { $0.id == id }) else { return Self.badTask }
            let otherThread = AgentWaits.key(of: other, in: tasks)
            guard otherThread != thread else { return Self.badTask }
            wait.targetTask = other.id
            wait.targetThread = otherThread
            wait.targetTitle = String(TerminalText.oneLine(AgentWaits.latest(thread: otherThread, in: tasks)?.title ?? other.title).prefix(AgentWaits.titleLimit))
        } else {
            guard let pr = Self.pullRequest(target) else { return Self.badPR }
            wait.repo = pr.repo
            wait.number = pr.number
        }
        let made = wait
        enum Outcome: Sendable { case made(AgentWait), existing(AgentWait), full }
        let outcome: Outcome
        do {
            outcome = try await store.apply { state -> Outcome in
                if let existing = state.waits.first(where: { $0.state == .open && $0.kind == made.kind && $0.prKey == made.prKey
                    && $0.targetThread == made.targetThread
                    && (AgentWaits.threadKey(task: $0.originTask, stored: $0.thread, in: tasks) ?? $0.thread) == thread }) {
                    return .existing(existing)
                }
                guard state.waits.filter({ $0.state == .open }).count < AgentWaits.maxOpen else { return .full }
                state.waits.append(made)
                return .made(made)
            }
        } catch {
            return error.localizedDescription
        }
        switch outcome {
        case .full: return AgentWaits.fullLine
        case .existing(let wait): return "이미 기다리고 있어요 #\(wait.id): \(AgentWaits.what(wait))"
        case .made(let wait):
            return "기다릴게요 #\(wait.id): \(AgentWaits.what(wait)) 되면 '\(String(latest.title.prefix(40)))' 이어서 맡겨요 · \(Self.clock(wait.expiresAt))까지"
        }
    }

    public func listWaits() async -> String {
        if let damaged = await damagedLine() { return damaged }
        let open = await store.state().waits.filter { $0.state == .open }.sorted { $0.createdAt < $1.createdAt }
        guard !open.isEmpty else { return "기다리는 것이 없어요." }
        let tasks = await host.tasks()
        return open.map { wait in
            let thread = AgentWaits.threadKey(task: wait.originTask, stored: wait.thread, in: tasks) ?? wait.thread
            let title = AgentWaits.latest(thread: thread, in: tasks).map { " · '\(String($0.title.prefix(40)))'" } ?? ""
            return "#\(wait.id) · \(AgentWaits.what(wait))\(title) · \(Self.clock(wait.expiresAt))까지"
        }.joined(separator: "\n")
    }

    public func closeWait(_ target: String) async -> String {
        if let damaged = await damagedLine() { return damaged }
        var words = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if words.hasPrefix("#") { words.removeFirst() }
        let open = await store.state().waits.filter { $0.state == .open }
        let byID = open.filter { $0.id == words.lowercased() }
        let matches = !byID.isEmpty || words.isEmpty ? byID : open.filter { AgentWaits.what($0).localizedCaseInsensitiveContains(words) }
        guard matches.count == 1, let wait = matches.first else {
            return matches.isEmpty ? "그런 기다림이 없어요."
                : "기다림 \(matches.count)개가 맞아요: " + matches.map { "#\($0.id) \(AgentWaits.what($0))" }.joined(separator: ", ") + ". id 하나로 다시 말해 주세요."
        }
        let at = now()
        do {
            let closed = try await store.apply { state -> Bool in
                guard let index = state.waits.firstIndex(where: { $0.id == wait.id }), state.waits[index].state == .open else { return false }
                state.waits[index].state = .closed
                state.waits[index].endedAt = at
                return true
            }
            return closed ? "닫았어요 #\(wait.id): \(AgentWaits.what(wait))" : "이미 끝난 기다림이에요 #\(wait.id)."
        } catch {
            return error.localizedDescription
        }
    }

    private func damagedLine() async -> String? {
        await store.health() == .damaged ? AgentWaitStoreError.damaged.errorDescription : nil
    }

    static func pullRequest(_ text: String) -> TaskPRFollow.Target? {
        if let link = TaskPRFollow.links(in: text).first { return link }
        let parts = text.split(separator: "#")
        guard parts.count == 2, let number = Int(parts[1]), number > 0,
              let repo = AgentPRReturn.githubRepo(remote: "https://github.com/\(parts[0])") else { return nil }
        return .init(repo: repo, number: number)
    }

    static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.dateFormat = "M월 d일 HH:mm"
        return formatter.string(from: date)
    }
}

@MainActor public final class LatePRFollow {
    public weak var watch: TaskPRFollowWatch?
    public nonisolated init() {}
    public var records: [AgentPRReturnRecord] { watch?.records ?? [] }
}

public final class LateHostClient: @unchecked Sendable {
    private let lock = NSLock()
    private weak var client: HostClient?
    public init() {}
    public func bind(_ client: HostClient) { lock.withLock { self.client = client } }
    public var value: HostClient? { lock.withLock { client } }
}
