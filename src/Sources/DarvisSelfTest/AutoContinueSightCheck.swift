import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func autoContinueSightCheck(root: URL) async throws {
        let now = Date()
        let old = now.addingTimeInterval(-10 * 24 * 60 * 60)
        func limitStop(reset: Date, at date: Date) -> TaskRecord {
            var record = TaskRecord(kind: .claude, title: "한도 멈춤", prompt: "p", target: "Claude Code", status: .failed,
                                    createdAt: date, updatedAt: date)
            record.threadID = UUID().uuidString.lowercased()
            record.usageLimitResetAt = reset
            return record
        }
        func write(_ name: String, _ records: [TaskRecord]) throws -> URL {
            let directory = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(records).write(to: directory.appendingPathComponent("tasks.json"))
            return directory
        }

        let waiting = limitStop(reset: now.addingTimeInterval(3600), at: old.addingTimeInterval(-60))
        let fillers = (0..<1800).map { index in
            TaskRecord(kind: .conversation, title: "기록 \(index)", prompt: "기록", target: "Darvis", status: .completed, result: "답",
                       createdAt: old.addingTimeInterval(Double(index)), updatedAt: old.addingTimeInterval(Double(index)))
        }
        let archived = try TaskStore(directory: write("archive", [waiting] + fillers))
        let left = await archived.all()
        try require(left.count < 1801, "the load archived old chains (\(left.count) left)")
        try require(left.contains { $0.id == waiting.id }, "the archive keeps a task that waits to continue")

        var asking = TaskRecord(kind: .claude, title: "질문", prompt: "p", target: "Claude Code", status: .awaitingInput)
        asking.pendingInput = CodexInputRequest(questions: [.init(id: "go", header: "진행", question: "계속할까요?",
            options: [.init(label: "예", description: "")], allowsFreeText: false)], isBlocking: true)
        let done = TaskRecord(kind: .claude, title: "완료", prompt: "p", target: "Claude Code", status: .completed)
        let list = [asking, waiting, done]
        let history = TaskHistory(records: list, now: now)
        try require(history.ordered.first?.id == waiting.id && history.continuing.map(\.id) == [waiting.id],
                    "the history list shows the wait first: \(history.ordered.map(\.latest.title))")
        var continued = TaskRecord(kind: .claude, title: "이어서", prompt: "p", target: "Claude Code", status: .running)
        continued.parentTaskID = waiting.id
        let everything = list + [continued]
        let found = TaskHistory(records: [waiting], all: everything, now: now)
        try require(!AutoContinue.waits(waiting, in: everything) && found.continuing.isEmpty,
                    "a search hit whose continuation the search left out is not under 이어 하기: \(found.continuing.map(\.latest.title))")
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .current
        let sections = PhoneTaskList.sections(tasks: list, phone: nil, now: now, calendar: calendar)
        try require(sections.first?.group == .continuing && sections.first?.rows == [.task(waiting)],
                    "the phone sheet shows the wait first: \(sections.map(\.group))")

        let stuck = limitStop(reset: now.addingTimeInterval(-(AutoContinue.overdueAfter + AutoContinue.grace + 60)), at: old)
        let fresh = limitStop(reset: now.addingTimeInterval(3600), at: old)
        let store = try TaskStore(directory: write("overdue", [stuck, fresh]))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], claudeExecutable: nil,
                              approvalDirectory: root.appendingPathComponent("overdue-approvals"), keepGoing: false)
        let started = await host.autoContinuePass(now: now)
        let after = await store.all()
        let ended = try need(after.first { $0.id == stuck.id }, "stuck"), kept = try need(after.first { $0.id == fresh.id }, "fresh")
        try require(started.isEmpty && ended.autoContinueFailure == AutoContinue.overdueReason && !AutoContinue.waits(ended, in: after),
                    "an overdue wait ends with a refusal: \(String(describing: ended.autoContinueFailure))")
        try require(kept.autoContinueFailure == nil && AutoContinue.waits(kept, in: after), "a wait not yet overdue stays")
        try require(TaskHistory(records: after, now: now).continuing.map(\.id) == [fresh.id], "an ended wait leaves the top")
        print("PASS: the archive keeps a wait, waits list first on Mac and phone, an overdue wait ends with a refusal")
    }
}
