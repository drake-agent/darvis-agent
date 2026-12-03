import Foundation
import FoundationModels
import DarvisCore
import DarvisHost

extension SelfTest {
    static func conversationContextCheck() async throws {
        setbuf(stdout, nil)
        let short: [ConversationMessage] = (1...8).flatMap { index in
            [.init(role: .user, text: "메모 \(index)"), .init(role: .assistant, text: "기억했어요 \(index)")]
        }
        let retained = try await LocalConversation.preparedContext(for: "첫 메모가 뭐였지?", context: short)
        try require(retained == short, "eight short turns fit without a three-turn cutoff")
        let contextSize = SystemLanguageModel.default.contextSize
        let long: [ConversationMessage] = (1...max(24, contextSize / 64)).flatMap { index in
            [.init(role: .user, text: "\(index): " + String(repeating: "This is a complete sentence. ", count: 12)),
             .init(role: .assistant, text: "\(index): " + String(repeating: "이전 답변은 온전한 문장입니다. ", count: 12))]
        }
        let bounded = try await LocalConversation.preparedContext(for: "직전 답변을 간단히 설명해 줘", context: long)
        try require(!bounded.isEmpty && bounded.count < long.count && bounded.count.isMultiple(of: 2), "token budget trims only whole oldest turns")
        try require(Array(long.suffix(bounded.count)) == bounded, "recent messages preserve every source character")
        do {
            _ = try await LocalConversation.preparedContext(for: "계속해 줘", context: [
                .init(role: .user, text: "긴 답변"),
                .init(role: .assistant, text: String(repeating: "기록을 잘라서 다른 뜻으로 만들면 안 됩니다. ", count: max(500, contextSize)))
            ])
            throw CheckError.failed("oversized last turn was silently discarded")
        } catch let error as DarvisError {
            try require(error.localizedDescription.contains("이전 대화 길이 한도 초과"), "oversized last turn asks for a smaller excerpt")
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-context-check-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(directory: directory)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
        let prompts = [
            "부산으로 고양이 한 마리와 여행 갈 거야. 알겠다고만 답해.",
            "준비물은 우산이야. 알겠다고만 답해.",
            "출발은 토요일이야. 알겠다고만 답해.",
            "교통수단은 기차야. 알겠다고만 답해.",
            "짐은 가방 한 개야. 알겠다고만 답해.",
            "내가 처음 말한 여행지와 동행 동물을 다시 알려줘."
        ]
        var previous: TaskRecord?
        for (index, prompt) in prompts.enumerated() {
            let task: TaskRecord
            if let previous { task = try await host.followUp(previous.id, text: prompt, requestID: UUID()) }
            else { task = try await host.submit(.init(kind: .conversation, prompt: prompt, target: "Darvis")) }
            let finished = try await conversationResult(store, host: host, id: task.id, attempts: 6_000)
            try require(finished.status == .completed, "real conversation turn \(index + 1): \(finished.error ?? "completed")")
            previous = finished
        }
        let answer = previous?.result ?? ""
        print("LONG_CONTEXT_REPLY \(answer)")
        try require(answer.contains("부산") && answer.contains("고양이"), "sixth turn recalls the first turn through the real host and model")
        print("DARVIS_CONVERSATION_CONTEXT_OK")
    }
}
