import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

private final class GateRecord: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TaskRecord
    init(_ value: TaskRecord) { self.value = value }
    var current: TaskRecord { lock.withLock { value } }
    func set(_ status: TaskStatus) { lock.withLock { value.status = status; if status == .completed { value.result = "끝" } } }
}

extension SelfTest {
    static func questionGateCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-gate-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let task = try await store.submit(.init(kind: .codex, prompt: "gate"))
        _ = try await store.update(task.id, generation: 0, status: .running, threadID: "thread", turnID: "turn")
        let q = CodexInputRequest(questions: [.init(id: "a", header: "기기", question: "기기는?", options: [], allowsFreeText: true),
                                             .init(id: "b", header: "폴더", question: "폴더는?", options: [], allowsFreeText: true)], isBlocking: true)
        try await store.awaitInput(task.id, generation: 0, input: q)
        let restarted = try TaskStore(directory: root)
        guard let after = await restarted.get(task.id) else { throw CheckError.failed("gate task") }
        try require(after.progress == TaskStore.restartQuestionLine("기기는? / 폴더는?"), "both open questions are kept after a restart")
        try require(TaskCard.showsProgressRow(after, showsWorkDetails: false), "the phone's simple card shows the question")
        let checked = try await restarted.recover(task.id, generation: after.generation, status: .unknown, note: "아직 확인 못 함")
        try require(checked.progress.contains("기기는? / 폴더는?"), "상태 확인 keeps the question under its note")

        let record = GateRecord(TaskRecord(kind: .codex, title: "r", prompt: "r", target: "Mac", status: .awaitingInput))
        let cancelled = Locked(false)
        let host = RoutineHost(submit: { _, _ in record.current }, cancel: { _ in cancelled.mutate { $0 = true } },
                               record: { _ in record.current }, changes: { AsyncStream { _ in } }, allowedProjects: { ["/tmp"] })
        let executor = RoutineExecutor(host: host, pollInterval: .milliseconds(20), timeout: .milliseconds(200), cancelWait: .milliseconds(50))
        let answer = Task { try await Task.sleep(for: .milliseconds(700)); record.set(.completed) }
        let result = await executor.run(Routine(title: "질문", schedule: .every(minutes: 15), action: .agent(prompt: "x", projectPath: "/tmp"), createdAt: Date()), onTask: { _ in })
        _ = try? await answer.value
        try require(!cancelled.value && result.text != RoutineExecutor.timeoutText, "a routine's clock stops while a question waits: \(result.text)")
        print("QUESTION_GATE_OK")
    }
}
