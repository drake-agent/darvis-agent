import Foundation
import DarvisCore
import DarvisHost

func conversationResponderRows() async throws {
    let suite = "app.darvis.selftest.responder.\(UUID().uuidString)"
    guard let defaults = ScratchDefaults.suite(suite) else { throw CheckError.failed("defaults suite") }
    defer { ScratchDefaults.discard(suite) }
    let choices = ConversationModelChoice(defaults: defaults)
    let keyStore = MemoryAgentKeyStore()
    func responder(gpt: FakeSessionEngine?, claude: FakeSessionEngine?, ds4: DS4Conversation = DS4Conversation(transport: ResponderDS4Transport([])))
        -> ConversationResponder {
        ConversationResponder(guest: false,
                              engines: .init(codex: gpt, claude: claude, antigravity: nil, ds4: ds4, darvisSelf: nil),
                              engineChoices: choices,
                              keyEngine: { APIKeyConversation(provider: $0, store: keyStore, transport: MockPingTransport()) },
                              records: { [] }, autoRoute: { false }, selfEnabled: { false })
    }
    func turn(_ responder: ConversationResponder, _ prompt: String, chain: UUID, history: [ConversationMessage] = [],
              turnID: UUID = UUID(), named: ConversationEngine? = nil,
              deltas: DeltaLog = DeltaLog(),
              onFirstDelta: (@Sendable () async -> Void)? = nil) async throws -> (text: String, answered: String?) {
        let answer = ConversationAnswer()
        let text = try await ConversationAnswer.$current.withValue(answer) {
            try await ConversationTurn.$turnEngine.withValue(named) {
                try await ConversationTurn.$id.withValue(turnID) {
                    try await responder.respond(prompt: prompt, context: history, chain: chain) { delta in
                        let first = await deltas.add(delta)
                        if first, let onFirstDelta { await onFirstDelta() }
                    }
                }
            }
        }
        return (text, answer.source?.model)
    }

    do {
        let claude = FakeSessionEngine(name: "claude") { $0 == "A" ? .hold("A 답") : .answer("B 답") }
        let gpt = FakeSessionEngine(name: "gpt") { _ in .answer("gpt 답") }
        let chain = UUID()
        choices.choose(.claude, for: chain)
        let subject = responder(gpt: gpt, claude: claude)
        let a = Task { try await turn(subject, "A", chain: chain) }
        defer { a.cancel() }
        try await waitUntil("A holds claude") { await claude.started.contains("A") }
        let bDone = ResultBox<(text: String, answered: String?)>()
        let b = Task {
            do { await bDone.finish(.success(try await turn(subject, "B", chain: chain))) }
            catch { await bDone.finish(.failure(error)) }
        }
        defer { b.cancel() }
        try await waitUntil("B waits for claude") { await claude.waiting.contains("B") }
        b.cancel()
        let bExited = await waitUntilOrFalse { await bDone.result != nil }
        await claude.release()
        guard bExited, let bResult = await bDone.result else {
            throw CheckError.failed("responder: waiter B did not exit after cancel while A held claude")
        }
        let aText = try await a.value
        var bCancelled = false
        if case .failure(let error) = bResult { bCancelled = error is CancellationError }
        let started = await claude.started, gptCalls = await gpt.calls
        try require(bCancelled && aText.text == "A 답" && aText.answered == "claude" && started == ["A"] && gptCalls == 0,
                    "responder: waiter B cancelled during A -> B cancelled \(bCancelled), A \(aText), claude ran \(started), gpt \(gptCalls)")
    }

    do {
        let claudeOK = FakeSessionEngine(name: "claude") { _ in .answer("첫 클로드") }
        let claudeFail = FakeSessionEngine(name: "claude") { _ in .failAfterAccepted }
        let gpt = FakeSessionEngine(name: "gpt") { _ in .answer("gpt 답") }
        let chain = UUID()
        let t0 = UUID(), t1 = UUID()
        choices.choose(.claude, for: chain)
        _ = try await turn(responder(gpt: gpt, claude: claudeOK), "초기", chain: chain, turnID: t0)
        _ = try await turn(responder(gpt: gpt, claude: claudeOK), "중간", chain: chain, turnID: t1, named: .gpt)
        let history = [
            ConversationMessage(role: .user, text: "초기"),
            ConversationMessage(id: t0, role: .assistant, text: "첫 클로드"),
            ConversationMessage(role: .user, text: "중간"),
            ConversationMessage(id: t1, role: .assistant, text: "gpt 답"),
        ]
        try require(!ConversationChainLedger.shared.begin(chain: chain, engine: .claude, history: history).catchUp.isEmpty,
                    "responder: setup expects Claude to have unseen GPT catch-up before turn 2")
        let gptCallsBefore = await gpt.calls
        let deltas = DeltaLog()
        let result = try await turn(responder(gpt: gpt, claude: claudeFail), "질문", chain: chain, history: history, deltas: deltas)
        let acceptedInLedger = ConversationChainLedger.shared.begin(chain: chain, engine: .claude, history: history).catchUp.isEmpty
        let order = await claudeFail.events, gptCalls = await gpt.calls - gptCallsBefore, streamed = await deltas.values
        try require(result.text == "gpt 답" && result.answered == "gpt" && gptCalls == 1 && order == ["accepted", "failed"]
                    && acceptedInLedger && streamed == ["gpt 답"],
                    "responder: fail after onAccepted before a delta -> \(result), ledgerSeen \(acceptedInLedger), claude \(order), gpt \(gptCalls), deltas \(streamed)")
    }

    do {
        let claude = FakeSessionEngine(name: "claude") { _ in .answer("claude 답") }
        let gpt = FakeSessionEngine(name: "gpt") { _ in .answer("gpt 답") }
        let chain = UUID()
        let t0 = UUID(), t1 = UUID()
        choices.choose(.claude, for: chain)
        _ = try await turn(responder(gpt: gpt, claude: claude), "초기", chain: chain, turnID: t0)
        _ = try await turn(responder(gpt: gpt, claude: claude), "중간", chain: chain, turnID: t1, named: .gpt)
        let history = [
            ConversationMessage(role: .user, text: "초기"),
            ConversationMessage(id: t0, role: .assistant, text: "claude 답"),
            ConversationMessage(role: .user, text: "중간"),
            ConversationMessage(id: t1, role: .assistant, text: "gpt 답"),
        ]
        try require(!ConversationChainLedger.shared.begin(chain: chain, engine: .claude, history: history).catchUp.isEmpty,
                    "responder: setup expects Claude to have unseen GPT catch-up before successful turn")
        let acceptedBeforeFirstDelta = BoolBox()
        let result = try await turn(responder(gpt: gpt, claude: claude), "안녕", chain: chain, history: history) {
            if ConversationChainLedger.shared.begin(chain: chain, engine: .claude, history: history).catchUp.isEmpty {
                await acceptedBeforeFirstDelta.mark()
            }
        }
        let sawAccepted = await acceptedBeforeFirstDelta.value
        let order = await claude.events
        try require(result.text == "claude 답" && result.answered == "claude" && sawAccepted && order.suffix(3) == ["accepted", "delta", "done"],
                    "responder: onAccepted must hit ledger before first onDelta -> ledgerSeen \(sawAccepted), \(order)")
    }

    do {
        let calculate = try responderChunk(["tool_calls": [["index": 0, "id": "call_c", "function": ["name": "calculate", "arguments": "{\"expression\":\"2+2\"}"]]]])
        let transport = ResponderDS4Transport([.success([calculate, "data: [DONE]"]), .failure(DS4Failure.stream)])
        let gpt = FakeSessionEngine(name: "gpt") { _ in .answer("gpt 답") }
        let chain = UUID()
        choices.choose(.local, for: chain)
        var thrown: Error?
        do { _ = try await turn(responder(gpt: gpt, claude: nil, ds4: DS4Conversation(transport: transport)), "2+2?", chain: chain) }
        catch { thrown = error }
        let gptCalls = await gpt.calls
        try require(thrown is ConversationToolsRan && gptCalls == 0 && transport.count == 2,
                    "responder: DS4 fails after a tool -> \(String(describing: thrown)), gpt \(gptCalls), DS4 calls \(transport.count)")
    }

    do {
        let claude = FakeSessionEngine(name: "claude") { _ in .failBeforeAccepted }
        let gpt = FakeSessionEngine(name: "gpt") { _ in .answer("gpt 답") }
        let chain = UUID()
        choices.choose(.gpt, for: chain)
        var thrown: Error?
        do { _ = try await turn(responder(gpt: gpt, claude: claude), "클로드한테 물어봐", chain: chain, named: .claude) }
        catch { thrown = error }
        let claudeCalls = await claude.calls, gptCalls = await gpt.calls
        try require(thrown is FakeEngineFailure && claudeCalls == 1 && gptCalls == 0,
                    "responder: named engine failure -> \(String(describing: thrown)), claude \(claudeCalls), gpt \(gptCalls)")
    }

    do {
        let claude = FakeSessionEngine(name: "claude") { _ in .failAfterDelta("반쯤") }
        let gpt = FakeSessionEngine(name: "gpt") { _ in .answer("gpt 답") }
        let chain = UUID()
        choices.choose(.claude, for: chain)
        var thrown: Error?
        do { _ = try await turn(responder(gpt: gpt, claude: claude), "질문", chain: chain) }
        catch { thrown = error }
        let claudeCalls = await claude.calls, gptCalls = await gpt.calls
        try require(thrown is FakeEngineFailure && claudeCalls == 1 && gptCalls == 0,
                    "responder: picked engine fails after speaking -> \(String(describing: thrown)), claude \(claudeCalls), gpt \(gptCalls)")
    }
    print("PASS: conversation responder fake-engine rows")
}

private func waitUntil(_ label: String, _ condition: @Sendable () async -> Bool) async throws {
    if await waitUntilOrFalse(condition) { return }
    throw CheckError.failed("responder: timed out waiting: \(label)")
}

private func waitUntilOrFalse(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<400 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

private actor ResultBox<T: Sendable> {
    private(set) var result: Result<T, Error>?
    func finish(_ value: Result<T, Error>) { result = value }
}

private struct FakeEngineFailure: Error {}

private actor DeltaLog {
    private(set) var values: [String] = []
    func add(_ value: String) -> Bool {
        let first = values.isEmpty
        values.append(value)
        return first
    }
}

private actor BoolBox {
    private(set) var value = false
    func mark() { value = true }
}

private actor FakeSessionEngine: SessionConversationEngine {
    enum Script: Sendable { case answer(String), hold(String), failBeforeAccepted, failAfterAccepted, failAfterDelta(String) }
    let name: String
    let script: @Sendable (String) -> Script
    private(set) var calls = 0
    private(set) var waiting: [String] = []
    private(set) var started: [String] = []
    private(set) var events: [String] = []
    private var busy = false
    private var released = false

    init(name: String, script: @escaping @Sendable (String) -> Script) { self.name = name; self.script = script }

    func release() { released = true }

    func turn(chain: UUID, prompt: String, history: [ConversationMessage], effort: String, voice: Bool,
              catchUp: ConversationCatchUp.Block, model: String?, onAccepted: (@Sendable () -> Void)?,
              onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        calls += 1
        if busy {
            waiting.append(prompt)
            while busy { try await Task.sleep(for: .milliseconds(2)) }
        }
        try Task.checkCancellation()
        busy = true
        defer { busy = false }
        started.append(prompt)
        switch script(prompt) {
        case .answer(let text):
            onAccepted?(); events.append("accepted")
            await onDelta(text); events.append("delta")
            events.append("done")
            return text
        case .hold(let text):
            onAccepted?(); events.append("accepted")
            while !released { try await Task.sleep(for: .milliseconds(2)) }
            await onDelta(text); events.append("delta")
            events.append("done")
            return text
        case .failBeforeAccepted:
            events.append("failed")
            throw FakeEngineFailure()
        case .failAfterAccepted:
            onAccepted?(); events.append("accepted")
            events.append("failed")
            throw FakeEngineFailure()
        case .failAfterDelta(let text):
            onAccepted?(); events.append("accepted")
            await onDelta(text); events.append("delta")
            events.append("failed")
            throw FakeEngineFailure()
        }
    }

    func contextTokens(chain: UUID) -> Int? { nil }
}

private final class ResponderDS4Transport: DS4Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [Result<[String], Error>]
    private var sent = 0

    init(_ responses: [Result<[String], Error>]) { self.responses = responses }

    var count: Int { lock.withLock { sent } }

    func lines(body: Data) -> AsyncThrowingStream<String, Error> {
        let response: Result<[String], Error> = lock.withLock {
            sent += 1
            return responses.isEmpty ? .failure(DS4Failure.connection) : responses.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            switch response {
            case .success(let lines):
                for line in lines { continuation.yield(line) }
                continuation.finish()
            case .failure(let error): continuation.finish(throwing: error)
            }
        }
    }
}

private func responderChunk(_ delta: [String: Any]) throws -> String {
    let value: [String: Any] = ["choices": [["delta": delta]]]
    return "data: " + String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
}
