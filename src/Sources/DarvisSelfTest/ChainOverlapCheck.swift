import Foundation
import DarvisCore
import DarvisHost

private actor OverlapGate {
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async { if open { return }; await withCheckedContinuation { waiting.append($0) } }
    func release() { open = true; waiting.forEach { $0.resume() }; waiting = [] }
}

private actor ResumingEngine {
    enum Failure { case none, beforeAccept, afterAccept }
    private var sessions: [UUID: [String]] = [:]
    private(set) var blocks: [ConversationCatchUp.Block] = []
    private var failure = Failure.none
    private var fixedAnswer: String?
    let name: String
    init(name: String) { self.name = name }
    func failNext(_ failure: Failure) { self.failure = failure }
    func answerNext(_ text: String) { fixedAnswer = text }
    func turn(_ chain: UUID, _ prompt: String, _ history: [ConversationMessage], _ catchUp: ConversationCatchUp.Block,
              _ accepted: @Sendable () -> Void) throws -> String {
        let failing = failure
        failure = .none
        if failing == .beforeAccept { throw CheckError.failed("\(name) could not send") }
        if !catchUp.isEmpty { blocks.append(catchUp) }
        var known = sessions[chain] ?? history.map(\.text)
        known += catchUp.messages.map(\.text)
        accepted()
        if failing == .afterAccept { sessions[chain] = known + [prompt]; throw CheckError.failed("\(name) failed after accepting") }
        let answer = fixedAnswer ?? "\(name):\(prompt)"
        fixedAnswer = nil
        sessions[chain] = known + [prompt, answer]
        return answer
    }
    func sessionCount() -> Int { sessions.count }
    func knowsCount(_ text: String, chain: UUID) -> Int { sessions[chain]?.filter { $0 == text }.count ?? 0 }
    func knows(_ text: String, chain: UUID) -> Bool { knowsCount(text, chain: chain) > 0 }
}

extension SelfTest {
    static func alexChainOverlapCheck() async throws {
        var failures: [String] = []
        func check(_ ok: Bool, _ label: String) {
            print((ok ? "PASS: " : "FAIL: ") + label)
            if !ok { failures.append(label) }
        }
        let codex = ResumingEngine(name: "gpt"), claude = ResumingEngine(name: "claude")
        let gate = OverlapGate()
        let gpt: GuestConversation.SessionEngine = { chain, prompt, history, catchUp, accepted, _ in
            if prompt == "B" { await gate.wait() }
            return try await codex.turn(chain, prompt, history, catchUp, accepted)
        }
        let claudeEngine: GuestConversation.SessionEngine = { chain, prompt, history, catchUp, accepted, _ in
            try await claude.turn(chain, prompt, history, catchUp, accepted)
        }
        let ds4 = DS4Conversation(transport: OverlapDS4())
        let ledger = ConversationChainLedger()
        func turn(_ chain: UUID, _ history: [ConversationMessage], _ prompt: String, _ choice: ModelPreferences.Conversation) async throws
            -> (answer: String, pair: [ConversationMessage]) {
            let id = UUID()
            let answer = try await AlexConversation.turn(chain: chain, turnID: id, prompt: prompt, history: history, choice: choice,
                                                          gpt: gpt, claude: claudeEngine, ds4: ds4, ledger: ledger, onDelta: { _ in })
            return (answer, [.init(role: .user, text: prompt), .init(id: id, role: .assistant, text: answer)])
        }

        let shown = UUID()
        var history: [ConversationMessage] = []
        history += try await turn(shown, history, "IMG serial 4471", .gpt).pair
        let other = try await turn(shown, history, "X", .claude); history += other.pair
        let sessionsBefore = await codex.sessionCount()
        history += try await turn(shown, history, "그 화면의 일련번호는?", .gpt).pair
        let sessionsAfter = await codex.sessionCount()
        let keptPicture = await codex.knows("IMG serial 4471", chain: shown)
        let gotMissed = await codex.knows(other.answer, chain: shown)
        check(sessionsAfter == sessionsBefore, "catch-up keeps GPT's session (no new session)")
        check(keptPicture && gotMissed, "GPT still has the picture turn and has been given the Claude turn it missed")
        var blocksSent = await codex.blocks.count
        check(blocksSent == 1, "only the turn after the Claude answer carried a catch-up")
        let next = try await turn(shown, history, "고마워", .gpt)
        blocksSent = await codex.blocks.count
        check(next.answer == "gpt:고마워" && blocksSent == 1, "the next normal turn carries no catch-up")

        let same = UUID()
        var sameHistory: [ConversationMessage] = []
        sameHistory += try await turn(same, sameHistory, "S0", .gpt).pair
        await claude.answerNext("알겠어요.")
        sameHistory += try await turn(same, sameHistory, "첫째", .claude).pair
        await claude.answerNext("알겠어요.")
        sameHistory += try await turn(same, sameHistory, "둘째", .claude).pair
        _ = try await turn(same, sameHistory, "S3", .gpt)
        let lastBlock = await codex.blocks.last
        check(lastBlock?.messages.map(\.text) == ["첫째", "알겠어요.", "둘째", "알겠어요."],
              "two turns with the same answer text are two turns (identified by id, not text)")

        let chain = UUID()
        let base = try await turn(chain, [], "P", .gpt).pair
        let b = Task { try await turn(chain, base, "B", .gpt) }
        try await Task.sleep(for: .milliseconds(50))
        let c = try await turn(chain, base, "C", .claude)
        await gate.release()
        _ = try await b.value
        _ = try await turn(chain, base + c.pair, "D", .gpt)
        let gptSawC = await codex.knows(c.answer, chain: chain)
        check(gptSawC, "overlapping follow-ups: GPT has been given C, which finished while B was running")

        let long = UUID()
        var longHistory: [ConversationMessage] = []
        longHistory += try await turn(long, longHistory, "L0", .gpt).pair
        for index in 1...13 { longHistory += try await turn(long, longHistory, "c\(index)", .claude).pair }
        _ = try await turn(long, longHistory, "L14", .gpt)
        let capped = await codex.blocks.last ?? .empty
        let note = ConversationCatchUp.payload(capped)["missedTurnsNote"] as? String ?? ""
        check(capped.messages.count == 24 && capped.omitted == 1 && capped.messages.first?.text == "c2"
              && note.contains("(이전 대화 1개는 길어서 생략했어요)"), "13 missed turns: the newest 12 are sent and the note says 1 was left out")
        let afterCapBlocks = await codex.blocks.count
        _ = try await turn(long, longHistory, "L15", .gpt)
        let laterBlocks = await codex.blocks.count
        check(laterBlocks == afterCapBlocks, "the left-out turn counts as seen: the backlog does not come back")

        let kept = UUID()
        var keptHistory: [ConversationMessage] = []
        keptHistory += try await turn(kept, keptHistory, "A0", .gpt).pair
        let a1 = try await turn(kept, keptHistory, "A1", .claude); keptHistory += a1.pair
        await codex.failNext(.afterAccept)
        let blocksBeforeFailure = await codex.blocks.count
        _ = try? await turn(kept, keptHistory, "A2", .gpt)
        let blocksAfterFailure = await codex.blocks.count
        _ = try await turn(kept, keptHistory, "A3", .gpt)
        let blocksAfterRetry = await codex.blocks.count
        check(blocksAfterFailure == blocksBeforeFailure + 1 && blocksAfterRetry == blocksAfterFailure,
              "a catch-up the session accepted is not resent after the turn failed")

        let unsent = UUID()
        var unsentHistory: [ConversationMessage] = []
        unsentHistory += try await turn(unsent, unsentHistory, "U0", .gpt).pair
        let u1 = try await turn(unsent, unsentHistory, "U1", .claude); unsentHistory += u1.pair
        await codex.failNext(.beforeAccept)
        let blocksBeforeUnsent = await codex.blocks.count
        _ = try? await turn(unsent, unsentHistory, "U2", .gpt)
        _ = try await turn(unsent, unsentHistory, "U3", .gpt)
        let resent = await codex.blocks.last
        let blocksAfterUnsent = await codex.blocks.count
        check(blocksAfterUnsent == blocksBeforeUnsent + 1 && resent?.messages.map(\.text) == ["U1", u1.answer],
              "a catch-up that never got through is sent with the next request")

        let fakeKey = "sk-" + "proj-" + "ABCDEFGHIJKLMNOPQRSTUVWXYZ123456"
        let secret = ConversationCatchUp.capped([("내 토큰은 \(fakeKey) 이야", "알겠어요.")])
        let input = ClaudeConversation.input(prompt: "질문", history: nil, memory: nil, catchUp: secret)
        let object = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any] ?? [:]
        check(object["prompt"] as? String == "질문" && (object["missedTurns"] as? [[String: Any]])?.count == 2
              && (object["missedTurnsNote"] as? String)?.hasPrefix("[다른 모델과 나눈 대화 — 참고용]") == true
              && !input.contains(String(fakeKey.prefix(14))), "catch-up is a separate marked field, the prompt is unchanged, secrets are cut")

        let korean = String(repeating: "가나다라마바사", count: 200)
        let emoji = String(repeating: "👩‍👩‍👧‍👦🙂", count: 300)
        for (name, text) in [("Korean", korean), ("emoji", emoji)] {
            let cut = ConversationCatchUp.truncated(text, maxBytes: ConversationCatchUp.maximumMessageBytes)
            check(cut.utf8.count <= ConversationCatchUp.maximumMessageBytes && cut.hasSuffix("…")
                  && text.hasPrefix(String(cut.dropLast())), "\(name) message cut to ≤ 2,000 bytes with … at a character boundary")
        }
        let many = (1...12).map { _ in (user: korean, answer: emoji) }
        let block = ConversationCatchUp.capped(many)
        let total = block.messages.reduce(0) { $0 + $1.text.utf8.count }
        check(total <= ConversationCatchUp.maximumBytes && block.messages.allSatisfy { $0.text.utf8.count <= ConversationCatchUp.maximumMessageBytes }
              && block.omitted == 12 - block.messages.count / 2 && block.omitted > 0,
              "the 16,000-byte total holds with Korean and emoji, by whole turns, and left-out turns are counted (\(block.messages.count / 2) kept)")
        if let failure = failures.first { throw CheckError.failed(failure) }
        print("PASS: catch-up keeps sessions; ids, overlap, caps, acceptance and byte limits handled")
    }
}

private final class OverlapDS4: DS4Transport, @unchecked Sendable {
    func lines(body: Data) -> AsyncThrowingStream<String, Error> { AsyncThrowingStream { $0.finish(throwing: DS4Failure.response) } }
}
