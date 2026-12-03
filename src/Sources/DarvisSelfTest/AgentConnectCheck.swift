import Foundation
import LocalAuthentication
import Security
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor func agentConnectCheck() async throws {
    try require(AgentProvider.allCases.map(\.title) == ["Claude", "ChatGPT", "Grok"], "three providers: Claude, ChatGPT, Grok")
    try require(AgentProvider.owner(ofKey: "sk-ant-abc") == .claude && AgentProvider.owner(ofKey: "sk-proj-abc") == .chatGPT
                && AgentProvider.owner(ofKey: "xai-abc") == .grok && AgentProvider.owner(ofKey: "gsk_abc") == nil,
                "key starts: sk-ant- → Claude (before sk-), sk- → ChatGPT, xai- → Grok, others unknown")
    let secret = "sk-ant-SELFTEST-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))Zq9"
    let key = try unwrapOrFail(APIKey(secret), "APIKey from text")
    let claudePing = AgentProvider.claude.pingRequest(key: key)
    try require(claudePing.url?.host == "api.anthropic.com" && claudePing.httpMethod == "GET"
                && claudePing.value(forHTTPHeaderField: "x-api-key") == secret
                && claudePing.value(forHTTPHeaderField: "anthropic-version") != nil
                && claudePing.httpBody == nil, "Claude ping: GET api.anthropic.com/v1/models with x-api-key, no body")
    for (provider, host) in [(AgentProvider.chatGPT, "api.openai.com"), (.grok, "api.x.ai")] {
        let request = provider.pingRequest(key: key)
        try require(request.url?.host == host && request.url?.path == "/v1/models" && request.httpMethod == "GET"
                    && request.value(forHTTPHeaderField: "Authorization") == "Bearer \(secret)",
                    "\(provider.title) ping: GET \(host)/v1/models with a Bearer key")
        try require(!request.description.contains(secret) && !request.debugDescription.contains(secret),
                    "\(provider.title) ping request description has no key")
    }

    try require(AgentProvider.allCases.map(\.keyAccount) == ["anthropic", CloudVoiceProvider.openAI.rawValue, CloudVoiceProvider.xAI.rawValue]
                && KeychainAgentKeyStore().service == ProviderKeys.service
                && ProviderKeys.savedKey(AgentProvider.chatGPT.keyAccount) == CloudVoice.savedKey(.openAI)
                && ProviderKeys.savedKey(AgentProvider.grok.keyAccount) == CloudVoice.savedKey(.xAI),
                "agent keys share the external-voice key store: ChatGPT ↔ openai, Grok ↔ xai, same markers")
    let checks: [(String, AgentProvider, AgentConnectError?)] = [
        ("   ", .claude, .empty), ("sk-ant-short", .claude, .malformed), ("sk-ant-has space 000000000000", .claude, .malformed),
        ("sk-ant-0000000000000000\n0000", .claude, .malformed), ("sk-ant-0000000000000000000000", .chatGPT, .wrongProvider(.claude)),
        ("xai-000000000000000000000000", .claude, .wrongProvider(.grok)), ("sk-proj-00000000000000000000", .grok, .wrongProvider(.chatGPT)),
        ("  sk-ant-0000000000000000000000\n", .claude, nil), ("custom-gateway-key-0000000000", .chatGPT, nil)]
    for (text, provider, expected) in checks {
        switch AgentKeyCheck.validate(text, for: provider) {
        case .success: try require(expected == nil, "\(provider.title) accepts a well-formed key (trimmed)")
        case .failure(let error): try require(error == expected, "\(provider.title) refuses → \(error.title)")
        }
    }

    var flow = AgentConnectFlow()
    try require(!flow.send(.submit) && !flow.send(.succeeded(masked: "x")) && flow.phase == .idle, "idle ignores submit/result")
    try require(flow.send(.begin) && flow.phase == .enteringKey, "idle → entering key")
    try require(flow.send(.submit) && flow.phase == .testing, "entering key → testing")
    try require(!flow.send(.begin) && !flow.send(.cancel) && flow.phase == .testing, "testing ignores begin/cancel (no double send)")
    try require(flow.send(.failed(.rateLimited(retryAfter: 5))) && flow.phase == .failed(.rateLimited(retryAfter: 5)), "testing → failed")
    try require(flow.send(.retry) && flow.phase == .testing, "retryable failure → testing again")
    try require(flow.send(.succeeded(masked: "sk-ant-…Zq9")) && flow.phase == .connected(masked: "sk-ant-…Zq9"), "testing → connected")
    try require(flow.send(.disconnected) && flow.phase == .idle, "connected → idle on disconnect")
    flow = AgentConnectFlow(phase: .failed(.badKey))
    try require(!flow.send(.retry) && flow.send(.editKey) && flow.phase == .enteringKey, "bad key cannot retry; edit key → entering key")
    try require(flow.send(.rejected(.empty)) && flow.phase == .failed(.empty), "local refusal → failed without testing")
    try require(flow.send(.cancel) && flow.phase == .idle, "failed → idle on cancel")
    try require(flow.send(.restored(masked: "m")) && flow.phase == .connected(masked: "m"), "a saved key restores connected at launch")

    let mapping: [(AgentPingResponse, AgentConnectError?)] = [
        (.http(200, retryAfter: nil), nil), (.http(204, retryAfter: nil), nil), (.http(401, retryAfter: nil), .badKey),
        (.http(403, retryAfter: nil), .noAccess), (.http(429, retryAfter: 30), .rateLimited(retryAfter: 30)),
        (.http(429, retryAfter: nil), .rateLimited(retryAfter: nil)), (.http(503, retryAfter: nil), .service(503)),
        (.http(404, retryAfter: nil), .unexpected(404)), (.network(.notConnectedToInternet), .offline),
        (.network(.cannotFindHost), .offline), (.network(.timedOut), .timedOut)]
    for (response, expected) in mapping {
        switch AgentConnectionResult.map(response) {
        case .success: try require(expected == nil, "\(response) → connected")
        case .failure(let error): try require(error == expected, "\(response) → \(error.title)")
        }
    }
    try require(AgentConnectError.rateLimited(retryAfter: 30).advice(for: .grok).contains("30초"), "rate limit tells how long to wait")
    try require(AgentConnectError.badKey.needsNewKey && !AgentConnectError.badKey.retryable
                && AgentConnectError.offline.retryable && AgentConnectError.rateLimited(retryAfter: nil).retryable,
                "bad key needs a new key; network and rate limit can retry")

    let suite = "app.darvis.selftest.agent-connect.\(UUID().uuidString)"
    let defaults = try unwrapOrFail(UserDefaults(suiteName: suite), "defaults suite")
    defer { defaults.removePersistentDomain(forName: suite) }
    let transport = ScriptedPing()
    let store = MemoryAgentKeyStore()
    let claude = AgentConnector(provider: .claude, store: store, transport: transport, defaults: defaults)
    var seen: [AgentConnectPhase] = []
    claude.onChange = { seen.append($0) }
    claude.begin()
    transport.next = [.http(401, retryAfter: nil)]
    await claude.submit(secret)?.value
    try require(claude.phase == .failed(.badKey) && (try store.read(.claude)) == nil
                && !defaults.bool(forKey: ProviderKeys.savedKey(AgentProvider.claude.keyAccount)), "401: bad key, nothing saved, not marked connected")
    claude.editKey()
    transport.next = [.http(429, retryAfter: 12), .http(200, retryAfter: nil)]
    await claude.submit(secret)?.value
    try require(claude.phase == .failed(.rateLimited(retryAfter: 12)) && (try store.read(.claude)) == nil, "429: rate limited, nothing saved")
    await claude.retry()?.value
    try require(claude.phase == .connected(masked: key.masked) && (try store.read(.claude)) == key
                && defaults.bool(forKey: ProviderKeys.savedKey(AgentProvider.claude.keyAccount)), "retry → 200: connected, key saved, marked")
    try require(seen == [.enteringKey, .testing, .failed(.badKey), .enteringKey, .testing, .failed(.rateLimited(retryAfter: 12)),
                         .testing, .connected(masked: key.masked)],
                "phases in order: entering → testing → failed → entering → testing → failed → testing → connected")
    try require(transport.sent.count == 3 && transport.sent.allSatisfy { $0.url?.host == "api.anthropic.com" }, "three pings sent, all to Anthropic")
    claude.editKey()
    await claude.submit("xai-000000000000000000000000")?.value
    try require(claude.phase == .failed(.wrongProvider(.grok)) && transport.sent.count == 3, "a Grok key in Claude: refused before any request")
    let restored = AgentConnector(provider: .claude, store: store, transport: transport, defaults: defaults)
    restored.restore()
    try require(restored.phase == .connected(masked: key.masked), "a new launch restores connected from the store")
    try restored.disconnect()
    try require(restored.phase == .idle && (try store.read(.claude)) == nil && !defaults.bool(forKey: ProviderKeys.savedKey(AgentProvider.claude.keyAccount)),
                "disconnect deletes the key and the marker")
    let grok = AgentConnector(provider: .grok, store: store, transport: transport, defaults: defaults)
    grok.begin(); transport.next = [.network(.notConnectedToInternet)]
    await grok.submit("xai-0000000000000000000000000")?.value
    try require(grok.phase == .failed(.offline), "network failure → offline, retryable")
    let locked = AgentConnector(provider: .chatGPT, store: FailingStore(), transport: transport, defaults: defaults)
    locked.begin(); transport.next = [.http(200, retryAfter: nil)]
    await locked.submit("sk-proj-0000000000000000000000")?.value
    try require(locked.phase == .failed(.keychainLocked) && !defaults.bool(forKey: ProviderKeys.savedKey(AgentProvider.chatGPT.keyAccount)),
                "ping ok but the Keychain is locked: failed (unlock and retry), not marked connected")
    let cancelled = AgentConnector(provider: .chatGPT, store: store, transport: ScriptedPing(delay: .milliseconds(300)), defaults: defaults)
    cancelled.begin()
    let pending = cancelled.submit("sk-proj-0000000000000000000000")
    try require(cancelled.phase == .testing, "testing while the ping is out")
    await pending?.value
    try require(cancelled.phase == .connected(masked: "sk-…0000"), "slow ping still lands")

    let models = Data(#"{"data":[{"id":"gpt-4o-audio","created":9},{"id":"text-embedding-3","created":8},{"id":"gpt-4o","created":1},{"id":"gpt-4.1-mini","created":5}]}"#.utf8)
    try require(AgentChat.pickModel(.chatGPT, fromList: models) == "gpt-4.1-mini", "ChatGPT: newest gpt-* chat model, no audio/embedding")
    let responsesOnly = ["gpt-5-pro", "gpt-5-pro-2025-10-06", "gpt-5.1-codex", "gpt-5.1-codex-max", "gpt-5-codex-mini", "o3-deep-research",
                         "o1-pro", "codex-mini-latest", "computer-use-preview", "gpt-3.5-turbo-instruct", "gpt-4o-search-preview",
                         "gpt-4o-realtime-preview", "gpt-image-1", "gpt-oss-120b", "gpt-5-", "gpt-x", "gpt-4..1", "chatgpt-image"]
    for id in responsesOnly {
        try require(!AgentChat.isChatModel(.chatGPT, id), "ChatGPT: \(id) is not a chat-completions model")
    }
    for id in ["gpt-4o", "gpt-4o-mini", "gpt-4.1", "gpt-4.1-nano", "gpt-5", "gpt-5-mini", "gpt-5.1", "gpt-5-chat-latest", "gpt-4-turbo-preview",
               "gpt-4o-2024-08-06", "gpt-3.5-turbo-0125", "GPT-4O", "gpt-6.1-sol", "gpt-6.1-sol-2026-09-01"] {
        try require(AgentChat.isChatModel(.chatGPT, id), "ChatGPT: \(id) is a chat-completions model")
    }
    let newestIsPro = Data(#"{"data":[{"id":"gpt-5-mini","created":3},{"id":"gpt-5-pro","created":9},{"id":"gpt-5.1-codex","created":8},{"id":"gpt-5","created":4}]}"#.utf8)
    try require(AgentChat.pickModel(.chatGPT, fromList: newestIsPro) == "gpt-5", "ChatGPT: newer Responses-only models are skipped, newest chat model wins")
    let onlyResponses = Data(#"{"data":[{"id":"gpt-5-pro","created":9},{"id":"o3-deep-research","created":8},{"id":"gpt-5.1-codex","created":7}]}"#.utf8)
    try require(AgentChat.pickModel(.chatGPT, fromList: onlyResponses) == nil, "ChatGPT: a list with only Responses-only models picks nothing")
    let onlySol = Data(#"{"data":[{"id":"gpt-6.1-sol","created":9}]}"#.utf8)
    try require(AgentChat.pickModel(.chatGPT, fromList: onlySol) == "gpt-6.1-sol", "ChatGPT: a list with only gpt-6.1-sol picks gpt-6.1-sol")
    let olderAndSol = Data(#"{"data":[{"id":"gpt-4o","created":1},{"id":"gpt-6.1-sol","created":9}]}"#.utf8)
    try require(AgentChat.pickModel(.chatGPT, fromList: olderAndSol) == "gpt-6.1-sol", "ChatGPT: [gpt-4o, gpt-6.1-sol] picks the newer gpt-6.1-sol")
    try require(AgentChat.pickModel(.claude, fromList: Data(#"{"data":[{"id":"claude-newest"},{"id":"claude-older"}]}"#.utf8)) == "claude-newest",
                "Claude: first listed (newest) model")
    try require(AgentChat.pickModel(.grok, fromList: Data(#"{"data":[{"id":"grok-imagine-image","created":9},{"id":"grok-chat","created":3}]}"#.utf8)) == "grok-chat",
                "Grok: grok-* chat model, no image model")
    try require(AgentChat.pickModel(.grok, fromList: Data("nope".utf8)) == nil, "unreadable model list → no model")
    let claudeChat = AgentChat.request(.claude, key: key, model: "claude-x", prompt: "안녕")
    let claudeBody = try JSONSerialization.jsonObject(with: claudeChat.httpBody ?? Data()) as? [String: Any]
    try require(claudeChat.url?.absoluteString == "https://api.anthropic.com/v1/messages" && claudeChat.httpMethod == "POST"
                && claudeChat.value(forHTTPHeaderField: "x-api-key") == secret && claudeBody?["model"] as? String == "claude-x"
                && (claudeBody?["messages"] as? [[String: Any]])?.first?["content"] as? String == "안녕",
                "Claude chat: POST /v1/messages with the picked model and the message")
    let grokChat = AgentChat.request(.grok, key: key, model: "grok-chat", prompt: "hi")
    try require(grokChat.url?.absoluteString == "https://api.x.ai/v1/chat/completions" && grokChat.value(forHTTPHeaderField: "Authorization") == "Bearer \(secret)"
                && !(String(data: grokChat.httpBody ?? Data(), encoding: .utf8) ?? "").contains(secret),
                "Grok chat: POST /v1/chat/completions, key only in the header, never in the body")
    let solChat = AgentChat.request(.chatGPT, key: key, model: "gpt-6.1-sol", prompt: "hi")
    let solChatBody = try JSONSerialization.jsonObject(with: solChat.httpBody ?? Data()) as? [String: Any]
    let grokChatBody = try JSONSerialization.jsonObject(with: grokChat.httpBody ?? Data()) as? [String: Any]
    try require(solChatBody?["max_completion_tokens"] as? Int == AgentChat.reasoningMaxTokens && AgentChat.reasoningMaxTokens >= 2_000
                && grokChatBody?["max_tokens"] as? Int == AgentChat.reasoningMaxTokens && claudeBody?["max_tokens"] as? Int == AgentChat.maxTokens,
                "ChatGPT/Grok chat leaves room for hidden reasoning tokens; Claude keeps the short limit")
    for provider in AgentProvider.allCases {
        try require(AgentChat.reply(provider, from: AgentChat.mockBody(provider, reply: " 반가워요 ")) == "반가워요", "\(provider.title) reply parsed")
    }
    try require(AgentChat.reply(.claude, from: Data(#"{"error":{"type":"x"}}"#.utf8)) == nil, "an error body is not a reply")
    let talker = AgentConnector(provider: .chatGPT, store: store, transport: transport, defaults: defaults)
    talker.begin()
    transport.next = [.http(200, retryAfter: nil)]; transport.bodies = [models]
    await talker.submit("sk-proj-0000000000000000000000")?.value
    try require(talker.model == "gpt-4.1-mini", "connecting keeps the picked model id")
    let testChat = APIKeyConversation(provider: .chatGPT, store: store, transport: transport, defaults: defaults)
    @Sendable func ask(_ text: String) async -> Result<String, AgentConnectError> { await testChatTurn(testChat, text) }
    transport.next = [.http(200, retryAfter: nil)]; transport.bodies = [AgentChat.mockBody(.chatGPT, reply: "안녕하세요!")]
    let answered = await ask("안녕?")
    try require((try? answered.get()) == "안녕하세요!" && transport.sent.last?.url?.path == "/v1/chat/completions"
                && transport.sent.last?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-proj-0000000000000000000000",
                "the connected agent answers with the saved key")
    let chatBody = try JSONSerialization.jsonObject(with: transport.sent.last?.httpBody ?? Data()) as? [String: Any]
    let chatMessages = chatBody?["messages"] as? [[String: Any]] ?? []
    try require(chatMessages.count == 2 && chatMessages.first?["role"] as? String == "system" && chatMessages.last?["content"] as? String == "안녕?",
                "the test chat sends one turn: the Darvis system line and the message, no history")
    transport.next = [.http(429, retryAfter: 7)]
    try require(await ask("또?") == .failure(.rateLimited(retryAfter: 7)), "a chat 429 shows rate limited")
    transport.next = [.http(200, retryAfter: nil)]; transport.bodies = [Data("{}".utf8)]
    try require(await ask("또?") == .failure(.unreadableReply), "an unreadable reply is an error, not empty text")
    let sentBeforeEmpty = transport.sent.count
    try require(await ask("   ") == .failure(.empty) && transport.sent.count == sentBeforeEmpty, "an empty message is not sent")
    defaults.removeObject(forKey: AgentConnectMode.modelKey(.chatGPT))
    transport.next = [.http(200, retryAfter: nil), .http(200, retryAfter: nil)]
    transport.bodies = [models, AgentChat.mockBody(.chatGPT, reply: "다시 안녕")]
    try require((try? await ask("안녕").get()) == "다시 안녕" && talker.model == "gpt-4.1-mini",
                "a key saved without a model (external voice) lists models first, then answers")
    defaults.set("gpt-5-pro", forKey: AgentConnectMode.modelKey(.chatGPT))
    transport.next = [.http(200, retryAfter: nil), .http(200, retryAfter: nil)]
    transport.bodies = [newestIsPro, AgentChat.mockBody(.chatGPT, reply: "고쳤어요")]
    let repicked = await ask("안녕")
    let repickedBody = try JSONSerialization.jsonObject(with: transport.sent.last?.httpBody ?? Data()) as? [String: Any]
    try require((try? repicked.get()) == "고쳤어요" && talker.model == "gpt-5" && repickedBody?["model"] as? String == "gpt-5",
                "a saved Responses-only model (older build) is replaced by a chat model before the chat request")
    defaults.set("gpt-6.1-sol", forKey: AgentConnectMode.modelKey(.chatGPT))
    let sentBeforeSol = transport.sent.count
    transport.next = [.http(200, retryAfter: nil)]; transport.bodies = [AgentChat.mockBody(.chatGPT, reply: "솔이에요")]
    let solAnswer = await ask("안녕")
    let solBody = try JSONSerialization.jsonObject(with: transport.sent.last?.httpBody ?? Data()) as? [String: Any]
    try require((try? solAnswer.get()) == "솔이에요" && transport.sent.count == sentBeforeSol + 1
                && transport.sent.last?.url?.path == "/v1/chat/completions" && solBody?["model"] as? String == "gpt-6.1-sol"
                && defaults.string(forKey: AgentConnectMode.modelKey(.chatGPT)) == "gpt-6.1-sol",
                "a saved gpt-6.1-sol is kept: one chat request (no re-ping) with model gpt-6.1-sol")
    defaults.removeObject(forKey: AgentConnectMode.modelKey(.chatGPT))
    let sentBefore = transport.sent.count
    transport.next = [.http(200, retryAfter: nil)]; transport.bodies = [onlyResponses]
    let none = await ask("안녕")
    try require(none == .failure(.noModel) && transport.sent.count == sentBefore + 1 && talker.model == nil,
                "no chat-completions model: .noModel, no chat request sent")
    try require(AgentConnectError.noModel.advice(for: .chatGPT).contains("채팅 모델"), "ChatGPT no-model advice names chat models")
    let stale = AgentConnector(provider: .chatGPT, store: store, transport: transport, defaults: defaults)
    defaults.set("gpt-5-pro", forKey: AgentConnectMode.modelKey(.chatGPT))
    stale.begin(); transport.next = [.http(200, retryAfter: nil)]; transport.bodies = [onlyResponses]
    await stale.submit("sk-proj-0000000000000000000000")?.value
    try require(stale.phase == .connected(masked: "sk-…0000") && stale.model == nil,
                "a key whose list has no chat model still connects, and an old saved model is dropped")
    try talker.disconnect()
    try require(talker.model == nil, "disconnect forgets the model")

    let mockStore = MemoryAgentKeyStore()
    for provider in AgentProvider.allCases {
        let connector = AgentConnector(provider: provider, store: mockStore, transport: MockPingTransport(delay: .milliseconds(5)), defaults: defaults)
        connector.begin()
        await connector.submit(provider.keyPrefix + "mock-demo-000000000000000")?.value
        guard case .connected = connector.phase else { throw CheckError.failed("mock \(provider.title) did not connect") }
        try require(true, "mock mode connects \(provider.title) without a real key")
        guard provider != .claude else {
            try require(!AgentProvider.claude.usage.contains("이야기") && !AgentProvider.claude.usage.contains("말 걸"),
                        "Claude's connected line promises no key chat")
            continue
        }
        let hello = await testChatTurn(APIKeyConversation(provider: provider, store: mockStore, transport: MockPingTransport(delay: .milliseconds(5)),
                                                          defaults: defaults), "안녕?")
        try require((try? hello.get())?.contains(provider.title) == true, "mock \(provider.title) answers a hello through APIKeyConversation")
    }
    let mockErrors: [(String, AgentConnectError)] = [("mock-401", .badKey), ("mock-429", .rateLimited(retryAfter: 20)),
                                                     ("mock-offline", .offline), ("mock-500", .service(503))]
    for (marker, expected) in mockErrors {
        let connector = AgentConnector(provider: .grok, store: mockStore, transport: MockPingTransport(delay: .milliseconds(5)), defaults: defaults)
        connector.begin()
        await connector.submit("xai-\(marker)-00000000000000000")?.value
        try require(connector.phase == .failed(expected), "mock key \(marker) shows \(expected.title)")
    }

    let service = "app.darvis.selftest.agent-keys.\(UUID().uuidString)"
    let keychain = KeychainAgentKeyStore(service: service)
    for (label, query) in [("read", keychain.queries(.claude).read), ("delete", keychain.queries(.claude).delete), ("add", keychain.queries(.claude).add)] {
        let context = query[kSecUseAuthenticationContext as String] as? LAContext
        try require(context?.interactionNotAllowed == true && query[kSecAttrService as String] as? String == service,
                    "Keychain \(label) query: own service, LAContext with interaction not allowed")
    }
    try require(keychain.queries(.claude).add[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String,
                "saved keys stay on this Mac (this-device-only)")
    let broken = KeychainAgentKeyStore(service: service, switch: InteractionSwitch(get: { nil }, set: { _ in false }))
    for (label, action) in [("save", { () throws(AgentConnectError) in try broken.save(key, for: .claude) }),
                            ("read", { () throws(AgentConnectError) in _ = try broken.read(.claude) }),
                            ("delete", { () throws(AgentConnectError) in try broken.delete(.claude) })] {
        do { try action(); throw CheckError.failed("\(label) went through a broken interaction switch") }
        catch let error as AgentConnectError { try require(error == .keychainLocked, "\(label) with no quiet switch: not made, keychainLocked (no dialog)") }
    }
    let fake = FakeKeychain()
    let faked = KeychainAgentKeyStore(service: service, switch: fake.toggle, calls: fake.calls)
    try faked.save(key, for: .grok)
    try require((try faked.read(.grok)) == key, "fake Keychain: saved key reads back through the store")
    try faked.save(try unwrapOrFail(APIKey(secret + "9"), "replacement"), for: .grok)
    try require((try faked.read(.grok))?.reveal() == secret + "9" && fake.count == 1, "saving again replaces the one item")
    try faked.delete(.grok)
    try require((try faked.read(.grok)) == nil, "deleted: reads as missing")
    try faked.delete(.grok)
    try require(fake.violations.isEmpty && fake.calledCount >= 8,
                "every SecItem call ran with interaction off and a no-UI context (\(fake.calledCount) calls)")
    try require(fake.switchRestored, "the interaction switch is turned back on after each call")
    fake.lockedStatus = errSecInteractionNotAllowed
    for (label, action) in [("save", { () throws(AgentConnectError) in try faked.save(key, for: .grok) }),
                            ("read", { () throws(AgentConnectError) in _ = try faked.read(.grok) })] {
        do { try action(); throw CheckError.failed("locked fake \(label) succeeded") }
        catch let error as AgentConnectError { try require(error == .keychainLocked, "locked Keychain \(label) → keychainLocked") }
    }
    defer { try? keychain.delete(.claude) }
    do {
        try keychain.save(key, for: .claude)
        try require((try keychain.read(.claude)) == key, "Keychain round trip: saved key reads back")
        try keychain.save(try unwrapOrFail(APIKey(secret + "2"), "second key"), for: .claude)
        try require((try keychain.read(.claude))?.reveal() == secret + "2", "saving again replaces the key")
        try keychain.delete(.claude)
        try require((try keychain.read(.claude)) == nil, "deleted key reads as missing")
        try keychain.delete(.claude)
        try require(true, "deleting a missing key is fine")
    } catch AgentConnectError.keychainLocked {
        print("SKIP: login keychain locked or unavailable without asking — round trip not run (no dialog shown)")
    }

    let error = AgentConnectError.badKey
    var dumped = ""
    dump(key, to: &dumped)
    let surfaces = [String(describing: key), String(reflecting: key), "\(key)", key.masked, dumped,
                    Mirror(reflecting: key).children.map { "\($0.value)" }.joined(),
                    String(describing: AgentConnectPhase.connected(masked: key.masked)), String(describing: claude.flow),
                    error.localizedDescription] + AgentProvider.allCases.flatMap { provider in
                        [AgentConnectError.badKey, .offline, .rateLimited(retryAfter: 3), .keychainLocked, .wrongProvider(.grok)]
                            .flatMap { [$0.title, $0.advice(for: provider), String(describing: $0)] } }
    let body = secret.dropFirst("sk-ant-".count).dropLast(4)
    try require(surfaces.allSatisfy { !$0.contains(secret) && !$0.contains(body) && !$0.contains(String(body.prefix(12))) },
                "the key never appears in descriptions, mirrors, dumps, phases or error text")
    try require(key.masked == "sk-ant-…" + secret.suffix(4) && APIKey("sk-ant-short")?.masked == "sk-ant-••••",
                "masked: service start + last four; short keys show no characters")

    try require(AgentArrivalCue.plan(reduceMotion: false, outputMuted: false, soundEnabled: true) == .init(animate: true, sound: true)
                && AgentArrivalCue.plan(reduceMotion: true, outputMuted: false, soundEnabled: true) == .init(animate: false, sound: true)
                && AgentArrivalCue.plan(reduceMotion: false, outputMuted: true, soundEnabled: true) == .init(animate: true, sound: false)
                && AgentArrivalCue.plan(reduceMotion: false, outputMuted: false, soundEnabled: false) == .init(animate: true, sound: false),
                "arrival: Reduce Motion drops the motion; muted output or the chime off drops the sound")
    var chimes: Set<Data> = []
    for provider in AgentProvider.allCases {
        let wav = AgentArrivalChime.wav(for: provider)
        let samples = AgentArrivalChime.samples(for: provider)
        let seconds = Double(samples.count) / Double(AgentArrivalChime.sampleRate)
        let peak = Double(samples.map { abs(Int($0)) }.max() ?? 0) / Double(Int16.max)
        try require(wav.prefix(4) == Data("RIFF".utf8) && wav.count == 44 + samples.count * 2, "\(provider.title) chime is a PCM WAV")
        try require(seconds <= 0.6 && peak > 0.05 && peak <= 0.25, "\(provider.title) chime is short (\(seconds) s) and quiet (peak \(peak))")
        try require(abs(Int(samples.first ?? 1)) < 50 && abs(Int(samples.last ?? 1)) < 50, "\(provider.title) chime starts and ends silent (no click)")
        chimes.insert(wav)
    }
    try require(chimes.count == 3, "each provider has its own chime")

    var runtimeFailures: [String] = []
    func runtimeRow(_ item: String, _ row: () async throws -> Void) async {
        do { try await row() } catch {
            let line = "runtime-p1: \(item) FAIL: \(String(describing: error))"
            print(line)
            runtimeFailures.append(line)
        }
    }
    await runtimeRow("R6") {
        let rotation = FakeKeychain()
        let rotating = KeychainAgentKeyStore(service: service, switch: rotation.toggle, calls: rotation.calls)
        let first = try unwrapOrFail(APIKey(secret), "key A")
        let second = try unwrapOrFail(APIKey(secret + "B"), "key B")
        try rotating.save(first, for: .grok)
        try require((try rotating.read(.grok)) == first && rotation.count == 1, "runtime-p1 R6 a first save on an empty keychain adds")
        rotation.failing = ["update": errSecIO, "add": errSecIO]
        var threw = false
        do { try rotating.save(second, for: .grok) } catch { threw = true }
        rotation.failing = [:]
        let kept = try rotating.read(.grok)
        guard threw, kept == first else {
            throw CheckError.failed("runtime-p1: R6 a rotation whose update fails throws and keeps key A (threw \(threw), key A kept \(kept == first))")
        }
        print("PASS: runtime-p1 R6 a failed rotation keeps the old key")
        try rotating.save(second, for: .grok)
        try require((try rotating.read(.grok)) == second && rotation.count == 1, "runtime-p1 R6 a rotation with a working update returns key B")
    }
    await runtimeRow("R6-voice") {
        let voiceKeychain = FakeKeychain()
        let items = CloudVoiceKeychain.providerItems(switch: voiceKeychain.toggle, calls: voiceKeychain.calls)
        let suite = "darvis.selftest.cloud-voice-keys.\(UUID().uuidString)"
        let voiceDefaults = try unwrapOrFail(UserDefaults(suiteName: suite), "defaults")
        defer { voiceDefaults.removePersistentDomain(forName: suite) }
        let first = "xai-voice-A-" + UUID().uuidString
        let second = "xai-voice-B-" + UUID().uuidString
        try CloudVoiceKeychain.save(first, for: .xAI, defaults: voiceDefaults, items: items)
        try require(CloudVoiceKeychain.read(.xAI, items: items) == first && voiceKeychain.count == 1,
                    "runtime-p1 R6-voice a first save on an empty keychain adds")
        voiceKeychain.failing = ["update": errSecIO, "add": errSecIO]
        var threw = false
        do { try CloudVoiceKeychain.save(second, for: .xAI, defaults: voiceDefaults, items: items) } catch { threw = true }
        voiceKeychain.failing = [:]
        let kept = CloudVoiceKeychain.read(.xAI, items: items)
        let marked = voiceDefaults.bool(forKey: CloudVoice.savedKey(.xAI))
        guard threw, kept == first, marked else {
            throw CheckError.failed("runtime-p1: R6-voice a save whose write fails throws and keeps key A and its marker (threw \(threw), key A kept \(kept == first), marker \(marked))")
        }
        print("PASS: runtime-p1 R6-voice a failed external-voice save keeps the old key")
        voiceKeychain.failing = ["add": errSecIO]
        try CloudVoiceKeychain.save(second, for: .xAI, defaults: voiceDefaults, items: items)
        voiceKeychain.failing = [:]
        try require(CloudVoiceKeychain.read(.xAI, items: items) == second && voiceKeychain.count == 1,
                    "runtime-p1 R6-voice a rotation updates the item in place (no add)")
        let agentKeys = KeychainAgentKeyStore(service: ProviderKeys.service, switch: voiceKeychain.toggle, calls: voiceKeychain.calls)
        try require((try agentKeys.read(.grok))?.reveal() == second, "runtime-p1 R6-voice the agent store reads the same xai item")
    }
    await runtimeRow("R9") {
        for disconnects in [true, false] {
            let suite = "darvis.selftest.runtime-p1.\(UUID().uuidString)"
            let rowDefaults = try unwrapOrFail(UserDefaults(suiteName: suite), "defaults")
            defer { rowDefaults.removePersistentDomain(forName: suite) }
            let ping = ScriptedPing()
            let rowStore = MemoryAgentKeyStore()
            let asking = AgentConnector(provider: .chatGPT, store: rowStore, transport: ping, defaults: rowDefaults)
            let rowChat = APIKeyConversation(provider: .chatGPT, store: rowStore, transport: ping, defaults: rowDefaults)
            asking.begin()
            ping.bodies = [models]
            await asking.submit("sk-proj-0000000000000000000000")?.value
            guard case .connected = asking.phase else { throw CheckError.failed("runtime-p1: R9 did not connect") }
            rowDefaults.removeObject(forKey: AgentConnectMode.modelKey(.chatGPT))
            ping.bodies = [models, AgentChat.mockBody(.chatGPT, reply: "안녕")]
            let sentBefore = ping.sent.count
            ping.holdModelList()
            let answer = Task { await testChatTurn(rowChat, "x") }
            guard await ping.waitUntilHeld() else {
                ping.releaseHeld()
                _ = await answer.value
                throw CheckError.failed("runtime-p1: R9 the test chat never asked for the model list")
            }
            if disconnects {
                try asking.disconnect()
            }
            ping.releaseHeld()
            let result = await answer.value
            let chats = ping.sent.dropFirst(sentBefore).filter { $0.url?.path == "/v1/chat/completions" }
            if disconnects {
                guard result == .failure(.badKey), chats.isEmpty, asking.model == nil else {
                    throw CheckError.failed("runtime-p1: R9 a disconnect during the model list ends the test chat with badKey, no chat, no model (\(result), chats \(chats.count), model \(String(describing: asking.model)))")
                }
                print("PASS: runtime-p1 R9 disconnected during the test chat: badKey, no chat sent, no model saved")
            } else {
                try require((try? result.get()) == "안녕" && chats.count == 1, "runtime-p1 R9 without a disconnect, ask answers")
            }
        }
    }
    func connectedChat(_ label: String, pause: @escaping @Sendable (APIKeyConversation.TurnPoint) async -> Void = { _ in })
        async throws -> (chat: SettingsTestChat, ping: ScriptedPing, defaults: UserDefaults, suite: String) {
        let suite = "darvis.selftest.test-chat-fence.\(UUID().uuidString)"
        let rowDefaults = try unwrapOrFail(UserDefaults(suiteName: suite), "defaults")
        let ping = ScriptedPing()
        let rowStore = MemoryAgentKeyStore()
        let connector = AgentConnector(provider: .chatGPT, store: rowStore, transport: ping, defaults: rowDefaults)
        connector.begin()
        ping.bodies = [models]
        await connector.submit("sk-proj-0000000000000000000000")?.value
        guard case .connected = connector.phase else { throw CheckError.failed("runtime-p1: \(label) did not connect") }
        return (SettingsTestChat(connector: connector, store: rowStore, transport: ping, defaults: rowDefaults, pause: pause),
                ping, rowDefaults, suite)
    }
    func chatRequests(_ ping: ScriptedPing, after count: Int) -> Int {
        ping.sent.dropFirst(count).filter { $0.url?.path == "/v1/chat/completions" }.count
    }
    await runtimeRow("test-chat (a)") {
        let pause = TurnPause(.beforeModelSave)
        let (chat, ping, rowDefaults, suite) = try await connectedChat("test-chat (a)", pause: pause.hook)
        defer { rowDefaults.removePersistentDomain(forName: suite) }
        rowDefaults.removeObject(forKey: AgentConnectMode.modelKey(.chatGPT))
        ping.bodies = [models, AgentChat.mockBody(.chatGPT, reply: "안녕")]
        let sentBefore = ping.sent.count
        ping.holdModelList()
        pause.parking.arm()
        let asked = chat.ask("x")
        guard await ping.waitUntilHeld() else {
            ping.releaseHeld(); pause.parking.release(); await asked.value
            throw CheckError.failed("runtime-p1: test-chat (a) the test chat never asked for the model list")
        }
        ping.releaseHeld()
        guard await pause.parking.waitUntilHeld() else {
            pause.parking.release(); await asked.value
            throw CheckError.failed("runtime-p1: test-chat (a) the turn never reached the model save")
        }
        try chat.disconnect()
        pause.parking.release()
        await asked.value
        let failed = if case .failure = chat.outcome { true } else { false }
        let saved = rowDefaults.string(forKey: AgentConnectMode.modelKey(.chatGPT))
        let chats = chatRequests(ping, after: sentBefore)
        guard failed, saved == nil, chats == 0, chat.reply == nil else {
            throw CheckError.failed("runtime-p1: test-chat (a) a disconnect after the key re-read ends the test chat: a failure, no model saved, no chat sent (\(String(describing: chat.outcome)), model \(String(describing: saved)), chats \(chats))")
        }
        print("PASS: runtime-p1 test-chat (a) disconnected before the model save: \(String(describing: chat.outcome)), no model saved, no chat sent")
    }
    await runtimeRow("test-chat (b)") {
        let (chat, ping, rowDefaults, suite) = try await connectedChat("test-chat (b)")
        defer { rowDefaults.removePersistentDomain(forName: suite) }
        ping.bodies = [AgentChat.mockBody(.chatGPT, reply: "늦은 답")]
        ping.holdChat()
        let asked = chat.ask("x")
        guard await ping.waitUntilChatHeld() else {
            ping.releaseChat(); await asked.value
            throw CheckError.failed("runtime-p1: test-chat (b) the test chat never sent the chat request")
        }
        try chat.disconnect()
        ping.releaseChat()
        await asked.value
        let afterDisconnect = (reply: chat.reply, error: chat.error)
        chat.connector.begin()
        ping.bodies = [models]
        await chat.connector.submit("sk-proj-0000000000000000000000")?.value
        guard case .connected = chat.connector.phase else { throw CheckError.failed("runtime-p1: test-chat (b) did not connect again") }
        guard afterDisconnect.reply == nil, afterDisconnect.error == nil, chat.reply == nil, chat.error == nil else {
            throw CheckError.failed("runtime-p1: test-chat (b) a reply that arrives after the disconnect is dropped and a new connect shows no old reply (after disconnect \(String(describing: afterDisconnect)), after connect \(String(describing: chat.reply)) / \(String(describing: chat.error)))")
        }
        print("PASS: runtime-p1 test-chat (b) a reply that arrived after the disconnect is dropped, also after connecting again")
    }
    await runtimeRow("test-chat (c)") {
        let pause = TurnPause(.beforeChatSend)
        let (chat, ping, rowDefaults, suite) = try await connectedChat("test-chat (c)", pause: pause.hook)
        defer { rowDefaults.removePersistentDomain(forName: suite) }
        ping.bodies = [AgentChat.mockBody(.chatGPT, reply: "안녕")]
        let sentBefore = ping.sent.count
        pause.parking.arm()
        let asked = chat.ask("x")
        guard await pause.parking.waitUntilHeld() else {
            pause.parking.release(); await asked.value
            throw CheckError.failed("runtime-p1: test-chat (c) the turn never reached the chat send")
        }
        try chat.disconnect()
        pause.parking.release()
        await asked.value
        let failed = if case .failure = chat.outcome { true } else { false }
        let requests = ping.sent.count - sentBefore
        guard failed, requests == 0, chat.reply == nil, chat.error == nil else {
            throw CheckError.failed("runtime-p1: test-chat (c) a disconnect before the send on the saved-model path sends nothing and shows nothing (\(String(describing: chat.outcome)), requests \(requests), reply \(String(describing: chat.reply)), error \(String(describing: chat.error)))")
        }
        print("PASS: runtime-p1 test-chat (c) disconnected before the send (saved model): nothing sent, nothing shown")
    }
    await runtimeRow("test-chat (d)") {
        let (chat, ping, rowDefaults, suite) = try await connectedChat("test-chat (d)")
        defer { rowDefaults.removePersistentDomain(forName: suite) }
        ping.bodies = [AgentChat.mockBody(.chatGPT, reply: "안녕")]
        let sentBefore = ping.sent.count
        ping.holdBeforeGate()
        let asked = chat.ask("x")
        guard await ping.waitUntilGateHeld() else {
            ping.releaseGate(); await asked.value
            throw CheckError.failed("runtime-p1: test-chat (d) the turn never reached the hand-off")
        }
        try chat.disconnect()
        ping.releaseGate()
        await asked.value
        let failed = if case .failure = chat.outcome { true } else { false }
        let requests = ping.sent.count - sentBefore
        guard failed, ping.started == 0, requests == 0, chat.reply == nil, chat.error == nil else {
            throw CheckError.failed("runtime-p1: test-chat (d) a disconnect that returned before the hand-off starts nothing and shows nothing (\(String(describing: chat.outcome)), started \(ping.started), requests \(requests), reply \(String(describing: chat.reply)))")
        }
        print("PASS: runtime-p1 test-chat (d) disconnected at the hand-off: nothing started, nothing shown")
    }
    await runtimeRow("test-chat control") {
        let (chat, ping, rowDefaults, suite) = try await connectedChat("test-chat control")
        defer { rowDefaults.removePersistentDomain(forName: suite) }
        rowDefaults.removeObject(forKey: AgentConnectMode.modelKey(.chatGPT))
        ping.bodies = [models, AgentChat.mockBody(.chatGPT, reply: "안녕")]
        let sentBefore = ping.sent.count
        await chat.ask("안녕?").value
        let chats = chatRequests(ping, after: sentBefore)
        guard chat.reply == "안녕", chat.error == nil, chats == 1, ping.started == 1 else {
            throw CheckError.failed("runtime-p1: test-chat control without a disconnect the test chat answers 안녕 with one chat request (\(String(describing: chat.reply)), chats \(chats))")
        }
        print("PASS: runtime-p1 test-chat control answers 안녕 with one chat request")
    }
    fflush(stdout)
    guard runtimeFailures.isEmpty else { throw CheckError.failed("runtime-p1: \(runtimeFailures.count) agent-connect row(s) failed") }
    print("AGENT_CONNECT_OK")
}

private func testChatTurn(_ chat: APIKeyConversation, _ text: String) async -> Result<String, AgentConnectError> {
    do { return .success(try await chat.turn(prompt: text, history: [])) }
    catch let error as APIKeyConversationError { return .failure(error.reason) }
    catch DarvisError.invalidRequest { return .failure(.empty) }
    catch { return .failure(.unreadableReply) }
}

private final class ScriptedPing: AgentPingTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [AgentPingResponse] = []
    private var requests: [URLRequest] = []
    let delay: Duration
    init(delay: Duration = .zero) { self.delay = delay }
    var bodies: [Data] = []
    var next: [AgentPingResponse] {
        get { lock.withLock { queue } }
        set { lock.withLock { queue = newValue } }
    }
    var sent: [URLRequest] { lock.withLock { requests } }

    private let modelHold = Parking()
    private let chatHold = Parking()
    func holdModelList() { modelHold.arm() }
    func waitUntilHeld(limit: Duration = .seconds(10)) async -> Bool { await modelHold.waitUntilHeld(limit: limit) }
    func releaseHeld() { modelHold.release() }
    func holdChat() { chatHold.arm() }
    func waitUntilChatHeld(limit: Duration = .seconds(10)) async -> Bool { await chatHold.waitUntilHeld(limit: limit) }
    func releaseChat() { chatHold.release() }
    private let gateHold = Parking()
    private var startedChats = 0
    func holdBeforeGate() { gateHold.arm() }
    func waitUntilGateHeld(limit: Duration = .seconds(10)) async -> Bool { await gateHold.waitUntilHeld(limit: limit) }
    func releaseGate() { gateHold.release() }
    var started: Int { lock.withLock { startedChats } }

    func exchange(_ request: URLRequest, admittedBy gate: AgentSendGate) async -> (AgentPingResponse, Data)? {
        await gateHold.passIfArmed()
        guard gate.admit({ lock.withLock { startedChats += 1 } }) else { return nil }
        return await exchange(request)
    }

    func exchange(_ request: URLRequest) async -> (AgentPingResponse, Data) {
        switch request.url?.path {
        case "/v1/models": await modelHold.passIfArmed()
        case "/v1/chat/completions": await chatHold.passIfArmed()
        default: break
        }
        if delay > .zero { try? await Task.sleep(for: delay) }
        return lock.withLock {
            requests.append(request)
            let body = bodies.isEmpty ? Data() : bodies.removeFirst()
            return (queue.isEmpty ? .http(200, retryAfter: nil) : queue.removeFirst(), body)
        }
    }
}

private final class Parking: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var held: CheckedContinuation<Void, Never>?
    private var isHeld = false
    private var released = false

    func arm() { lock.withLock { armed = true; released = false; isHeld = false } }

    func passIfArmed() async {
        let parks = lock.withLock { () -> Bool in
            guard armed else { return false }
            armed = false
            return true
        }
        guard parks else { return }
        await withCheckedContinuation { (parked: CheckedContinuation<Void, Never>) in
            let go = lock.withLock { () -> Bool in
                if released { return true }
                held = parked
                isHeld = true
                return false
            }
            if go { parked.resume() }
        }
    }

    func waitUntilHeld(limit: Duration = .seconds(10)) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while clock.now < deadline {
            if lock.withLock({ isHeld }) { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return lock.withLock { isHeld }
    }

    func release() {
        let parked = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            armed = false
            released = true
            defer { held = nil }
            return held
        }
        parked?.resume()
    }
}

private final class TurnPause: @unchecked Sendable {
    let point: APIKeyConversation.TurnPoint
    let parking = Parking()
    init(_ point: APIKeyConversation.TurnPoint) { self.point = point }
    var hook: @Sendable (APIKeyConversation.TurnPoint) async -> Void {
        { [self] reached in if reached == point { await parking.passIfArmed() } }
    }
}

@MainActor private final class SettingsTestChat {
    let connector: AgentConnector
    private let store: AgentKeyStore
    private let transport: AgentPingTransport
    private let defaults: UserDefaults
    private let pause: @Sendable (APIKeyConversation.TurnPoint) async -> Void
    private let fence = TestChatFence()
    private(set) var reply: String?
    private(set) var error: String?
    private(set) var outcome: Result<String, AgentConnectError>?

    init(connector: AgentConnector, store: AgentKeyStore, transport: AgentPingTransport, defaults: UserDefaults,
         pause: @escaping @Sendable (APIKeyConversation.TurnPoint) async -> Void = { _ in }) {
        self.connector = connector
        self.store = store
        self.transport = transport
        self.defaults = defaults
        self.pause = pause
    }

    func ask(_ text: String) -> Task<Void, Never> {
        let provider = connector.provider
        error = nil
        outcome = nil
        let ticket = fence.ticket(provider)
        let engine = APIKeyConversation(provider: provider, store: store, transport: transport, defaults: defaults,
                                        ticket: ticket, pause: pause)
        return Task { @MainActor in
            let result: Result<String, any Error>
            do { result = .success(try await engine.turn(prompt: text, history: [])) } catch { result = .failure(error) }
            outcome = result.mapError { ($0 as? APIKeyConversationError)?.reason ?? .unreadableReply }
            switch ticket.publication(of: result) {
            case .reply(let text): reply = text
            case .error(let message): error = message
            case .dropped: break
            }
        }
    }

    func disconnect() throws {
        fence.close(connector.provider)
        try connector.disconnect()
        reply = nil
        error = nil
    }
}

private struct FailingStore: AgentKeyStore {
    func save(_ key: APIKey, for provider: AgentProvider) throws(AgentConnectError) { throw .keychainLocked }
    func read(_ provider: AgentProvider) throws(AgentConnectError) -> APIKey? { nil }
    func delete(_ provider: AgentProvider) throws(AgentConnectError) {}
}

private final class FakeKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private var allowed = true
    private(set) var violations: [String] = []
    private(set) var calledCount = 0
    var lockedStatus: OSStatus?
    var failing: [String: OSStatus] = [:]
    var count: Int { lock.withLock { items.count } }
    var switchRestored: Bool { lock.withLock { allowed } }

    var toggle: InteractionSwitch {
        InteractionSwitch(get: { [self] in lock.withLock { allowed } }, set: { [self] value in lock.withLock { allowed = value }; return true })
    }
    var calls: KeychainCalls {
        KeychainCalls(add: { [self] query in
            record("add", query)
            if let lockedStatus { return lockedStatus }
            if let status = failing["add"] { return status }
            guard let data = query[kSecValueData as String] as? Data else { return errSecParam }
            return lock.withLock { () -> OSStatus in
                let id = Self.id(query)
                guard items[id] == nil else { return errSecDuplicateItem }
                items[id] = data
                return errSecSuccess
            }
        }, update: { [self] query, attributes in
            record("update", query)
            if let lockedStatus { return lockedStatus }
            if let status = failing["update"] { return status }
            guard let data = attributes[kSecValueData as String] as? Data else { return errSecParam }
            return lock.withLock { () -> OSStatus in
                let id = Self.id(query)
                guard items[id] != nil else { return errSecItemNotFound }
                items[id] = data
                return errSecSuccess
            }
        }, delete: { [self] query in
            record("delete", query)
            if let lockedStatus { return lockedStatus }
            if let status = failing["delete"] { return status }
            return lock.withLock { items.removeValue(forKey: Self.id(query)) == nil ? errSecItemNotFound : errSecSuccess }
        }, copy: { [self] query in
            record("copy", query)
            if let lockedStatus { return (lockedStatus, nil) }
            return lock.withLock { items[Self.id(query)].map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil) }
        })
    }

    private func record(_ label: String, _ query: [String: Any]) {
        lock.withLock {
            calledCount += 1
            if allowed { violations.append("\(label) with interaction on") }
            if (query[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed != true {
                violations.append("\(label) without a quiet context")
            }
        }
    }
    private static func id(_ query: [String: Any]) -> String {
        "\(query[kSecAttrService as String] ?? "")/\(query[kSecAttrAccount as String] ?? "")"
    }
}
