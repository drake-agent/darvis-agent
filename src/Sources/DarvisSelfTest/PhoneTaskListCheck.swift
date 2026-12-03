import Foundation
import DarvisCore

extension SelfTest {
    static func phoneTaskListCheck() throws {
        func check(_ ok: Bool, _ label: String) throws { if !ok { throw CheckError.failed("phone task list: \(label)") } }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 26, hour: 15))!
        let startOfToday = calendar.startOfDay(for: now)

        var tasks: [TaskRecord] = []
        var byStatus: [TaskStatus: TaskRecord] = [:]
        for (index, status) in TaskStatus.allCases.enumerated() {
            let updated = status.isTerminal && status != .unknown ? now.addingTimeInterval(-Double(index + 1) * 60)
                : now.addingTimeInterval(-2 * 86_400 - Double(index) * 60)
            let task = TaskRecord(kind: .codex, title: "작업 \(status.rawValue)", prompt: "p", target: "Codex", status: status, // copy:fixture
                                  createdAt: updated, updatedAt: updated)
            byStatus[status] = task
            tasks.append(task)
        }
        let newerRunning = TaskRecord(kind: .claude, title: "새 작업", prompt: "p", target: "Claude", status: .running, // copy:fixture
                                      updatedAt: now.addingTimeInterval(-30))
        tasks.append(newerRunning)
        let yesterday = TaskRecord(kind: .codex, title: "어제 작업", prompt: "p", target: "Codex", status: .completed, // copy:fixture
                                   updatedAt: startOfToday.addingTimeInterval(-60))
        tasks.append(yesterday)
        let conversation = TaskRecord(kind: .conversation, title: "대화", prompt: "p", target: "Darvis", status: .running, // copy:fixture
                                      updatedAt: now)
        tasks.append(conversation)

        let waiting = AgentInbox.Session(agent: .claude, sessionID: "s-wait", cwd: "/tmp/a", state: .waiting, message: nil,
                                         lastSeen: now.addingTimeInterval(-90), stateSince: now.addingTimeInterval(-90))
        let blocked = AgentInbox.Session(agent: .codex, sessionID: "s-block", cwd: "/tmp/b", state: .blocked, message: nil,
                                         lastSeen: now.addingTimeInterval(-10), stateSince: now.addingTimeInterval(-10))
        func ask(_ id: String, _ age: TimeInterval) -> AgentInbox.Ask {
            let request = AgentInbox.AskRequest(agent: .claude, sessionID: "s-\(id)", cwd: "/tmp/c", tool: "Bash", detail: "ls")
            return AgentInbox.Ask(id: id, request: request, createdAt: now.addingTimeInterval(-age), expiresAt: now.addingTimeInterval(55))
        }
        let older = ask("a-old", 40), newer = ask("a-new", 5)
        let phone = AgentInbox.PhoneView(total: 5, waiting: [waiting, blocked], asks: [older, newer])

        let sections = PhoneTaskList.sections(tasks: tasks, phone: phone, now: now, calendar: calendar)
        let order: [PhoneTaskList.Group] = [.asks, .awaitingApproval, .awaitingInput, .working, .queued, .endedToday]
        try check(sections.map(\.group) == order, "group order \(sections.map(\.group))")
        func ids(_ group: PhoneTaskList.Group) -> [String] { sections.first { $0.group == group }?.rows.map(\.id) ?? [] }
        func task(_ status: TaskStatus) -> String { PhoneTaskList.Row.task(byStatus[status]!).id }

        try check(ids(.asks) == [PhoneTaskList.Row.ask(newer).id, PhoneTaskList.Row.ask(older).id], "asks newest first \(ids(.asks))")
        try check(ids(.awaitingApproval) == [task(.awaitingApproval)], "approval group \(ids(.awaitingApproval))")
        try check(ids(.awaitingInput) == [PhoneTaskList.Row.session(blocked).id, PhoneTaskList.Row.session(waiting).id, task(.awaitingInput)],
                  "answer group \(ids(.awaitingInput))")
        try check(ids(.working) == [PhoneTaskList.Row.task(newerRunning).id, task(.running), task(.cancelling), task(.unknown)],
                  "working group newest first \(ids(.working))")
        try check(ids(.queued) == [task(.queued)], "queued group \(ids(.queued))")
        try check(ids(.endedToday) == [task(.cancelled), task(.completed), task(.failed)], "today group \(ids(.endedToday))")

        let all = Set(sections.flatMap { $0.rows.map(\.id) })
        try check(!all.contains(PhoneTaskList.Row.task(yesterday).id), "yesterday's completed task is listed")
        try check(!all.contains(PhoneTaskList.Row.task(conversation).id), "the conversation task is listed")

        let working = AgentInbox.Session(agent: .claude, sessionID: "s-work", cwd: "/tmp/d", state: .working, message: nil,
                                         lastSeen: now, stateSince: now)
        let withWorking = PhoneTaskList.sections(tasks: [], phone: AgentInbox.PhoneView(total: 1, waiting: [working], asks: []),
                                                 now: now, calendar: calendar)
        try check(withWorking.isEmpty, "a working session is listed")

        let tieDate = now.addingTimeInterval(-5)
        let a = TaskRecord(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!, kind: .codex, title: "a", prompt: "p",
                           target: "Codex", status: .queued, updatedAt: tieDate)
        let b = TaskRecord(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!, kind: .codex, title: "b", prompt: "p",
                           target: "Codex", status: .queued, updatedAt: tieDate)
        let tie = PhoneTaskList.sections(tasks: [b, a], phone: nil, now: now, calendar: calendar)
        try check(tie.first?.rows.map(\.id) == [PhoneTaskList.Row.task(a).id, PhoneTaskList.Row.task(b).id], "tie by id")

        try check(PhoneTaskList.sections(tasks: [], phone: nil, now: now, calendar: calendar).isEmpty, "nil view, no tasks gives groups")
        try check(PhoneTaskList.sections(tasks: [], phone: AgentInbox.PhoneView(total: 0, waiting: [], asks: []), now: now,
                                         calendar: calendar).isEmpty, "empty input gives groups")
        print("DARVIS_PHONE_TASK_LIST_OK: six groups in order, newest first, ties by id, yesterday and conversation left out, empty gives none")
    }
}
