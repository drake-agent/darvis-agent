import Foundation
import DarvisCore
import DarvisHost

private actor FakeSessionEngine {
    private var sessions: [UUID: [String]] = [:]
    private var failNext = false
    let name: String
    init(name: String) { self.name = name }

    func failBeforeOutput() { failNext = true }

    func turn(_ key: UUID, _ prompt: String, _ history: [ConversationMessage], _ catchUp: [ConversationMessage] = []) throws -> String {
        if failNext { failNext = false; throw CheckError.failed("\(name) failed before output") }
        var known = (sessions[key] ?? history.map(\.text)) + (sessions[key] == nil ? [] : catchUp.map(\.text))
        let answer = "\(name):\(prompt)"
        known += [prompt, answer]
        sessions[key] = known
        return answer
    }

    func sessionCount() -> Int { sessions.count }
    private(set) var calls = 0
    func counted() { calls += 1 }
    func knows(_ text: String, inSessionThatAnswered answer: String) -> Bool {
        sessions.values.contains { $0.contains(answer) && $0.contains(text) }
    }
}

extension SelfTest {
    static func guestChainCheck() async throws {
        let codex = FakeSessionEngine(name: "gpt"), claude = FakeSessionEngine(name: "claude")
        let engines: [ModelPreferences.Conversation: GuestConversation.SessionEngine] = [
            .gpt: { key, prompt, history, catchUp, accepted, _ in let answer = try await codex.turn(key, prompt, history, catchUp.messages); accepted(); return answer },
            .claude: { key, prompt, history, catchUp, accepted, _ in let answer = try await claude.turn(key, prompt, history, catchUp.messages); accepted(); return answer }]
        let both = AgentAvailability(codexInstalled: true, claudeInstalled: true, codexLoggedIn: true, claudeLoggedIn: true)
        let chain = UUID()
        var history: [ConversationMessage] = []
        func ask(_ prompt: String, preferred: [ModelPreferences.Conversation], explicit: Bool,
                 engines: [ModelPreferences.Conversation: GuestConversation.SessionEngine]) async throws -> String {
            let turnID = UUID()
            let answer = try await GuestConversation.chainTurn(chain: chain, turnID: turnID, prompt: prompt, history: history, preferred: preferred,
                                                               explicitChoice: explicit, engines: engines, availability: both, onDelta: { _ in })
            history += [.init(role: .user, text: prompt), .init(id: turnID, role: .assistant, text: answer)]
            return answer
        }
        _ = try await ask("A", preferred: [.claude], explicit: false, engines: [.claude: engines[.claude]!])
        _ = try await ask("B", preferred: [.gpt, .claude], explicit: true, engines: engines)
        await codex.failBeforeOutput()
        let c = try await ask("C", preferred: [.gpt, .claude], explicit: true, engines: engines)
        let claudeSawB = await claude.knows("gpt:B", inSessionThatAnswered: c)
        try require(c == "claude:C" && claudeSawB, "Codex → Claude fallback: Claude's session has seen turn B that GPT answered")

        _ = try await ask("D", preferred: [.claude, .gpt], explicit: true, engines: engines)
        await claude.failBeforeOutput()
        let e = try await ask("E", preferred: [.claude, .gpt], explicit: true, engines: engines)
        let gptSawD = await codex.knows("claude:D", inSessionThatAnswered: e)
        try require(e == "gpt:E" && gptSawD, "Claude → Codex fallback: GPT's session has seen turn D that Claude answered")

        let pinned = UUID()
        var pinnedHistory: [ConversationMessage] = []
        func askPinned(_ prompt: String, preferred: [ModelPreferences.Conversation], explicit: Bool = false,
                       engines: [ModelPreferences.Conversation: GuestConversation.SessionEngine]) async throws -> String {
            let turnID = UUID()
            let answer = try await GuestConversation.chainTurn(chain: pinned, turnID: turnID, prompt: prompt, history: pinnedHistory, preferred: preferred,
                                                               explicitChoice: explicit, engines: engines, availability: both, onDelta: { _ in })
            pinnedHistory += [.init(role: .user, text: prompt), .init(id: turnID, role: .assistant, text: answer)]
            return answer
        }
        _ = try await askPinned("P1", preferred: [.claude], engines: [.claude: engines[.claude]!])
        let p2 = try await askPinned("P2", preferred: [.gpt, .claude], engines: engines)
        try require(p2 == "claude:P2", "an existing chain keeps the engine that started it after Codex is added")
        let fresh = try await GuestConversation.chainTurn(chain: UUID(), prompt: "N1", history: [], preferred: [.gpt, .claude],
                                                          explicitChoice: false, engines: engines, availability: both, onDelta: { _ in })
        try require(fresh == "gpt:N1", "a new chain uses the new automatic pick")
        let p3 = try await askPinned("P3", preferred: [.gpt, .claude], explicit: true, engines: engines)
        let gptSawP2 = await codex.knows("claude:P2", inSessionThatAnswered: p3)
        try require(p3 == "gpt:P3" && gptSawP2, "an explicit choice switches the existing chain, and GPT has seen the Claude turns")
        print("PASS: guest chain history across engines and pinning")
    }
}

private final class ScriptedDS4Transport: DS4Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String?] = []
    func queue(_ answer: String?) { lock.withLock { answers.append(answer) } }
    func lines(body: Data) -> AsyncThrowingStream<String, Error> {
        let next = lock.withLock { answers.isEmpty ? nil : answers.removeFirst() }
        return AsyncThrowingStream { continuation in
            guard let next else { continuation.finish(throwing: DS4Failure.response); return }
            let value: [String: Any] = ["choices": [["delta": ["content": next]]]]
            let line = "data: " + String(decoding: (try? JSONSerialization.data(withJSONObject: value)) ?? Data(), as: UTF8.self)
            continuation.yield(line)
            continuation.yield("data: [DONE]")
            continuation.finish()
        }
    }
}

extension SelfTest {
    static func alexChainCheck() async throws {
        let codex = FakeSessionEngine(name: "gpt"), claude = FakeSessionEngine(name: "claude")
        let gpt: GuestConversation.SessionEngine = { key, prompt, history, catchUp, accepted, _ in let answer = try await codex.turn(key, prompt, history, catchUp.messages); accepted(); return answer }
        let claudeEngine: GuestConversation.SessionEngine = { key, prompt, history, catchUp, accepted, _ in let answer = try await claude.turn(key, prompt, history, catchUp.messages); accepted(); return answer }
        let transport = ScriptedDS4Transport()
        let ds4 = DS4Conversation(transport: transport)
        let ledger = ConversationChainLedger()
        var failures: [String] = []
        func check(_ ok: Bool, _ label: String) {
            print((ok ? "PASS: " : "FAIL: ") + label)
            if !ok { failures.append(label) }
        }

        func run(_ chain: UUID, _ history: inout [ConversationMessage], _ prompt: String, _ choice: ModelPreferences.Conversation) async throws -> String {
            let turnID = UUID()
            let answer = try await AlexConversation.turn(chain: chain, turnID: turnID, prompt: prompt, history: history, choice: choice,
                                                          gpt: gpt, claude: claudeEngine, ds4: ds4, ledger: ledger, onDelta: { _ in })
            history += [.init(role: .user, text: prompt), .init(id: turnID, role: .assistant, text: answer)]
            return answer
        }

        let normal = UUID()
        var normalHistory: [ConversationMessage] = []
        for index in 1...5 { _ = try await run(normal, &normalHistory, "n\(index)", .gpt) }
        let codexSessions = await codex.sessionCount()
        check(codexSessions == 1, "5 normal GPT turns reuse one session")
        var claudeNormal: [ConversationMessage] = []
        let claudeChain = UUID()
        for index in 1...5 { _ = try await run(claudeChain, &claudeNormal, "c\(index)", .claude) }
        let claudeSessions = await claude.sessionCount()
        check(claudeSessions == 1, "5 normal Claude turns reuse one session")

        let first = UUID()
        var history: [ConversationMessage] = []
        _ = try await run(first, &history, "A", .claude)
        await claude.failBeforeOutput()
        let b = try await run(first, &history, "B", .claude)
        let claudeSessionsBefore = await claude.sessionCount()
        let c = try await run(first, &history, "C", .claude)
        let claudeSawB = await claude.knows(b, inSessionThatAnswered: c)
        check(b == "gpt:B" && c == "claude:C" && claudeSawB, "Claude→GPT→Claude: Claude has seen the turn GPT answered")
        let afterCatchUp = await claude.sessionCount()
        check(afterCatchUp == claudeSessionsBefore, "the catch-up kept Claude's session (no new session)")
        let d = try await run(first, &history, "D", .claude)
        let afterD = await claude.sessionCount(), dSawC = await claude.knows("claude:C", inSessionThatAnswered: d)
        check(afterD == claudeSessionsBefore && dSawC,
                    "after catching up, the next normal turn reuses the same session")

        let second = UUID()
        var secondHistory: [ConversationMessage] = []
        _ = try await run(second, &secondHistory, "G1", .gpt)
        let g2 = try await run(second, &secondHistory, "G2", .claude)
        let g3 = try await run(second, &secondHistory, "G3", .gpt)
        let gptSawG2 = await codex.knows(g2, inSessionThatAnswered: g3)
        check(g2 == "claude:G2" && gptSawG2, "GPT→Claude→GPT: GPT has seen the turn Claude answered")

        let third = UUID()
        var thirdHistory: [ConversationMessage] = []
        _ = try await run(third, &thirdHistory, "L1", .gpt)
        await codex.failBeforeOutput()
        transport.queue("ds4:L2")
        let l2 = try await run(third, &thirdHistory, "L2", .gpt)
        let l3 = try await run(third, &thirdHistory, "L3", .gpt)
        let lunaSawL2 = await codex.knows(l2, inSessionThatAnswered: l3)
        check(l2 == "ds4:L2" && l3 == "gpt:L3" && lunaSawL2, "ChatGPT→DS4→ChatGPT: ChatGPT has seen the turn DS4 answered")
        if let failure = failures.first { throw CheckError.failed(failure) }
        print("PASS: Alex's build catches engines up after a fallback; normal turns keep one session")
    }
}
