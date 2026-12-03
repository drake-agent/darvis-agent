import Foundation
import DarvisCore

public struct APIKeyConversation: @unchecked Sendable {
    public let provider: AgentProvider
    private let store: AgentKeyStore
    private let transport: AgentPingTransport
    private let defaults: UserDefaults
    private let pause: @Sendable (TurnPoint) async -> Void
    private let ticket: TestChatTicket?

    public enum TurnPoint: Sendable, Equatable {
        case beforeModelSave
        case beforeChatSend
    }

    public static let replyLimit = 20_000

    public init(provider: AgentProvider, store: AgentKeyStore, transport: AgentPingTransport, defaults: UserDefaults = .standard,
                ticket: TestChatTicket? = nil, pause: @escaping @Sendable (TurnPoint) async -> Void = { _ in }) {
        precondition(provider != .claude, "Claude answers through Claude Code, never an API key")
        self.provider = provider
        self.store = store
        self.transport = transport
        self.defaults = defaults
        self.ticket = ticket
        self.pause = pause
    }

    public static let noToolsNote = "이 모델은 화면·앱 조작 도구를 쓰지 않아요."
    public static let noToolsNoteEnglish = "This model can't use Darvis tools."

    public static func system(_ provider: AgentProvider, now: Date = Date()) -> String {
        let day = now.formatted(.iso8601.year().month().day())
        return "You are Darvis, a Mac voice assistant, answering through \(provider.title). Today is \(day). "
            + "Reply in the user's language, short and easy to read aloud: the answer first, no markdown tables. "
            + "You have no tools in this conversation: you cannot see the screen, open or control apps, browse, or remember things. "
            + "When asked for that, say so in one sentence and answer what you can."
    }

    public func turn(prompt: String, history: [ConversationMessage]) async throws -> String {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw DarvisError.invalidRequest }
        guard !SecretText.containsCredentials(([text] + history.map(\.text)).joined(separator: "\n")) else {
            throw DarvisError.unsupported(Self.credentialRefusal)
        }
        let key: APIKey
        do {
            guard let saved = try store.read(provider) else { throw fail(.empty) }
            key = saved
        } catch let error as AgentConnectError { throw fail(error) }
        let modelKey = AgentConnectMode.modelKey(provider)
        var chosen = defaults.string(forKey: modelKey).flatMap { AgentChat.isChatModel(provider, $0) ? $0 : nil }
        if chosen == nil {
            defaults.removeObject(forKey: modelKey)
            let (response, data) = await transport.exchange(provider.pingRequest(key: key))
            guard (try? store.read(provider)) == key else { throw fail(.badKey) }
            if case .failure(let error) = AgentConnectionResult.map(response) { throw fail(error) }
            chosen = AgentChat.pickModel(provider, fromList: data)
            await pause(.beforeModelSave)
            if let chosen {
                if let ticket {
                    guard ticket.whileOpen({ defaults.set(chosen, forKey: modelKey) }) else { throw fail(.badKey) }
                } else {
                    defaults.set(chosen, forKey: modelKey)
                }
            }
        }
        guard let model = chosen else { throw fail(.noModel) }
        try Task.checkCancellation()
        let messages = Self.trimmed(history).map { (role: $0.role == .assistant ? "assistant" : "user", content: $0.text) }
            + [(role: "user", content: text)]
        let request = AgentChat.request(provider, key: key, model: model, system: Self.system(provider), messages: messages)
        await pause(.beforeChatSend)
        let response: AgentPingResponse, data: Data
        if let ticket {
            guard let answer = await transport.exchange(request, admittedBy: ticket) else { throw fail(.badKey) }
            (response, data) = answer
        } else {
            (response, data) = await transport.exchange(request)
        }
        try Task.checkCancellation()
        if case .failure(let error) = AgentConnectionResult.map(response) { throw fail(error) }
        guard let reply = AgentChat.reply(provider, from: data, limit: Self.replyLimit) else { throw fail(.unreadableReply) }
        let note = ConversationPrompting.actsOnScreen(text) || !ConversationTurn.attachments.isEmpty
            ? "\n\n" + (ReplyLanguage.isEnglish(text) ? Self.noToolsNoteEnglish : Self.noToolsNote) : ""
        let kept = Self.prefix(reply, bytes: LocalConversation.maximumResultBytes - note.utf8.count)
        return kept.trimmingCharacters(in: .whitespacesAndNewlines) + note
    }

    public static let credentialRefusal = "인증키나 비밀번호로 보이는 내용이 있어 외부 모델로 보내지 않았어요. 해당 부분을 지우고 다시 보내 주세요."

    static func prefix(_ text: String, bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var used = 0
        var end = text.startIndex
        for index in text.indices {
            let size = text[index].utf8.count
            guard used + size <= bytes else { break }
            used += size
            end = text.index(after: index)
        }
        return String(text[..<end])
    }

    static func trimmed(_ history: [ConversationMessage]) -> [ConversationMessage] {
        var kept: [ConversationMessage] = []
        var bytes = 0
        for message in history.reversed() {
            guard kept.count < LocalConversation.maximumContextTurns * 2 else { break }
            bytes += message.text.utf8.count
            guard bytes <= LocalConversation.maximumContextBytes else { break }
            kept.append(message)
        }
        return kept.reversed()
    }

    private func fail(_ reason: AgentConnectError) -> APIKeyConversationError {
        APIKeyConversationError(provider: provider, reason: reason)
    }
}

public struct APIKeyConversationError: LocalizedError, Equatable, Sendable {
    public let provider: AgentProvider
    public let reason: AgentConnectError
    public init(provider: AgentProvider, reason: AgentConnectError) { self.provider = provider; self.reason = reason }

    public var actionTitle: String { "에이전트 연결 열기" }

    public var errorDescription: String? {
        ConversationEngine.keyFailurePrefix(provider) + reason.title + " " + reason.advice(for: provider)
    }
}

public enum MainConversationRoute {
    public static func engine(choices: ConversationModelChoice, chain: UUID, context: [ConversationMessage],
                              settings: ModelPreferences.Conversation) -> (engine: ConversationEngine, perConversation: Bool) {
        let firstTurn = ConversationTurn.id.map { $0 == chain } ?? context.isEmpty
        let resolved = choices.resolution(chain: chain, firstTurn: firstTurn, settings: settings, requested: ConversationTurn.startEngine)
        guard let named = ConversationTurn.turnEngine else { return resolved }
        return (named, true)
    }

    public static func turn(engine: ConversationEngine, prompt: String, history: [ConversationMessage],
                            chain: UUID? = nil, turnID: UUID? = ConversationTurn.id, ledger: ConversationChainLedger = .shared,
                            keyEngine: (AgentProvider) -> APIKeyConversation,
                            session: @Sendable (ModelPreferences.Conversation) async throws -> String) async throws -> String {
        if let provider = engine.agentProvider {
            ConversationAnswer.requested(engine.answerModel)
            let text = try await keyEngine(provider).turn(prompt: prompt, history: history)
            ConversationAnswer.answered(engine.answerModel)
            if let chain, let turnID { ledger.answeredOutsideSessions(chain: chain, turnID: turnID) }
            return text
        }
        guard let choice = engine.settingsChoice else { throw DarvisError.invalidRequest }
        return try await session(choice)
    }
}
