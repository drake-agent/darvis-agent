import Foundation
import DarvisCore

public protocol SessionConversationEngine: Actor {
    func turn(chain: UUID, prompt: String, history: [ConversationMessage], effort: String, voice: Bool,
              catchUp: ConversationCatchUp.Block, model: String?, onAccepted: (@Sendable () -> Void)?,
              onDelta: @escaping @Sendable (String) async -> Void) async throws -> String
    func contextTokens(chain: UUID) -> Int?
}

extension CodexConversationServer: SessionConversationEngine {}
extension ClaudeConversation: SessionConversationEngine {}
extension AntigravityConversation: SessionConversationEngine {}

extension SessionConversationEngine {
    public func turn(chain: UUID, prompt: String, history: [ConversationMessage], effort: String, voice: Bool,
                     model: String?, onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        try await turn(chain: chain, prompt: prompt, history: history, effort: effort, voice: voice,
                       catchUp: .empty, model: model, onAccepted: nil, onDelta: onDelta)
    }

    public nonisolated func session(effort: String, voice: Bool, answered: String,
                                    model: @escaping @Sendable (String) -> String?) -> GuestConversation.SessionEngine {
        { key, prompt, history, catchUp, accepted, onDelta in
            let text = try await self.turn(chain: key, prompt: prompt, history: history, effort: effort, voice: voice,
                                           catchUp: catchUp, model: model(prompt), onAccepted: accepted, onDelta: onDelta)
            ConversationAnswer.answered(answered)
            return text
        }
    }

    public nonisolated func session(effort: String, voice: Bool, answered: String, model: String?) -> GuestConversation.SessionEngine {
        session(effort: effort, voice: voice, answered: answered, model: { _ in model })
    }
}
