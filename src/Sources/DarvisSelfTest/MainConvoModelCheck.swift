import Foundation
import DarvisCore
import DarvisHost

func mainConvoModelCheck() async throws {
    try require(ClaudeConversation.environment(["ANTHROPIC_API_KEY": "mock-not-a-key", "ANTHROPIC_AUTH_TOKEN": "mock-not-a-token", "PATH": "/bin"]) == ["PATH": "/bin"],
                "Claude: ANTHROPIC_API_KEY / ANTHROPIC_AUTH_TOKEN are dropped from Claude Code's environment")
    try await mainConvoModelRows()
    try await mainConvoReviewRows()
    print("DARVIS_MAIN_CONVO_MODEL_OK")
}

private func mainConvoModelRows() async throws {
    let suite = "app.darvis.selftest.main-convo-model.\(UUID().uuidString)"
    guard let defaults = ScratchDefaults.suite(suite) else { throw CheckError.failed("defaults suite") }
    defer { ScratchDefaults.discard(suite) }
    let chatGPTSecret = "sk-proj-mock-chatgpt-" + String(repeating: "0", count: 16)
    let grokSecret = "xai-mock-grok-" + String(repeating: "1", count: 16)
    let store = MemoryAgentKeyStore()
    try store.save(try mainConvoUnwrap(APIKey(chatGPTSecret), "ChatGPT mock key"), for: .chatGPT)
    try store.save(try mainConvoUnwrap(APIKey(grokSecret), "Grok mock key"), for: .grok)
    defaults.set("gpt-4.1-mini", forKey: AgentConnectMode.modelKey(.chatGPT))
    defaults.set("grok-chat", forKey: AgentConnectMode.modelKey(.grok))
    let transport = RecordingTransport()
    let sessions = SessionRecorder()
    func keyEngine(_ provider: AgentProvider) -> APIKeyConversation {
        APIKeyConversation(provider: provider, store: store, transport: transport, defaults: defaults)
    }
    let history: [ConversationMessage] = [.init(role: .user, text: "이전 질문 하나"), .init(role: .assistant, text: "이전 답 하나")]
    @discardableResult
    func turn(_ engine: ConversationEngine, _ prompt: String, history: [ConversationMessage] = history,
              keys: @escaping (AgentProvider) -> APIKeyConversation = keyEngine) async throws -> (String, AnswerSource?) {
        let answer = ConversationAnswer()
        let text = try await ConversationAnswer.$current.withValue(answer) {
            try await MainConversationRoute.turn(engine: engine, prompt: prompt, history: history, keyEngine: keys) { choice in
                sessions.record(choice)
                ConversationAnswer.requested(choice.rawValue)
                ConversationAnswer.answered(choice.rawValue)
                return "\(choice.rawValue) 세션 답"
            }
        }
        return (text, answer.source)
    }

    try require(ConversationEngine.allCases.map(\.rawValue) == ["gpt", "claude", "antigravity", "local", "chatgpt-key", "grok-key"]
                && ModelPreferences.Conversation.allCases.allSatisfy { ConversationEngine($0).rawValue == $0.rawValue
                    && ConversationEngine($0).settingsChoice == $0 },
                "engines: gpt/claude/antigravity/local keep the Settings raw values; chatgpt-key and grok-key are added")
    try require(ConversationEngine.chatGPTKey.agentProvider == .chatGPT && ConversationEngine.grokKey.agentProvider == .grok
                && ConversationEngine.claude.agentProvider == nil && ConversationEngine.gpt.agentProvider == nil
                && ConversationEngine.antigravity.agentProvider == nil && ConversationEngine.local.agentProvider == nil
                && ConversationEngine.chatGPTKey.settingsChoice == nil && ConversationEngine.grokKey.settingsChoice == nil,
                "only ChatGPT and Grok map to an API-key provider; Claude and Antigravity never do")

    let (agyText, agySource) = try await turn(.antigravity, "Antigravity로 답해 줘")
    try require(agyText == "antigravity 세션 답" && sessions.calls == [.antigravity] && transport.sent.isEmpty
                && agySource == AnswerSource(model: "antigravity", requested: "antigravity"),
                "Antigravity turn: official CLI session answers, zero API requests")

    let (claudeText, claudeSource) = try await turn(.claude, "Claude로 답해 줘")
    try require(claudeText == "claude 세션 답" && sessions.calls == [.antigravity, .claude] && transport.sent.isEmpty
                && claudeSource == AnswerSource(model: "claude", requested: "claude"),
                "Claude turn: the Claude Code subscription session answers, zero API requests")

    let choices = ConversationModelChoice(defaults: defaults)
    func engine(_ chain: UUID, first: Bool, settings: ModelPreferences.Conversation, requested: ConversationEngine? = nil) -> ConversationEngine {
        choices.resolution(chain: chain, firstTurn: first, settings: settings, requested: requested).engine
    }
    let fresh = UUID()
    try require(choices.pendingForRequest == nil && choices.shown(chain: nil, settings: .gpt) == .gpt
                && engine(fresh, first: true, settings: .gpt, requested: choices.pendingForRequest) == .gpt && choices.stored(fresh) == .gpt
                && engine(fresh, first: false, settings: .claude) == .gpt,
                "a brand-new conversation with no pick shows and starts on the Settings choice (GPT) and keeps it after Settings changes")
    let settingsClaude = UUID()
    try require(choices.shown(chain: nil, settings: .claude) == .claude
                && engine(settingsClaude, first: true, settings: .claude) == .claude && choices.stored(settingsClaude) == .claude,
                "with Settings Claude and no pick, a new conversation starts on Claude")
    let explicitClaude = UUID()
    choices.choosePending(.claude)
    let sentClaude = choices.pendingForRequest
    try require(sentClaude == .claude && choices.shown(chain: nil, settings: .gpt) == .claude
                && engine(explicitClaude, first: true, settings: .gpt, requested: sentClaude) == .claude,
                "an explicit Claude pick with Settings GPT is sent with the first request and wins")
    choices.adoptPending(sent: sentClaude, root: explicitClaude)
    try require(choices.pendingForRequest == nil && choices.stored(explicitClaude) == .claude,
                "after the explicit Claude pick binds, the composer has no pick left")
    let pendingRoot = UUID()
    choices.choosePending(.grokKey)
    try require(choices.pendingForRequest == .grokKey && choices.stored(pendingRoot) == nil, "a choice in an empty new conversation is held as pending")
    let sentGrok = choices.pendingForRequest
    try require(engine(pendingRoot, first: true, settings: .gpt, requested: sentGrok) == .grokKey && choices.stored(pendingRoot) == .grokKey,
                "the pending choice binds to the first turn's root")
    choices.adoptPending(sent: sentGrok, root: pendingRoot)
    let afterPick = UUID()
    try require(choices.pendingForRequest == nil && engine(afterPick, first: true, settings: .gpt) == .gpt && choices.stored(pendingRoot) == .grokKey,
                "the next new conversation follows Settings again")
    let legacy = UUID()
    try require(engine(legacy, first: false, settings: .local) == .local && choices.stored(legacy) == nil
                && engine(legacy, first: false, settings: .gpt) == .gpt,
                "a conversation from before (no stored choice) follows Settings → 대화 모델, and nothing is stored for it")
    let conversationA = UUID(), conversationB = UUID()
    choices.choose(.chatGPTKey, for: conversationA)
    choices.choose(.claude, for: conversationB)
    try require(engine(conversationA, first: false, settings: .gpt) == .chatGPTKey
                && engine(conversationB, first: false, settings: .gpt) == .claude
                && defaults.string(forKey: ModelPreferences.conversationKey) == nil,
                "A = ChatGPT and B = Claude are independent; the Settings default is not touched")
    let sentBeforeA = transport.sent.count
    let (aText, aSource) = try await turn(engine(conversationA, first: false, settings: .gpt), "A의 질문")
    try require(!aText.isEmpty && transport.sent.count == sentBeforeA + 1 && transport.sent.last?.url?.host == "api.openai.com"
                && sessions.calls == [.antigravity, .claude] && aSource == AnswerSource(model: "chatgpt", requested: "chatgpt"),
                "conversation A's turn goes to ChatGPT with the key; no session engine runs")
    let (bText, _) = try await turn(engine(conversationB, first: false, settings: .gpt), "B의 질문")
    try require(bText == "claude 세션 답" && transport.sent.count == sentBeforeA + 1 && sessions.calls == [.antigravity, .claude, .claude],
                "conversation B's turn goes to the Claude session; no API request")
    let reopened = ConversationModelChoice(defaults: try mainConvoUnwrap(ScratchDefaults.suite(suite), "reopened suite"))
    try require(reopened.stored(conversationA) == .chatGPTKey && reopened.stored(conversationB) == .claude
                && reopened.stored(pendingRoot) == .grokKey && reopened.stored(legacy) == nil,
                "after a reopen the choices are still A = ChatGPT, B = Claude")

    let settingsAt = Date(timeIntervalSince1970: 1_800_000_000)
    reopened.followSettingsChange(.gpt, activeChain: conversationB, at: settingsAt)
    try require(reopened.stored(conversationB) == .gpt && reopened.picked(conversationB)
                && reopened.isSupersededPhonePick(.claude, pickedAt: settingsAt.addingTimeInterval(-10), for: conversationB)
                && !reopened.isSupersededPhonePick(.claude, pickedAt: settingsAt.addingTimeInterval(10), for: conversationB)
                && reopened.stored(conversationA) == .chatGPTKey,
                "followSettingsChange updates the open conversation, supersedes stale phone picks, and leaves other conversations alone")
    reopened.choosePending(.claude)
    reopened.followSettingsChange(.local, activeChain: nil, at: settingsAt)
    try require(reopened.pendingForRequest == nil && reopened.shown(chain: nil, settings: .local) == .local,
                "followSettingsChange with no active conversation clears stale pending composer pick")

    func chatBody(_ request: URLRequest?) throws -> [String: Any] {
        guard let data = request?.httpBody, let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CheckError.failed("chat request has no JSON body")
        }
        return body
    }
    func messages(_ body: [String: Any]) -> [(role: String, content: String)] {
        ((body["messages"] as? [[String: Any]]) ?? []).map { ($0["role"] as? String ?? "", $0["content"] as? String ?? "") }
    }
    let sentBeforeChatGPT = transport.sent.count
    let (chatGPTText, chatGPTSource) = try await turn(.chatGPTKey, "ChatGPT에게 질문")
    let chatGPTRequest = transport.sent.last
    let chatGPTBody = try chatBody(chatGPTRequest)
    let chatGPTMessages = messages(chatGPTBody)
    try require(chatGPTText.contains("ChatGPT") && transport.sent.count == sentBeforeChatGPT + 1
                && chatGPTRequest?.url?.host == "api.openai.com" && chatGPTRequest?.url?.path == "/v1/chat/completions"
                && chatGPTRequest?.httpMethod == "POST"
                && chatGPTRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer \(chatGPTSecret)"
                && chatGPTBody["model"] as? String == "gpt-4.1-mini",
                "ChatGPT turn: POST api.openai.com/v1/chat/completions, Bearer ChatGPT key, the saved ChatGPT model")
    try require(chatGPTMessages.first?.role == "system" && !(chatGPTMessages.first?.content ?? "").isEmpty
                && chatGPTMessages.dropFirst().map(\.role) == ["user", "assistant", "user"]
                && chatGPTMessages.dropFirst().map(\.content) == ["이전 질문 하나", "이전 답 하나", "ChatGPT에게 질문"]
                && chatGPTSource == AnswerSource(model: "chatgpt", requested: "chatgpt"),
                "ChatGPT turn: system prompt, then the history, then the prompt; answered by ChatGPT")
    let (grokText, grokSource) = try await turn(.grokKey, "Grok에게 질문")
    let grokRequest = transport.sent.last
    let grokBody = try chatBody(grokRequest)
    try require(grokText.contains("Grok") && grokRequest?.url?.host == "api.x.ai" && grokRequest?.url?.path == "/v1/chat/completions"
                && grokRequest?.value(forHTTPHeaderField: "Authorization") == "Bearer \(grokSecret)"
                && grokBody["model"] as? String == "grok-chat"
                && messages(grokBody).dropFirst().map(\.content) == ["이전 질문 하나", "이전 답 하나", "Grok에게 질문"]
                && grokSource == AnswerSource(model: "grok", requested: "grok"),
                "Grok turn: POST api.x.ai/v1/chat/completions, Bearer Grok key, the saved Grok model, history included")
    let headerAndBody: (URLRequest?) -> String = { request in
        (request?.allHTTPHeaderFields?.values.joined(separator: " ") ?? "") + (request?.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? "")
    }
    try require(!headerAndBody(chatGPTRequest).contains(grokSecret) && !headerAndBody(grokRequest).contains(chatGPTSecret)
                && !String(data: chatGPTRequest?.httpBody ?? Data(), encoding: .utf8)!.contains(chatGPTSecret)
                && !String(data: grokRequest?.httpBody ?? Data(), encoding: .utf8)!.contains(grokSecret),
                "keys never cross: each request carries only its own key, and only in the header")
    try require(transport.sent.allSatisfy { $0.url?.host != "api.anthropic.com" } && sessions.calls == [.antigravity, .claude, .claude],
                "no request ever goes to Anthropic, and the key turns ran no session engine")

    func failingTurn(_ engine: ConversationEngine, store failingStore: MemoryAgentKeyStore) async throws -> APIKeyConversationError {
        do {
            try await turn(engine, "키 없이 질문") { provider in
                APIKeyConversation(provider: provider, store: failingStore, transport: transport, defaults: defaults)
            }
        } catch let error as APIKeyConversationError {
            return error
        }
        throw CheckError.failed("\(engine.rawValue): a key failure must throw APIKeyConversationError")
    }
    let empty = MemoryAgentKeyStore()
    let sentBeforeMissing = transport.sent.count
    let missing = try await failingTurn(.chatGPTKey, store: empty)
    let missingText = missing.errorDescription ?? ""
    try require(missing.provider == .chatGPT && missingText.contains(missing.reason.title)
                && missingText.contains(missing.reason.advice(for: .chatGPT)) && missing.actionTitle == "에이전트 연결 열기",
                "missing ChatGPT key: the agent-connect error text and an \"에이전트 연결 열기\" action")
    try require(transport.sent.count == sentBeforeMissing && sessions.calls == [.antigravity, .claude, .claude],
                "missing key: no request to any provider, and no Claude/GPT/local engine stands in")
    let refused = MemoryAgentKeyStore()
    try refused.save(try mainConvoUnwrap(APIKey("xai-mock-401-" + String(repeating: "2", count: 16)), "mock-401 key"), for: .grok)
    let sentBeforeRefused = transport.sent.count
    let badKey = try await failingTurn(.grokKey, store: refused)
    let badKeyText = badKey.errorDescription ?? ""
    try require(badKey.provider == .grok && badKey.reason == .badKey && badKeyText.contains(AgentConnectError.badKey.title)
                && badKeyText.contains(AgentConnectError.badKey.advice(for: .grok)) && badKey.actionTitle == "에이전트 연결 열기",
                "mock-401 Grok key: 키가 맞지 않아요 with its advice and the open-settings action")
    let refusedRequests = transport.sent.dropFirst(sentBeforeRefused)
    try require(!refusedRequests.isEmpty && refusedRequests.allSatisfy { $0.url?.host == "api.x.ai" }
                && sessions.calls == [.antigravity, .claude, .claude],
                "mock-401: only Grok was asked; neither ChatGPT nor a Claude/GPT/local engine was called")

    try require(ConversationEngine.chatGPTKey.billsAPIKey && ConversationEngine.grokKey.billsAPIKey
                && ConversationEngine.chatGPTKey.billingLabel == "API 요금" && ConversationEngine.grokKey.billingLabel == "API 요금",
                "ChatGPT and Grok bill the API key and show \"API 요금\"")
    try require([ConversationEngine.claude, .gpt, .antigravity, .local].allSatisfy { !$0.billsAPIKey && $0.billingLabel == nil },
                "Claude, GPT, Antigravity and local bill no API key and show no billing label")
    try require(AnswerSource.title("chatgpt") == "ChatGPT" && AnswerSource.title("grok") == "Grok"
                && AnswerSource.title("antigravity") == "Antigravity"
                && AnswerSource(model: "antigravity", requested: "antigravity").label == "Antigravity가 답함"
                && AnswerSource(model: "chatgpt", requested: "chatgpt").label == "ChatGPT가 답함"
                && AnswerSource(model: "grok", requested: "grok").isStandIn == false,
                "answer titles: ChatGPT, Grok and Antigravity")
}

private func mainConvoUnwrap<T>(_ value: T?, _ label: String) throws -> T {
    guard let value else { throw CheckError.failed(label) }
    return value
}

private final class RecordingTransport: AgentPingTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private let mock = MockPingTransport(delay: .zero)
    var sent: [URLRequest] { lock.withLock { requests } }
    func exchange(_ request: URLRequest) async -> (AgentPingResponse, Data) {
        lock.withLock { requests.append(request) }
        return await mock.exchange(request)
    }
}

private final class SessionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ModelPreferences.Conversation] = []
    var calls: [ModelPreferences.Conversation] { lock.withLock { recorded } }
    func record(_ choice: ModelPreferences.Conversation) { lock.withLock { recorded.append(choice) } }
}
