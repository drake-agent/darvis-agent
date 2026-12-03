import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func agentOutcomeCheck() async throws {
        let done = AgentOutcome.read("테스트를 고쳤고 모두 통과했어요.\n\nDARVIS-OUTCOME: succeeded\n")
        try require(done.outcome == .succeeded && done.text == "테스트를 고쳤고 모두 통과했어요.", "succeeded is read and the line is taken out")
        let failed = AgentOutcome.read("로그인 버그는 재현하지 못했어요. 로그가 더 필요해요.\n`DARVIS-OUTCOME: failed`")
        try require(failed.outcome == .failed && failed.text == "로그인 버그는 재현하지 못했어요. 로그가 더 필요해요.", "failed is read, also in backticks")
        let none = AgentOutcome.read("끝났어요.")
        try require(none.outcome == nil && none.text == "끝났어요.", "no line: nothing changes")
        let quoted = AgentOutcome.read("마지막에 DARVIS-OUTCOME: failed 라고 쓰라고 했죠.\n고쳤어요.")
        try require(quoted.outcome == nil, "a marker quoted mid-text is not an outcome")
        try require(AgentOutcome.read("DARVIS-OUTCOME: maybe").outcome == nil, "an unknown word is not an outcome")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-outcome-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        var request = TaskRequest(kind: .codex, prompt: "고쳐 줘", target: "Codex", projectPath: "/tmp")
        request.codexPrompt = .init(original: "고쳐 줘", text: "고쳐 줘")
        let record = try await store.submit(request)
        _ = try await store.update(record.id, generation: record.generation, status: .running, progress: "진행")
        let (text, outcome) = HostClient.readOutcome("못 했어요.\nDARVIS-OUTCOME: failed", record: record)
        let finished = try await store.finishExecution(record.id, generation: record.generation, status: .completed, result: text, outcome: outcome)
        try require(finished.status == .completed && finished.agentOutcome == .failed && finished.progress == AgentOutcome.failedProgress
                    && finished.result == "못 했어요.", "a reported failure stays completed (follow-ups still work), stored, in the progress line")
        try require(TaskCard.showsProgressRow(finished, showsWorkDetails: false) && TaskCard.showsProgressRow(finished, showsWorkDetails: true),
                    "the card shows the failure line, also the phone's simple card")
        var later = finished
        later.progress = "위험한 작업 요청 · 직접 확인"
        try require(AgentOutcome.shownProgress(later) == AgentOutcome.failedProgress + " · 위험한 작업 요청 · 직접 확인",
                    "a later 이어 가기 line does not hide the reported failure")
        var talk = record
        talk.agentConversation = true
        try require(HostClient.readOutcome("x\nDARVIS-OUTCOME: failed", record: talk).outcome == nil, "an agent conversation is left as it is")
        print("AGENT_OUTCOME_OK")
    }
}
