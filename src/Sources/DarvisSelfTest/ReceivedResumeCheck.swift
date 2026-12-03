import Foundation
import DarvisCore
import DarvisHost

private actor ResumeHeard {
    private(set) var prompts: [String] = []
    func reply(_ prompt: String) -> String { prompts.append(prompt); return "네" }
}

extension SelfTest {
    static func receivedResumeCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-resume-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let before = try TaskStore(directory: root)
        func plain(_ words: String) -> TaskRequest {
            var request = TaskRequest(kind: .conversation, prompt: words, target: "Darvis")
            request.resumable = true
            return request
        }
        let fresh = try await before.submit(plain("받고 못 한 말"))
        let old = try await before.submit(plain("오래된 말"))
        let started = try await before.submit(plain("시작한 말"))
        let routine = try await before.submit(TaskRequest(kind: .conversation, prompt: "루틴이 시킨 말", target: "Darvis"))
        _ = try await before.update(started.id, generation: started.generation, status: .running, progress: "작성 중")
        let app = try await before.submit(TaskRequest(kind: .calculate, prompt: "1+1", target: "Darvis 계산"))
        let file = root.appendingPathComponent("tasks.json")
        var records = try JSONDecoder().decode([TaskRecord].self, from: Data(contentsOf: file))
        if let index = records.firstIndex(where: { $0.id == old.id }) { records[index].createdAt = Date().addingTimeInterval(-2 * 60 * 60) }
        try JSONEncoder().encode(records).write(to: file)

        let after = try TaskStore(directory: root)
        try require(await after.get(fresh.id)?.status == .queued, "a recent received turn stays queued across a restart")
        for (id, label) in [(old.id, "an old turn"), (started.id, "a started turn"), (app.id, "another kind"),
                            (routine.id, "a turn the host did not mark plain (routine, engine, bot)")] {
            try require(await after.get(id)?.status == .unknown, "\(label) becomes unknown, not run again")
        }
        let heard = ResumeHeard()
        let host = HostClient(store: after, codexExecutable: nil, allowedProjects: [],
                              conversation: .init { prompt, _, _, _ in await heard.reply(prompt) }, approvalDirectory: root)
        await host.resumeReceived()
        await host.resumeReceived()
        for _ in 0..<300 where await after.get(fresh.id)?.status.isTerminal != true { try await Task.sleep(for: .milliseconds(10)) }
        try require(await after.get(fresh.id)?.status == .completed, "the received turn is answered after the restart")
        try require(await heard.prompts == ["받고 못 한 말"], "only that turn runs, once: \(await heard.prompts)")
        var claimed = TaskRequest(kind: .conversation, prompt: "직접 한 말", target: "Darvis")
        claimed.resumable = true
        let byPerson = try await host.submit(TaskRequest(kind: .conversation, prompt: "직접 한 말", target: "Darvis"), standingRules: true)
        let byRoutine = try await host.submit(claimed, standingRules: false)
        var engine = TaskRequest(kind: .conversation, prompt: "다른 엔진", target: "Darvis")
        engine.conversationEngine = ConversationEngine.allCases.first?.rawValue
        let byEngine = try await host.submit(engine, standingRules: true)
        try require(byPerson.resumable == true && byRoutine.resumable == nil && byEngine.resumable == nil,
                    "the host marks a plain turn only (not a routine's, not one with a chosen engine), whatever the client sent")
        print("RECEIVED_RESUME_OK")
    }
}
