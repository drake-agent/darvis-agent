import Foundation
import DarvisCore
import DarvisUI

@MainActor
func taskIndexCheck() async throws {
    var random = SystemRandomNumberGenerator()
    for round in 0..<200 {
        let count = round < 20 ? round : Int.random(in: 0...600, using: &random)
        var ids: [UUID] = (0..<count).map { index in
            round.isMultiple(of: 2) ? UUID(uuidString: String(format: "00000000-0000-0000-0000-%012x", index))! : UUID()
        }
        for index in ids.indices where index > 0 && Int.random(in: 0..<10, using: &random) == 0 {
            ids[index] = ids[Int.random(in: 0..<index, using: &random)]
        }
        let first = TaskIndex(ids), last = TaskIndex(ids, firstWins: false)
        let lastSeen = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { _, later in later })
        for id in ids + (0..<20).map({ _ in UUID() }) {
            guard first.position(of: id) == ids.firstIndex(of: id), last.position(of: id) == lastSeen[id] else {
                throw CheckError.failed("task-index: round \(round) disagrees on \(id)")
            }
        }

        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let tasks = (0..<count).map { index in
            let offset = round.isMultiple(of: 5) ? Double(index / 3) : Double(Int.random(in: 0..<max(1, count / 4), using: &random))
            let messages = (0..<Int.random(in: 0...3, using: &random)).map { turn in
                ConversationMessage(role: .user, text: "\(index).\(turn)",
                                    createdAt: base.addingTimeInterval(Double(Int.random(in: 0..<max(1, count / 2), using: &random))))
            }
            return TaskRecord(kind: .conversation, title: "\(index)", prompt: "", target: "Darvis", messages: messages,
                              createdAt: round % 13 == 0 && index == count / 2 ? Date(timeIntervalSinceReferenceDate: .nan)
                                  : base.addingTimeInterval(offset))
        }
        guard TaskOrder.byCreation(tasks).map(\.id) == tasks.sorted(by: { $0.createdAt < $1.createdAt }).map(\.id),
              TaskOrder.messages(of: tasks).map(\.id) == tasks.flatMap(\.messages).sorted(by: { $0.createdAt < $1.createdAt }).map(\.id) else {
            throw CheckError.failed("task-index: round \(round) order differs from a stable sort")
        }
    }
    try require(true, "task-index: index and order match scan, dictionary and stable sort over 200 rounds")

    for round in 0..<200 {
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let spread = Int.random(in: 1...40, using: &random)
        let time = { base.addingTimeInterval(Double(Int.random(in: 0..<spread, using: &random))) }
        let roles: [MessageRole] = [.user, .assistant, .system]
        var messages = (0..<Int.random(in: 0...60, using: &random)).map { _ in
            ConversationMessage(role: roles.randomElement(using: &random)!, text: "", createdAt: time())
        }
        var tasks = (0..<Int.random(in: 0...60, using: &random)).map { _ in
            TaskRecord(kind: .conversation, title: "", prompt: "", target: "Darvis", createdAt: time())
        }
        if round % 3 != 0 {
            messages.sort { $0.createdAt < $1.createdAt }
            tasks.sort { $0.createdAt < $1.createdAt }
        }
        let nan = Date(timeIntervalSinceReferenceDate: .nan)
        if round % 7 == 0, !messages.isEmpty { messages[Int.random(in: 0..<messages.count, using: &random)].createdAt = nan }
        if round % 11 == 0, !tasks.isEmpty { tasks[Int.random(in: 0..<tasks.count, using: &random)].createdAt = nan }
        let since: Date? = round % 4 == 0 ? (round % 28 == 0 ? nan : base.addingTimeInterval(Double(spread / 2))) : nil
        let merged = messages.filter { $0.role != .assistant }.map(TimelineItem.message) + tasks.map(TimelineItem.work)
        let expected = merged.filter { since == nil || $0.date >= since! }.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            return lhs.sortRank < rhs.sortRank
        }
        guard TimelineItem.timeline(messages: messages, tasks: tasks, since: since).map(\.id) == expected.map(\.id) else {
            throw CheckError.failed("task-index: timeline round \(round) differs from the sort it replaced")
        }
    }
    try require(true, "task-index: timeline rows match the old merge-and-sort over 200 rounds")

    let statuses = TaskStatus.allCases
    let kinds: [TaskKind] = [.conversation, .codex, .claude, .mission, .research]
    for round in 0..<100 {
        let tasks = (0..<Int.random(in: 0...80, using: &random)).map { _ in
            var task = TaskRecord(kind: kinds.randomElement(using: &random)!, title: "", prompt: "", target: "Darvis",
                                  status: statuses.randomElement(using: &random)!)
            if Bool.random(using: &random) { task.pendingApproval = CodexApprovalRequest(kind: .command, command: "ls") }
            if Bool.random(using: &random) { task.pendingInput = CodexInputRequest(questions: [], isBlocking: true) }
            return task
        }
        let flags = TaskFlags.column(tasks)
        let pairs: [((TaskFlags) -> Bool, (TaskRecord) -> Bool)] = [
            (\.showsApproval, { $0.status == .awaitingApproval && $0.pendingApproval != nil }),
            ({ $0.contains(.awaitingInput) }, { $0.status == .awaitingInput }),
            ({ $0.contains(.awaitingApproval) }, { $0.status == .awaitingApproval }),
            ({ !$0.isDisjoint(with: [.running, .queued]) }, { $0.status == .running || $0.status == .queued }),
            ({ !$0.contains(.terminal) }, { !$0.status.isTerminal }),
            ({ $0.showsApproval || $0.showsInput },
             { ($0.status == .awaitingApproval && $0.pendingApproval != nil) || ($0.status == .awaitingInput && $0.pendingInput != nil) }),
            ({ !$0.isDisjoint(with: [.awaitingApproval, .awaitingInput]) }, { $0.status == .awaitingApproval || $0.status == .awaitingInput }),
            ({ $0.contains(.codingAgent) && !$0.isDisjoint(with: [.queued, .running, .cancelling]) },
             { $0.kind.isCodingAgent && [.queued, .running, .cancelling].contains($0.status) }),
            ({ $0.contains(.hasInput) }, { $0.pendingInput != nil }),
        ]
        for (number, pair) in pairs.enumerated() where flags.map(pair.0) != tasks.map(pair.1) {
            throw CheckError.failed("task-index: status bits round \(round) question \(number) differ from the record test")
        }
    }
    try require(true, "task-index: the packed status column answers nine view questions like the record scans")

    let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let early = TaskRecord(kind: .conversation, title: "early", prompt: "", target: "Darvis",
                           messages: [ConversationMessage(role: .assistant, text: "late answer", createdAt: base.addingTimeInterval(50))],
                           createdAt: base, updatedAt: base)
    let later = TaskRecord(kind: .conversation, title: "later", prompt: "", target: "Darvis",
                           messages: [ConversationMessage(role: .user, text: "question", createdAt: base.addingTimeInterval(20))],
                           createdAt: base.addingTimeInterval(10), updatedAt: base.addingTimeInterval(10))
    let client = TaskIndexCheckClient(records: [later, early])
    let model = DarvisViewModel(client: client)
    var newer = early
    newer.title = "kept"
    newer.updatedAt = base.addingTimeInterval(100)
    model.tasks = [newer]
    let before = model.lastSuccessfulRefreshAt
    model.refresh()
    for _ in 0..<10_000 where model.lastSuccessfulRefreshAt == before { await Task.yield() }
    try require(model.tasks.map(\.title) == ["kept", "later"], "task-index: refresh keeps the newer local copy and orders by creation")
    try require(model.messages.map(\.text) == ["question", "late answer"], "task-index: refresh orders messages across tasks by time")
    model.tasks[0].status = .awaitingInput
    try require(model.taskFlags == TaskFlags.column(model.tasks) && model.taskFlags[0].contains(.awaitingInput)
                    && model.lastTask(where: { $0.contains(.awaitingInput) })?.title == "kept",
                "task-index: the status column follows the list, an in-place edit included")
    try conversationChainCheck(base: base)
}

private func conversationChainCheck(base: Date) throws {
    func turn(_ name: String, kind: TaskKind = .conversation, parent: TaskRecord? = nil, at offset: Double) -> TaskRecord {
        var record = TaskRecord(kind: kind, title: name, prompt: name, target: "Darvis",
                                messages: [ConversationMessage(role: .user, text: name, createdAt: base.addingTimeInterval(offset)),
                                           ConversationMessage(role: .assistant, text: "re \(name)", createdAt: base.addingTimeInterval(offset + 1))],
                                createdAt: base.addingTimeInterval(offset), updatedAt: base.addingTimeInterval(offset))
        record.parentTaskID = parent?.id
        return record
    }
    let first = turn("a", at: 0), second = turn("b", parent: first, at: 10), third = turn("c", parent: second, at: 20)
    let other = turn("other", at: 15), coding = turn("fix", kind: .codex, parent: third, at: 30)
    var note = third
    note.messages.append(ConversationMessage(role: .system, text: "card made", createdAt: base.addingTimeInterval(25)))
    let tasks = [first, second, other, note, coding]
    let names = { (rows: [TimelineItem]) in rows.map { row -> String in
        switch row {
        case .message(let message): return "\(message.role == .user ? "say" : "note"):\(message.text)"
        case .work(let task): return "card:\(task.title)"
        case .chat: return "chat"
        }
    } }
    try require(names(TimelineItem.focused(note, in: tasks)) == ["say:a", "card:a", "say:b", "card:b", "say:c", "card:c", "note:card made"],
                "task-index: a conversation turn shows the turns before it, each with Alex's words, unrelated talk left out")
    try require(names(TimelineItem.focused(first, in: tasks)) == ["card:a"] && names(TimelineItem.focused(other, in: tasks)) == ["card:other"],
                "task-index: a first turn stays one card, as before")
    try require(names(TimelineItem.focused(coding, in: tasks)) == ["card:fix"],
                "task-index: a coding task that follows a conversation stays alone")
    var loopA = turn("x", at: 40), loopB = turn("y", parent: loopA, at: 41)
    loopA.parentTaskID = loopB.id
    loopB.parentTaskID = loopA.id
    try require(TimelineItem.conversationChain(ending: loopB, in: [loopA, loopB]).map(\.title) == ["x", "y"],
                "task-index: a parent loop ends the chain instead of hanging")
    let long = (0..<40).reduce(into: [TaskRecord]()) { chain, index in chain.append(turn("t\(index)", parent: chain.last, at: 100 + Double(index))) }
    try require(TimelineItem.conversationChain(ending: long[39], in: long).map(\.title) == (10..<40).map { "t\($0)" },
                "task-index: a long conversation shows its last 30 turns")
}

private struct TaskIndexCheckClient: DarvisClient {
    let records: [TaskRecord]
    func listTasks() async throws -> [TaskRecord] { records }
    func submit(_ request: TaskRequest) async throws -> TaskRecord { throw DarvisError.missingTask }
    func cancel(_ id: UUID) async throws -> TaskRecord { throw DarvisError.missingTask }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord { throw DarvisError.missingTask }
}
