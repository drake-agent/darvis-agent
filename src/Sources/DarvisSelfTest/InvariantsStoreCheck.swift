import Foundation
import DarvisCore

private enum InboxOp: CustomStringConvertible {
    case event(sub: String, key: String, separate: Bool), start, finish(Bool), pause, resume, end, tick(TimeInterval)
    var description: String {
        switch self {
        case let .event(sub, key, separate): return "event(\(sub),\(key)\(separate ? ",separate" : ""))"
        case .start: return "start"
        case .finish(let ok): return ok ? "finish" : "fail"
        case .pause: return "pause"
        case .resume: return "resume"
        case .end: return "end"
        case .tick(let seconds): return "tick(\(Int(seconds)))"
        }
    }
}

func eventInboxInvariants() throws {
    let a = "mac-A", b = "mac-B"
    var ops: [InboxOp] = [.start, .finish(true), .finish(false), .pause, .resume, .end, .tick(31), .tick(31 * 86_400)]
    for sub in [a, b, "mac-none"] { for key in ["k1", "k2"] { ops.append(.event(sub: sub, key: key, separate: false)) } }
    ops.append(.event(sub: a, key: "k3", separate: true))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var failure: String?
    let sequences = invariantSequences(ops, depth: 4)
    for sequence in sequences {
        var state = EventInboxState()
        state.subscriptions = [a, b].map { EventSubscription(id: $0, source: EventInbox.localSource, targetID: $0, eventTypes: [], selfActors: [], enabled: true) }
        var now = start
        var separateIDs = Set<String>()
        var accepted: [String: Date] = [:]
        func fail(_ what: String) { failure = failure ?? "\(sequence) \(what)" }
        for op in sequence {
            switch op {
            case let .event(sub, key, separate):
                let (verdict, next) = EventInbox.decideLocal(LocalEvent(subscriptionID: sub, key: key, separate: separate), state: state, now: now)
                if verdict.reason == .accepted {
                    if let seen = accepted["\(sub)|\(key)"], now.timeIntervalSince(seen) < EventInbox.seenKeyLifetime { fail("accepted twice") }
                    accepted["\(sub)|\(key)"] = now
                    if separate, let id = verdict.triggerID { separateIDs.insert(id) }
                }
                state = next
            case .start:
                guard let open = state.triggers.last(where: { $0.status == .open }) else { continue }
                let (decision, next) = EventInbox.mayStart(triggerID: open.id, state: state, now: now, calendar: calendar)
                if decision == .allowed, state.subscriptions.first(where: { $0.id == open.subscriptionID })?.state != .active { fail("started while not active") }
                state = next
            case .finish(let ok):
                guard let running = state.triggers.last(where: { $0.status == .running }) else { continue }
                state = EventInbox.finish(triggerID: running.id, succeeded: ok, state: state, now: now).1
            case .pause: state = EventInbox.setState(subscriptionID: a, to: .paused(reason: "user"), state: state, now: now)
            case .resume: state = EventInbox.setState(subscriptionID: a, to: .active, state: state, now: now)
            case .end: state = EventInbox.setState(subscriptionID: b, to: .ended, state: state, now: now)
            case .tick(let seconds): now = now.addingTimeInterval(seconds)
            }
            if Set(state.triggers.map(\.id)).count != state.triggers.count { fail("duplicate trigger id") }
            if state.history.count > EventInbox.maxHistory || state.seen.count > EventInbox.maxSeenKeys { fail("over a cap") }
            if state.seen.keys.contains(where: { $0.count != 64 || !$0.allSatisfy(\.isHexDigit) || $0.lowercased() != $0 }) { fail("raw seen key") }
            for subscription in state.subscriptions {
                let open = state.triggers.filter { $0.subscriptionID == subscription.id && $0.status == .open }
                if subscription.state != .active, !open.isEmpty { fail("open trigger on a stopped subscription") }
                let folded = open.filter { !separateIDs.contains($0.id) }.map(\.createdAt).sorted()
                for (earlier, later) in zip(folded, folded.dropFirst()) where later.timeIntervalSince(earlier) < subscription.debounce { fail("two open triggers in one debounce window") }
                if (state.runGuards[subscription.id]?.consecutiveFailures ?? 0) >= EventInbox.maxConsecutiveFailures, subscription.state == .active { fail("3 failures left it active") }
            }
        }
    }
    try requireAll("event inbox: unique trigger ids, caps, hashed seen keys, one open trigger per debounce window, no start or open trigger while paused or ended, no repeat accept, 3 failures pause", sequences.count, failure)
}

func eventInboxFailureScenario() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    var state = EventInboxState()
    state.subscriptions = [EventSubscription(id: "mac-A", source: EventInbox.localSource, targetID: "A", eventTypes: [], selfActors: [], enabled: true)]
    var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func offer(_ key: String) throws -> String {
        let (verdict, next) = EventInbox.decideLocal(LocalEvent(subscriptionID: "mac-A", key: key, separate: true), state: state, now: now)
        state = next
        return try unwrapOrFail(verdict.triggerID, "trigger for \(key)")
    }
    for (key, at) in [("k1", 0.0), ("k2", 60), ("k3", 360)] {
        now = Date(timeIntervalSinceReferenceDate: 800_000_000 + at)
        let trigger = try offer(key)
        let (decision, started) = EventInbox.mayStart(triggerID: trigger, state: state, now: now, calendar: calendar)
        try require(decision == .allowed, "event inbox: failure \(key) starts after its backoff")
        state = started
        if key == "k3" { _ = try offer("k4") }
        state = EventInbox.finish(triggerID: trigger, succeeded: false, state: state, now: now).1
    }
    try require(state.subscriptions[0].state == .paused(reason: EventInbox.pauseReason), "event inbox: three failures in a row pause the subscription")
    try require(state.triggers.contains { $0.status == .open }, "counterexample: the automatic pause leaves an offered trigger open")
}

func knownCounterexamples() throws {
    try require(CallJobRef.explicitID("열세번째 멈춰") == "3" && CallJobRef.explicitID("스물두번째 멈춰") == "2",
                "counterexample: CallJobRef.explicitID hears 열세번째 as 3 and 스물두번째 as 2")
    let event = AgentInbox.Event(agent: .codex, sessionID: "s1", cwd: "/tmp", state: .working, message: String(repeating: "a", count: 299) + " b")
    let once = event.validated(), twice = once?.validated()
    try require(once != nil && twice != nil && once != twice, "counterexample: AgentInbox.Event.validated is not idempotent at the 300-character cut")
    struct Stamp: Codable, Equatable { var at: Date }
    let stamp = Stamp(at: Date(timeIntervalSince1970: 0.25))
    let back = try LocalAsk.wireDecoder.decode(Stamp.self, from: LocalAsk.wireEncoder.encode(stamp))
    try require(back != stamp && back.at == Date(timeIntervalSince1970: 0), "counterexample: LocalAsk wire dates drop fractional seconds")
    try require(CodingIntent.isCoding("버그 고치지 마", isQuestion: CodingIntent.isQuestion("버그 고치지 마")),
                "counterexample: CodingIntent.isCoding takes 버그 고치지 마 as coding work")
    try require("\u{00E9}" == "e\u{0301}" && StableHash.fnv1a("\u{00E9}") != StableHash.fnv1a("e\u{0301}")
                && StableHash.fnv1a("") == 0xCBF2_9CE4_8422_2325 && StableHash.fnv1a("a") == 0xAF63_DC4C_8601_EC8C,
                "counterexample: StableHash.fnv1a differs on canonically equal strings (vectors pinned)")
    var first = CodexApprovalRequest(kind: .command, command: "ls", cwd: "/tmp")
    var second = first
    first.proposalDigest = "one"; second.proposalDigest = "two"
    try require(first == second, "counterexample: CodexApprovalRequest == ignores proposalDigest")
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let later = now.addingTimeInterval(EventInbox.seenKeyLifetime + 60)
    var state = EventInbox.markSeenLocal(subscriptionID: "mac-A", keys: ["k"], state: EventInboxState(), now: now)
    state = EventInbox.markSeenLocal(subscriptionID: "mac-A", keys: ["k"], state: state, now: later)
    try require(!EventInbox.isSeenLocal(subscriptionID: "mac-A", key: "k", state: state, now: later),
                "counterexample: EventInbox.markSeenLocal does not renew an expired seen key")
}

private enum StoreOp: String, CaseIterable {
    case run, awaitInput, rawAwaitInput, awaitApproval, claimApproval, resolveApproval, cancel, finish, finishStale, ackCancel, fail, recover,
         restart, requeue
}

func taskStoreInvariants() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-invariants-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let settled: Set<TaskStatus> = [.completed, .cancelled, .failed]
    var failure: String?
    var awaitingWithoutInput = false
    var reached = Set<TaskStatus>()
    var succeeded = Set<String>()
    let sequences = invariantSequences(StoreOp.allCases, depth: 3)
    for (number, sequence) in sequences.enumerated() {
        let directory = root.appendingPathComponent("\(number)", isDirectory: true)
        var store = try TaskStore(directory: directory)
        let id = try await store.submit(TaskRequest(kind: .codex, prompt: "check the build")).id
        func fail(_ what: String) { failure = failure ?? "\(sequence.map(\.rawValue)) \(what)" }
        for op in sequence {
            guard let before = await store.get(id) else { fail("record lost"); break }
            let generation = before.generation
            var threw = false
            do {
                switch op {
                case .run: try await store.update(id, generation: generation, status: .running, threadID: "t", turnID: "u")
                case .awaitInput:
                    let question = CodexInputQuestion(id: "q", header: "확인", question: "계속할까요?", options: [], allowsFreeText: true)
                    try await store.awaitInput(id, generation: generation, input: CodexInputRequest(questions: [question], isBlocking: true))
                case .rawAwaitInput: try await store.update(id, generation: generation, status: .awaitingInput)
                case .awaitApproval:
                    try await store.awaitApproval(id, generation: generation, approval: CodexApprovalRequest(kind: .command, command: "swift build", cwd: "/tmp"))
                case .claimApproval:
                    guard let pending = before.pendingApproval else { threw = true; break }
                    _ = try await store.claimApproval(id, generation: generation, submission: CodexApprovalSubmission(approval: pending, decision: .accept))
                case .resolveApproval:
                    guard let pending = before.pendingApproval else { threw = true; break }
                    try await store.resolveApproval(id, approvalID: pending.id)
                case .cancel: _ = try await store.cancel(id)
                case .finish: _ = try await store.finishExecution(id, generation: generation, status: .completed, result: "ok")
                case .finishStale: _ = try await store.finishExecution(id, generation: generation - 1, status: .completed, result: "late")
                case .ackCancel: _ = try await store.finishExecution(id, generation: generation - 1, status: .cancelled)
                case .fail: _ = try await store.finishExecution(id, generation: generation, status: .failed, error: "x")
                case .recover: _ = try await store.recover(id, generation: generation, status: .completed, note: "checked")
                case .restart: store = try TaskStore(directory: directory)
                case .requeue: try await store.update(id, generation: generation, status: .queued)
                }
            } catch { threw = true }
            if !threw { succeeded.insert(op.rawValue) }
            guard let after = await store.get(id) else { fail("record lost after \(op)"); break }
            if after.status.isTerminal, after.pendingInput != nil || after.pendingApproval != nil { fail("terminal with a pending gate") }
            if settled.contains(before.status), after.status != before.status { fail("left \(before.status)") }
            if after.generation < generation { fail("generation went back") }
            if after.status == .queued, before.status != .queued { fail("back to queued") }
            if threw, op != .restart, after != before { fail("a refused \(op) changed the record") }
            if op == .restart, !before.status.isTerminal, after.status != .unknown || after.generation != generation + 1 { fail("restart kept \(before.status)") }
            if after.status == .awaitingInput, after.pendingInput == nil { awaitingWithoutInput = true }
            reached.insert(after.status)
            let decoded = try JSONDecoder().decode(TaskRecord.self, from: JSONEncoder().encode(after))
            if decoded != after { fail("record does not round-trip") }
            let disk = try JSONDecoder().decode([TaskRecord].self, from: Data(contentsOf: directory.appendingPathComponent("tasks.json")))
            if disk.first(where: { $0.id == id }) != SecretText.forStore(after) { fail("disk differs from the actor after \(op)") }
        }
    }
    try requireAll("task store: settled is final, terminal clears gates, generation only grows, no way back to queued, refused ops change nothing, restart marks unknown, disk equals memory", sequences.count, failure)
    try require(reached == Set(TaskStatus.allCases), "task store: the sequences reach every status (\(reached.count) of \(TaskStatus.allCases.count))")
    let refusedAlways = Set(StoreOp.allCases.map(\.rawValue)).subtracting(succeeded)
    try require(refusedAlways == ["requeue"], "task store: every operation but requeue succeeds somewhere (never: \(refusedAlways.sorted()))")
    try require(awaitingWithoutInput, "counterexample: update(status: .awaitingInput) stores a question state with no pendingInput")
    try await approvalHistoryCap(root.appendingPathComponent("cap", isDirectory: true))
}

private func approvalHistoryCap(_ directory: URL) async throws {
    let store = try TaskStore(directory: directory)
    let id = try await store.submit(TaskRequest(kind: .codex, prompt: "long task")).id
    try await store.update(id, generation: 0, status: .running)
    try await store.awaitApproval(id, generation: 0, approval: CodexApprovalRequest(kind: .command, command: "make", cwd: "/tmp"))
    let pending = try unwrapOrFail(await store.get(id)?.pendingApproval, "pending approval")
    let submission = CodexApprovalSubmission(approval: pending, decision: .accept)
    _ = try await store.claimApproval(id, generation: 0, submission: submission)
    var notes: [String] = []
    for n in 0..<(TaskStore.approvalHistoryLimit + 5) {
        notes.append("auto \(n)")
        try await store.recordAutomaticApproval(id, generation: 0, approval: CodexApprovalRequest(kind: .command, command: "ls \(n)", cwd: "/tmp"),
                                                decision: .accept, note: "auto \(n)")
    }
    let history = try unwrapOrFail(await store.get(id)?.approvalHistory, "history")
    try require(history.count == TaskStore.approvalHistoryLimit && history.first?.submission.requestID == submission.requestID
                && history.last?.note == notes.last && history.dropFirst().map { $0.note ?? "" } == Array(notes.suffix(TaskStore.approvalHistoryLimit - 1)),
                "task store: approval history keeps 200, the unsent decision and the newest, in order")
}

private let trapCases = ["thought-clock", "trace-clock", "window-capacity", "ipv4-short", "order-keys", "restart-generation"]

func invariantTrapChild(_ name: String) throws {
    func call() { print("TRAP_CALL \(name)"); fflush(stdout) }
    switch name {
    case "thought-clock": call(); print(ThoughtRecord.clock(.infinity))
    case "trace-clock": call(); print(TraceTimeline.clock(.nan))
    case "window-capacity": call(); print(WindowRow.capacity(width: .infinity))
    case "ipv4-short": call(); print(IPv4.isCGNAT([100]))
    case "order-keys": call(); print(TaskOrder.ordered(["a"], keys: [2, 1]))
    case "restart-generation":
        let directory = URL(fileURLWithPath: try unwrapOrFail(CommandLine.arguments.last, "fixture folder"), isDirectory: true)
            .appendingPathComponent("invariant-trap-store", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let record = TaskRecord(kind: .codex, title: "t", prompt: "t", target: "Mac", status: .running, generation: Int.max)
        try JSONEncoder().encode([record]).write(to: directory.appendingPathComponent("tasks.json"))
        call()
        print(try TaskStore(directory: directory))
    default: throw CheckError.failed("unknown trap \(name)")
    }
    print("TRAP_RETURNED")
}

func invariantTraps() async throws {
    let binary = try unwrapOrFail(Bundle.main.executableURL, "selftest binary")
    for name in trapCases {
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-trap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: fixture) }
        let command = ChildProcess.Command(executable: binary, arguments: ["--invariants", "--trap", name, fixture.path],
                                           environment: ProcessInfo.processInfo.environment, input: Data())
        let run = await ChildProcess.spawn(command, timeout: 60)
        try require(run.status != 0 && run.output.contains("TRAP_CALL \(name)") && !run.output.contains("TRAP_RETURNED"),
                    "counterexample: \(name) traps (status \(run.status))")
    }
}
