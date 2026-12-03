import Foundation
import DarvisCore

func workReceiptWriteCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-receipt-write-" + UUID().uuidString)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }
    let receipt = WorkReceipt.read(paths: ["a.swift"], preRun: [], added: 3, removed: 1, whole: true)
    let steps = [AgentStep(kind: .run, tool: "shell", detail: "swift build", startedAt: Date(timeIntervalSince1970: 1_800_000_000), state: .done)]

    let store = try TaskStore(directory: root)
    let build = try await store.submit(TaskRequest(kind: .codex, prompt: "버튼 고쳐", target: "codex", projectPath: "/tmp/project"))
    try require(WorkReceipt.qualifies(build), "fixture: a 만들기 Codex task gets a receipt")
    _ = try await store.finishExecution(build.id, generation: build.generation, status: .completed, result: "고쳤어요",
                                        receipt: (receipt, steps))
    let reread = try TaskStore(directory: root)
    let stored = await reread.get(build.id)
    try require(stored?.status == .completed && stored?.workReceipt == receipt && stored?.stepLog == steps,
                "RW1 the finished status, the receipt and the step log are on disk from one write")

    var chatRequest = TaskRequest(kind: .codex, prompt: "질문", target: "codex")
    chatRequest.agentMode = AgentMode.review.rawValue
    let chat = try await store.submit(chatRequest)
    let finishedChat = try await store.finishExecution(chat.id, generation: chat.generation, status: .completed, result: "답", receipt: (receipt, steps))
    try require(finishedChat.workReceipt == nil && finishedChat.status == .completed, "RW2 a task that gets no receipt finishes without one")

    let pending = try await store.submit(TaskRequest(kind: .codex, prompt: "다른 버튼", target: "codex", projectPath: "/tmp/project"))
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
    var refused = false
    do { _ = try await store.finishExecution(pending.id, generation: pending.generation, status: .completed, result: "끝", receipt: (receipt, steps)) }
    catch { refused = true }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    let live = await store.get(pending.id)
    let onDisk = try JSONDecoder().decode([TaskRecord].self, from: Data(contentsOf: root.appendingPathComponent("tasks.json")))
        .first { $0.id == pending.id }
    try require(refused && live?.status.isTerminal == false && live?.workReceipt == nil
                && onDisk?.status.isTerminal == false && onDisk?.workReceipt == nil,
                "RW3 a refused write leaves the task unfinished and without a receipt, in memory and on disk")
    print("WORK_RECEIPT_WRITE_OK")
}
