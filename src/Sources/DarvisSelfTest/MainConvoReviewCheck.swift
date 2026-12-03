import Foundation
import DarvisCore
import DarvisHost

func mainConvoReviewRows() async throws {
    let suite = "app.darvis.selftest.main-convo-review.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { throw CheckError.failed("defaults suite") }
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = MemoryAgentKeyStore()
    try store.save(try reviewUnwrap(APIKey("sk-proj-mock-review-" + String(repeating: "0", count: 16)), "ChatGPT mock key"), for: .chatGPT)
    defaults.set("gpt-4.1-mini", forKey: AgentConnectMode.modelKey(.chatGPT))
    let transport = ReviewTransport()
    let sessions = ReviewSessions()
    func keyEngine(_ provider: AgentProvider) -> APIKeyConversation {
        APIKeyConversation(provider: provider, store: store, transport: transport, defaults: defaults)
    }
    func route(_ engine: ConversationEngine, _ prompt: String, history: [ConversationMessage], chain: UUID? = nil, turnID: UUID? = nil,
               ledger: ConversationChainLedger = ConversationChainLedger()) async throws -> String {
        try await MainConversationRoute.turn(engine: engine, prompt: prompt, history: history, chain: chain, turnID: turnID, ledger: ledger,
                                             keyEngine: keyEngine) { choice in
            sessions.record(choice)
            return "\(choice.rawValue) 세션 답"
        }
    }

    let choices = ConversationModelChoice(defaults: defaults)
    let root = UUID()
    let shortcut = LocalConversation(responder: { _, _, _, _ in sessions.record(.gpt); return "모델 답" },
                                     fastIntents: FastIntentRunner(execute: { _, _ in .done("다음 곡으로 넘겼어요.") }),
                                     begin: { chain in
                                         _ = choices.resolution(chain: chain, firstTurn: ConversationTurn.id == chain, settings: .gpt,
                                                                requested: ConversationTurn.startEngine)
                                     })
    let shortcutAnswer = try await ConversationTurn.$id.withValue(root) {
        try await shortcut.reply(to: "다음 곡", context: [], chain: root)
    }
    try require(shortcutAnswer == "다음 곡으로 넘겼어요." && sessions.calls.isEmpty && choices.stored(root) == .gpt,
                "review F1: a fast-intent first turn with no pick binds the Settings engine to its conversation")
    let followUp = UUID()
    try require(choices.resolution(chain: root, firstTurn: followUp == root, settings: .claude, requested: nil).engine == .gpt
                && choices.resolution(chain: UUID(), firstTurn: true, settings: .local, requested: nil).engine == .local,
                "review F1: the follow-up keeps GPT after Settings changes; an unrelated new conversation follows Settings")

    let picked = ConversationModelChoice.sessionOrder(choice: .gpt, perConversation: true, settingsOrder: [.claude, .gpt], settingsStored: false)
    let legacy = ConversationModelChoice.sessionOrder(choice: .claude, perConversation: false, settingsOrder: [.claude, .gpt], settingsStored: false)
    let guestLedger = ConversationChainLedger()
    let guestChain = UUID()
    guestLedger.answeredWithoutSession(chain: guestChain, engine: .claude, turnID: UUID())
    try require(picked.order == [.gpt, .claude] && picked.explicit && legacy.order == [.claude, .gpt] && !legacy.explicit
                && guestLedger.order(chain: guestChain, preferred: picked.order, explicitChoice: picked.explicit).first == .gpt
                && guestLedger.order(chain: guestChain, preferred: [.gpt, .claude], explicitChoice: legacy.explicit).first == .claude,
                "review F2: a per-conversation GPT choice leads even after Claude started the chain; older conversations keep the automatic rule")
    let perConversation = choices.resolution(chain: root, firstTurn: false, settings: .claude, requested: nil)
    let olderConversation = choices.resolution(chain: UUID(), firstTurn: false, settings: .claude, requested: nil)
    try require(perConversation.engine == .gpt && perConversation.perConversation
                && olderConversation.engine == .claude && !olderConversation.perConversation,
                "review F2: a stored choice is per-conversation; an older conversation follows Settings")

    let ledger = ConversationChainLedger()
    let chain = UUID(), turn1 = UUID(), turn2 = UUID()
    let first = ledger.begin(chain: chain, engine: .claude, history: [])
    ledger.finished(chain: chain, engine: .claude, request: first, turnID: turn1)
    let afterClaude: [ConversationMessage] = [.init(role: .user, text: "첫 질문"), .init(id: turn1, role: .assistant, text: "Claude 답")]
    let keyAnswer = try await route(.chatGPTKey, "ChatGPT 질문", history: afterClaude, chain: chain, turnID: turn2, ledger: ledger)
    let afterKey = afterClaude + [.init(role: .user, text: "ChatGPT 질문"), .init(id: turn2, role: .assistant, text: keyAnswer)]
    let back = ledger.begin(chain: chain, engine: .claude, history: afterKey)
    try require(back.catchUp.messages.map(\.text) == ["ChatGPT 질문", keyAnswer] && back.catchUp.omitted == 0,
                "review F3: back on Claude, its session catches up on the ChatGPT turn it never saw")
    try require(ledger.order(chain: chain, preferred: [.gpt, .claude], explicitChoice: false).first == .claude,
                "review F3: a key answer never becomes the chain's automatic first engine")

    let fakeSecret = "sk-" + String(repeating: "A", count: 24)
    try require(ConversationPrompting.containsCredentials(fakeSecret), "review F4: the made-up credential matches the existing detector")
    let sentBefore = transport.sent.count
    for (prompt, history) in [("이거 써 줘 \(fakeSecret)", [ConversationMessage]()),
                              ("다시 알려 줘", [.init(role: .user, text: "키는 \(fakeSecret)"), .init(role: .assistant, text: "알겠어요")])] {
        do {
            _ = try await route(.chatGPTKey, prompt, history: history)
            throw CheckError.failed("review F4: a credential-bearing turn must be refused")
        } catch let error as DarvisError {
            try require(error.localizedDescription == APIKeyConversation.credentialRefusal, "review F4: the existing refusal text")
        }
    }
    try require(transport.sent.count == sentBefore && sessions.calls.isEmpty,
                "review F4: credential in prompt or history: zero requests, no stand-in engine")

    let long = String(repeating: "가", count: 5_000)
    transport.reply = long
    let outer = LocalConversation(responder: { prompt, context, chain, _ in
        try await route(.chatGPTKey, prompt, history: context, chain: chain)
    })
    let shown = try await outer.reply(to: "긴 답 써 줘", context: [])
    let screen = try await outer.reply(to: "화면 보고 길게 답해 줘", context: [])
    transport.reply = nil
    try require(shown.utf8.count <= LocalConversation.maximumResultBytes && shown.count >= 3_900 && shown.allSatisfy { $0 == "가" },
                "review F5: a 15,000-byte Korean reply is cut at whole characters within 12,000 bytes and shown")
    try require(screen.utf8.count <= LocalConversation.maximumResultBytes && screen.hasSuffix(APIKeyConversation.noToolsNote),
                "review F5: with the no-tools note the answer still fits and keeps the note")
    try await mainConvoReview2Rows()
}

private func reviewUnwrap<T>(_ value: T?, _ label: String) throws -> T {
    guard let value else { throw CheckError.failed(label) }
    return value
}

private final class ReviewTransport: AgentPingTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private var custom: String?
    private let mock = MockPingTransport(delay: .zero)
    var sent: [URLRequest] { lock.withLock { requests } }
    var reply: String? {
        get { lock.withLock { custom } }
        set { lock.withLock { custom = newValue } }
    }
    func exchange(_ request: URLRequest) async -> (AgentPingResponse, Data) {
        lock.withLock { requests.append(request) }
        if let reply, request.httpMethod == "POST" { return (.http(200, retryAfter: nil), AgentChat.mockBody(.chatGPT, reply: reply)) }
        return await mock.exchange(request)
    }
}

private final class ReviewSessions: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ModelPreferences.Conversation] = []
    var calls: [ModelPreferences.Conversation] { lock.withLock { recorded } }
    func record(_ choice: ModelPreferences.Conversation) { lock.withLock { recorded.append(choice) } }
}
