import Foundation
import DarvisCore

public enum AlexConversation {
    public static let codexMissing = "대화에 필요한 Codex 앱을 찾지 못했어요. Codex 설치와 로그인을 확인해 주세요."
    public static let studioFailed = "로컬 모델이 답하지 못했어요. 설정 → 모델 → 로컬 모델에서 서버 상태를 확인해 주세요."
    public static let claudeMissing = "대화에 필요한 Claude Code를 찾지 못했어요. Claude Code 설치와 로그인을 확인해 주세요."
    public static let antigravityMissing = "대화에 필요한 Antigravity(agy)를 찾지 못했어요. agy 설치와 Google 로그인을 확인해 주세요."

    public static func missing(_ choice: ModelPreferences.Conversation) -> String {
        switch choice {
        case .claude: claudeMissing
        case .gpt: codexMissing
        case .antigravity: antigravityMissing
        case .local: studioFailed
        }
    }

    public static func turn(chain: UUID, turnID: UUID = ConversationTurn.id ?? UUID(), prompt: String, history: [ConversationMessage],
                            choice: ModelPreferences.Conversation,
                            gpt: GuestConversation.SessionEngine?, claude: GuestConversation.SessionEngine?,
                            antigravity: GuestConversation.SessionEngine? = nil, ds4: DS4Conversation,
                            ledger: ConversationChainLedger = .shared, named: Bool = false,
                            onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        let answeredBySession = AnsweredFlag()
        @Sendable func session(_ engine: GuestConversation.SessionEngine, _ name: ModelPreferences.Conversation, _ prompt: String,
                               _ history: [ConversationMessage], _ onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
            let text = try await ledger.run(engine, name, chain: chain, turnID: turnID, prompt: prompt, history: history, onDelta: onDelta)
            await answeredBySession.set()
            return text
        }
        let gptEngine: DS4Conversation.Fallback = { prompt, history, onDelta in
            guard let gpt else { throw DarvisError.unsupported(codexMissing) }
            return try await session(gpt, .gpt, prompt, history, onDelta)
        }
        func countDS4IfItAnswered(_ text: String) async -> String {
            if await !answeredBySession.value { ledger.answeredWithoutSession(chain: chain, engine: .local, turnID: turnID) }
            return text
        }
        if named {
            switch choice {
            case .gpt: return try await gptEngine(prompt, history, onDelta)
            case .claude:
                guard let claude else { throw DarvisError.unsupported(claudeMissing) }
                return try await session(claude, .claude, prompt, history, onDelta)
            case .antigravity:
                guard let antigravity else { throw DarvisError.unsupported(antigravityMissing) }
                return try await session(antigravity, .antigravity, prompt, history, onDelta)
            case .local: throw DarvisError.invalidRequest
            }
        }
        switch choice {
        case .gpt:
            return await countDS4IfItAnswered(try await ds4.lunaFirst(prompt: prompt, history: history, onDelta: onDelta, luna: gptEngine))
        case .local:
            return await countDS4IfItAnswered(try await ds4.turn(prompt: prompt, history: history, onDelta: onDelta) { prompt, history, onDelta in
                guard gpt != nil else { throw DarvisError.unsupported(studioFailed) }
                return try await gptEngine(prompt, history, onDelta)
            })
        case .claude:
            guard let claude else { return try await gptEngine(prompt, history, onDelta) }
            return try await ConversationFallback.primaryFirst(onDelta: onDelta) { onDelta in
                try await session(claude, .claude, prompt, history, onDelta)
            } fallback: { onDelta in
                try await gptEngine(prompt, history, onDelta)
            }
        case .antigravity:
            guard let antigravity else { throw DarvisError.unsupported(antigravityMissing) }
            return try await session(antigravity, .antigravity, prompt, history, onDelta)
        }
    }
}

private actor AnsweredFlag {
    private(set) var value = false
    func set() { value = true }
}
