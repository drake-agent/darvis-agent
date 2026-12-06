import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func darvisSelfCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-self-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try darvisSelfRuleCases()
        try darvisSelfCheckpointCases()
        try await darvisSelfStoreCases(root)
        try await darvisSelfCoreCases(root)
        try await darvisSelfToolCases(root)
        try darvisSelfEngineCases()
        print("DARVIS SELF OK")
    }

    static let selfNow = Date(timeIntervalSince1970: 1_800_000_000)
    static let gpt = DarvisSelfPreset(engine: .gpt), claude = DarvisSelfPreset(engine: .claude, model: "opus", effort: "xhigh")

    static func usage(_ agent: UsageAgent, _ percent: Double, read: Date = selfNow, resets: Date? = nil) -> UsageReading {
        UsageReading(agent: agent, windows: [UsageWindow(id: "five_hour", minutes: 300, usedPercent: percent,
                                                         resetsAt: resets ?? selfNow.addingTimeInterval(3_600))], readAt: read)
    }

    static func generation(_ preset: DarvisSelfPreset, turns: Int = 1, idle: TimeInterval = 0, tokens: Int? = nil,
                           checkpoint: Int = 10_000) -> DarvisSelfGeneration {
        var value = DarvisSelfGeneration(number: 1, key: UUID(), preset: preset, startedAt: selfNow.addingTimeInterval(-7_200), reason: "처음")
        value.turns = turns
        value.lastTurnAt = selfNow.addingTimeInterval(-idle)
        value.contextTokens = tokens
        value.checkpointChars = checkpoint
        return value
    }

    final class SelfClock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ value: Date) { self.value = value }
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
    }

    final class SelfTurns: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [DarvisSelfMaterial.Turn] = []
        var turns: [DarvisSelfMaterial.Turn] { lock.withLock { value } }
        func add(_ turn: DarvisSelfMaterial.Turn) { lock.withLock { value.append(turn) } }
    }

    final class SelfUsage: @unchecked Sendable {
        private let lock = NSLock()
        private var value = PlanUsageSnapshot.empty
        var snapshot: PlanUsageSnapshot { lock.withLock { value } }
        func set(_ snapshot: PlanUsageSnapshot) { lock.withLock { value = snapshot } }
    }

    actor SelfEngines {
        struct Call: Sendable {
            let engine: DarvisSelfEngine; let preset: DarvisSelfPreset; let key: UUID; let prompt: String; let history: [ConversationMessage]
            var pictures = 0
            var catchUp: [ConversationMessage] = []
        }
        private(set) var calls: [Call] = []
        var failing: Set<DarvisSelfEngine> = []
        var failingModels: Set<String> = []
        func setFailingModels(_ models: Set<String>) { failingModels = models }
        var delay: UInt64 = 0
        func setFailing(_ engines: Set<DarvisSelfEngine>) { failing = engines }
        func setDelay(_ nanoseconds: UInt64) { delay = nanoseconds }
        func record(_ call: Call) throws -> String {
            calls.append(call)
            if failing.contains(call.engine) || call.preset.model.map(failingModels.contains) == true {
                throw DarvisError.transport("fake \(call.engine.rawValue) down")
            }
            return call.prompt == DarvisSelfCheckpoint.handOffPrompt ? "인계: Alex는 짧은 답을 좋아함" : "\(call.engine.rawValue) 답 \(calls.count)"
        }
        func engines() -> [DarvisSelfEngine: DarvisSelfCore.Engine] {
            var result: [DarvisSelfEngine: DarvisSelfCore.Engine] = [:]
            for engine in DarvisSelfEngine.allCases {
                result[engine] = { [self] preset, key, prompt, history, catchUp, accepted, onDelta in
                    let wait = await self.delay
                    if wait > 0 { try await Task.sleep(nanoseconds: wait) }
                    let text = try await self.record(.init(engine: engine, preset: preset, key: key, prompt: prompt, history: history,
                                                           pictures: ConversationTurn.attachments.count, catchUp: catchUp.messages))
                    accepted()
                    await onDelta(text)
                    return text
                }
            }
            return result
        }
    }

    static func darvisSelfRuleCases() throws {
        var state = DarvisSelfState(primary: gpt, fallbacks: [claude])
        let both: Set<DarvisSelfEngine> = [.gpt, .claude]
        let none = PlanUsageSnapshot.empty
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: both)
                    == .rollover(reason: "처음", preset: gpt, resetContext: false, handOff: false), "S1 a first turn starts generation 1 on the primary")
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: [.claude])
                    == .rollover(reason: "처음", preset: claude, resetContext: false, handOff: false), "S1 a missing engine is skipped at the start")
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: []) == .keep, "S1 no engine: nothing to start")
        state.generation = generation(gpt)
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: both) == .keep, "S1 a fresh warm session is kept")
        state.pending = DarvisSelfPending(reason: "요청", resetContext: true)
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: both)
                    == .rollover(reason: "요청", preset: gpt, resetContext: true, handOff: true), "S1 a pending request applies, with a hand-off")
        state.pending = nil
        let codexFull = PlanUsageSnapshot(readings: [usage(.codex, 97)])
        try require(DarvisSelfRules.decide(state, usage: codexFull, now: selfNow, available: both)
                    == .rollover(reason: "Codex 한도", preset: claude, resetContext: false, handOff: false), "S1 an engine at its limit moves to the next, without a hand-off")
        let bothFull = PlanUsageSnapshot(readings: [usage(.codex, 97), usage(.claude, 99)])
        try require(DarvisSelfRules.decide(state, usage: bothFull, now: selfNow, available: both) == .keep, "S1 every engine at its limit: keep (no pointless switch)")
        let stale = PlanUsageSnapshot(readings: [usage(.codex, 99, read: selfNow.addingTimeInterval(-3_600))])
        try require(DarvisSelfRules.decide(state, usage: stale, now: selfNow, available: both) == .keep, "S1 a stale read never counts as exhausted")
        let reset = PlanUsageSnapshot(readings: [usage(.codex, 99, resets: selfNow.addingTimeInterval(-60))])
        try require(DarvisSelfRules.decide(state, usage: reset, now: selfNow, available: both) == .keep, "S1 a window past its reset never counts")
        state.generation = generation(gpt, tokens: 130_000)
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: both)
                    == .rollover(reason: "문맥 가득", preset: gpt, resetContext: false, handOff: true), "S1 warm and past the budget: roll with a hand-off")
        state.generation = generation(gpt, tokens: 100_000)
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: both) == .keep, "S1 warm and under the budget: keep")
        state.generation = generation(gpt, idle: 2_000, tokens: 20_000, checkpoint: 10_000)
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: both)
                    == .rollover(reason: "캐시 식음", preset: gpt, resetContext: false, handOff: false), "S1 cold and bigger than 1.25 × checkpoint: restart from the checkpoint")
        state.generation = generation(gpt, idle: 2_000, tokens: 7_000, checkpoint: 10_000)
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: both) == .keep, "S1 cold but small: keep")
        state.generation = generation(gpt, idle: 2_000, tokens: nil, checkpoint: 0)
        state.generation?.bytes = 0
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: both) == .keep, "S1 no size known and nothing sent: keep")
        state.generation = generation(claude, idle: 60, tokens: 5_000)
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: both) == .keep, "S1 warm on a fallback: stay")
        state.generation = generation(claude, idle: 4_000, tokens: 5_000)
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: both)
                    == .rollover(reason: "앞 순서 모델로 돌아감", preset: gpt, resetContext: false, handOff: false), "S1 cold on a fallback with the primary free: back to it")
        try require(DarvisSelfRules.decide(state, usage: codexFull, now: selfNow, available: both) == .keep, "S1 the primary still at its limit: stay on the fallback")
        state.generation = generation(gpt)
        try require(DarvisSelfRules.decide(state, usage: none, now: selfNow, available: [.claude])
                    == .rollover(reason: "모델 설정 바뀜", preset: claude, resetContext: false, handOff: false), "S1 the running engine is gone: move, no hand-off")
        try require(DarvisSelfRules.budget(generation(gpt, checkpoint: 100_000)) == 140_000 && DarvisSelfRules.budget(generation(gpt)) == 120_000,
                    "S1 budget = max(120k, checkpoint + 80k)")
        try require(gpt.effort(base: "high") == "high" && claude.effort(base: "low") == "xhigh" && claude.effort(base: "max") == "max",
                    "S1 a preset effort holds unless the turn needs deeper")
        try require(DarvisSelfPreset(engine: .gpt, model: "  ", effort: "huge") == gpt, "S1 a blank model and an unknown effort are dropped")
        try require(DarvisSelfPreset.validModel("gpt-6-luna") && DarvisSelfPreset.validModel("claude-opus-5-5") && !DarvisSelfPreset.validModel("opus --resume x")
                    && !DarvisSelfPreset.validModel("모델") && !DarvisSelfPreset.validModel(String(repeating: "a", count: 81)), "S1 model names are plain ids only")
    }

    static func darvisSelfCheckpointCases() throws {
        var state = DarvisSelfState(primary: gpt)
        state.instructions = [DarvisSelfInstruction(text: "답은 짧게", createdAt: selfNow)]
        state.appendStory("### 1세대 인계\n릴리스 준비 중")
        let ids = (0..<60).map { _ in UUID() }
        let turns = (0..<60).map { DarvisSelfMaterial.Turn(id: ids[$0], at: selfNow.addingTimeInterval(Double($0) * 60), prompt: "질문 \($0) " + String(repeating: "가", count: 900),
                                                           answer: "답 \($0) " + String(repeating: "나", count: 1_400)) }
        let secret = "sk-proj-" + String(repeating: "Ab3", count: 16)
        let material = DarvisSelfMaterial(openWork: ["[작업 중] codex: 로그인 고치기 — 테스트 도는 중", "열쇠 OPENAI_API_KEY=\(secret)"],
                                          goals: ["릴리스 · active"], turns: turns)
        var gen = generation(gpt)
        gen.number = 3
        let messages = DarvisSelfCheckpoint.build(state, generation: gen, material: material)
        let head = messages.first?.text ?? ""
        try require(head.contains("3세대") && head.contains("로그인 고치기") && head.contains("릴리스 · active") && head.contains("답은 짧게")
                    && head.contains("릴리스 준비 중"), "S2 the checkpoint carries state, goals, instructions and story")
        try require(!messages.contains { $0.text.contains(secret) } && !messages.contains { SecretText.containsCredentials($0.text) },
                    "S2 no secret reaches the checkpoint")
        try require(DarvisSelfCheckpoint.chars(messages) <= DarvisSelfCheckpoint.totalChars + 200, "S2 the checkpoint stays in its budget")
        let pairs = (messages.count - 2) / 2
        try require(pairs >= DarvisSelfCheckpoint.recentMinimumPairs && pairs < 60, "S2 the newest turns fill the budget, older ones are left out")
        try require(messages.last?.id == ids[59] && messages.last?.role == .assistant, "S2 the newest turn is last and its answer carries the record id")
        try require(messages[2].text.contains("질문 \(60 - pairs)"), "S2 kept turns are in order, oldest first")
        var reset = gen
        reset.resetContext = true
        var cleared = state
        cleared.story = ""
        cleared.contextResetAt = selfNow.addingTimeInterval(58 * 60)
        let fresh = DarvisSelfCheckpoint.build(cleared, generation: reset, material: material)
        try require(!(fresh.first?.text.contains("릴리스 준비 중") ?? true) && fresh.first?.text.contains("답은 짧게") == true && fresh.count == 2 + 2 * 2,
                    "S2 a reset generation keeps state and instructions, drops the story and turns before it")
        let later = DarvisSelfCheckpoint.build(cleared, generation: gen, material: material)
        try require(later.count == 2 + 2 * 2, "S2 turns from before the last reset stay out of every later generation")
        cleared.contextResetTurn = ids[57]
        cleared.contextResetAt = selfNow.addingTimeInterval(59 * 60 - 0.25)
        let withResetTurn = DarvisSelfCheckpoint.build(cleared, generation: gen, material: material)
        try require(withResetTurn.count == 2 + 2 * 2 && withResetTurn[3].id == ids[57] && withResetTurn[5].id == ids[59],
                    "S2 after a reset only the reset turn and later turns are carried")
        var long = DarvisSelfState(primary: gpt)
        for index in 0..<40 { long.appendStory("### \(index)세대 인계\n" + String(repeating: "다", count: 400)) }
        try require(long.story.count <= DarvisSelfState.maximumStoryChars && long.story.contains("39세대"), "S2 the story keeps the newest notes within its cap")
    }

    static func darvisSelfStoreCases(_ root: URL) async throws {
        let file = root.appendingPathComponent("store/darvis-self.json")
        let store = DarvisSelfStore(file: file, defaultPrimary: gpt, defaultFallbacks: [claude])
        try await store.update { $0.generations = 1; $0.generation = generation(claude) }
        let mode = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue
        try require(mode == 0o600, "S3 the file is 0600")
        let reread = await DarvisSelfStore(file: file, defaultPrimary: gpt).current()
        try require(reread.generation?.preset == claude && reread.order == [gpt, claude] && reread.generations == 1, "S3 the state reads back after a relaunch")
        let bad = root.appendingPathComponent("bad/darvis-self.json")
        try FileManager.default.createDirectory(at: bad.deletingLastPathComponent(), withIntermediateDirectories: true)
        let garbage = Data("{\"version\": 9, \"oops\"".utf8)
        try garbage.write(to: bad)
        let damaged = DarvisSelfStore(file: bad, defaultPrimary: gpt)
        try await damaged.update { $0.generations = 5 }
        let unreadable = await damaged.unreadable, kept = await damaged.current().generations
        try require(unreadable && (try Data(contentsOf: bad)) == garbage && kept == 5,
                    "S3 an unreadable file is kept byte for byte; the run goes on in memory")
        do {
            try await damaged.update(strict: true) { $0.instructions.append(DarvisSelfInstruction(text: "답은 짧게", createdAt: selfNow)) }
            throw DarvisError.invalidRequest
        } catch DarvisError.unsupported(let message) where message == DarvisSelfStore.saveFailed {}
        let strictKept = await damaged.current().instructions.isEmpty
        try require(strictKept && (try Data(contentsOf: bad)) == garbage, "S3 a strict change on an unreadable file is refused and changes nothing")
        do {
            try await store.update { _ in throw DarvisError.invalidRequest }
            throw DarvisError.unsupported("S3 a throwing change must throw")
        } catch DarvisError.invalidRequest {}
        let unchanged = await store.current().generation?.preset
        try require(unchanged == claude, "S3 a throwing change changes nothing")
    }

    static func darvisSelfCoreCases(_ root: URL) async throws {
        let file = root.appendingPathComponent("core/darvis-self.json")
        let clock = SelfClock(selfNow), usageBox = SelfUsage(), fakes = SelfEngines(), turnsBox = SelfTurns()
        func core() -> DarvisSelfCore {
            DarvisSelfCore(store: DarvisSelfStore(file: file, defaultPrimary: gpt, defaultFallbacks: [claude]),
                           usage: { usageBox.snapshot }, material: { DarvisSelfMaterial(openWork: ["[작업 중] codex: 일"], turns: turnsBox.turns) },
                           now: { clock.now }, ledger: ConversationChainLedger())
        }
        var tokens: [DarvisSelfEngine: Int] = [.gpt: 30_000, .claude: 40_000]
        let reported = tokens
        let first = core()
        let engines = await fakes.engines()
        func turn(_ c: DarvisSelfCore, _ text: String, named: DarvisSelfEngine? = nil, screen: Bool = false, tokens: [DarvisSelfEngine: Int]? = nil,
                  id: UUID = UUID()) async throws -> String {
            let table = tokens ?? reported
            let created = clock.now
            let answer = try await c.turn(prompt: text, turnID: id, named: named, screen: screen, engines: engines,
                                          tokens: { engine, _ in table[engine] }, onDelta: { _ in })
            turnsBox.add(.init(id: id, at: created, prompt: text, answer: answer))
            return answer
        }
        let a1 = try await turn(first, "안녕")
        var calls = await fakes.calls
        let k1 = calls[0].key
        try require(a1.hasPrefix("gpt") && calls.count == 1 && calls[0].history.first?.text.contains("1세대") == true, "S4 the first turn starts generation 1 with the checkpoint")
        var state = await first.stateForTesting()
        try require(state.generation?.number == 1 && state.generation?.turns == 1 && state.generation?.contextTokens == 30_000
                    && (state.generation?.checkpointChars ?? 0) > 0, "S4 the turn is counted with the reported context size")
        clock.advance(60)
        _ = try await turn(first, "두 번째")
        calls = await fakes.calls
        try require(calls.count == 2 && calls[1].key == k1, "S4 the next turn stays in the same session")
        let changed = try await first.setOrder([claude, gpt])
        let queued = await first.stateForTesting().pending?.preset
        try require(changed.contains("다음 말부터") && queued == claude, "S4 a new order queues a new generation")
        clock.advance(60)
        let picture = PointingAttachment(number: 1, kind: .pointer, path: "/tmp/darvis-self-pointed.png", seconds: nil, screenRect: PointingRect(.zero))
        let a3 = try await ConversationTurn.$attachments.withValue([picture]) { try await turn(first, "세 번째") }
        calls = await fakes.calls
        try require(calls.count == 4 && calls[2].engine == .gpt && calls[2].key == k1 && calls[2].prompt == DarvisSelfCheckpoint.handOffPrompt,
                    "S4 the live session writes its hand-off note first")
        try require(calls[2].pictures == 0 && calls[3].pictures == 1, "S4 the hand-off never carries the turn's pictures")
        let k2 = calls[3].key
        state = await first.stateForTesting()
        try require(a3.hasPrefix("claude") && calls[3].engine == .claude && calls[3].preset == claude && k2 != k1 && state.generation?.number == 2
                    && state.pending == nil && state.story.contains("짧은 답") && calls[3].history.first?.text.contains("짧은 답") == true,
                    "S4 generation 2 runs on Claude from a checkpoint with the note")
        usageBox.set(PlanUsageSnapshot(readings: [usage(.claude, 99, read: clock.now)]))
        clock.advance(60)
        _ = try await turn(first, "네 번째")
        calls = await fakes.calls
        state = await first.stateForTesting()
        try require(calls.count == 5 && calls[4].engine == .gpt && calls[4].key != k2 && state.generation?.number == 3
                    && state.generation?.reason == "Claude 한도", "S4 an engine at its limit hands over to the next without a note")
        usageBox.set(.empty)
        await fakes.setFailing([.gpt])
        clock.advance(60)
        let a5 = try await turn(first, "다섯 번째")
        calls = await fakes.calls
        let stillThree = await first.stateForTesting().generation?.number
        try require(a5.hasPrefix("claude") && calls.suffix(2).map(\.engine) == [.gpt, .claude] && Set(calls.suffix(2).map(\.key)).count == 1
                    && stillThree == 3, "S4 a failing engine falls back within the generation")
        await fakes.setFailing([])
        let savedOrder = await first.stateForTesting().order
        _ = try await first.setOrder([DarvisSelfPreset(engine: .gpt, model: "gpt-typo"), gpt, claude])
        await fakes.setFailingModels(["gpt-typo"])
        clock.advance(60)
        _ = try await turn(first, "오타 모델")
        let typo = await fakes.calls.suffix(2)
        try require(typo.map(\.preset) == [DarvisSelfPreset(engine: .gpt, model: "gpt-typo"), gpt] && Set(typo.map(\.key)).count == 1,
                    "S4 a second model of the same engine is tried after the first fails")
        await fakes.setFailingModels([])
        _ = try await first.setOrder(savedOrder)
        clock.advance(60)
        _ = try await turn(first, "순서 되돌림")
        await fakes.setFailing([.gpt])
        do {
            _ = try await turn(first, "코덱스한테", named: .gpt)
            throw DarvisError.unsupported("S4 a named turn must not fall back")
        } catch DarvisError.transport {}
        await fakes.setFailing([])
        let pointedScreen = ConversationTurn.$attachments.withValue([picture]) { DarvisSelfCore.isScreenTurn("이거 뭐야 [이미지 1]") }
        try require(pointedScreen && !DarvisSelfCore.isScreenTurn("이거 뭐야") && DarvisSelfCore.isScreenTurn("크롬 열어 줘"),
                    "S4 a pointed turn counts as screen work even when its words do not")
        for chat in ["크롬이랑 사파리 차이가 뭐야?", "사이트 하나 추천해 줘", "앱 개발 어렵나요?", "크롬에서 시크릿 모드가 뭐야?", "크롬 탭 전환 단축키가 뭐야?"] {
            try require(!DarvisSelfCore.isScreenTurn(chat), "S4 naming an app alone is not screen work: \(chat)")
        }
        for work in ["지금 화면에 뭐 떠 있어?", "크롬에서 유튜브 검색해 줘", "사파리 탭 정리해 줘", "그 창 닫아 줘", "크롬 탭 전환해 줘", "사파리 탭 정리 좀 해 줘", "open safari"] {
            try require(DarvisSelfCore.isScreenTurn(work), "S4 asking to look at or work an app is screen work: \(work)")
        }
        let generationBefore = await first.stateForTesting().generation
        _ = try await turn(first, "크롬 열어서 탭 정리해 줘", screen: true)
        let screenCall = await fakes.calls.last
        let generationAfter = await first.stateForTesting().generation
        try require(screenCall?.preset == DarvisSelfCore.screenPreset && screenCall?.key == generationBefore?.key
                    && generationAfter?.number == generationBefore?.number, "S4 a screen turn runs on Codex Sol in the same generation")
        let solStatus = await first.statusText()
        try require(solStatus.contains("마지막 답한 모델: " + DarvisSelfCore.screenPreset.title), "S4 본체 상태 names the model that answered the screen turn")
        _ = try await turn(first, "고마워")
        let chatPreset = await fakes.calls.last?.preset
        try require(chatPreset == generationBefore?.preset, "S4 the next plain turn is back on the generation's model")
        let chatStatus = await first.statusText()
        try require(generationBefore.map { chatStatus.contains("마지막 답한 모델: " + $0.preset.title) } == true,
                    "S4 본체 상태 moves back to the generation's model after a plain turn")
        await fakes.setFailingModels(["gpt-6.2-sol"])
        let screenFallback = try await turn(first, "화면 봐 줘", screen: true)
        let fallbackCalls = await fakes.calls.suffix(2)
        try require(!screenFallback.isEmpty && fallbackCalls.first?.preset == DarvisSelfCore.screenPreset
                    && fallbackCalls.last?.preset == generationBefore?.preset, "S4 Sol failing before it speaks falls back to the usual order")
        await fakes.setFailingModels([])
        _ = try await turn(first, "코덱스한테 화면", named: .gpt, screen: true)
        let namedScreen = await fakes.calls.last?.preset
        try require(namedScreen?.model != DarvisSelfCore.screenPreset.model, "S4 a named turn keeps the named engine's preset even for screen work")
        let named = try await turn(first, "클로드한테", named: .claude)
        let namedPreset = await fakes.calls.last?.preset
        try require(named.hasPrefix("claude") && namedPreset == claude, "S4 a named turn uses that engine's preset")
        tokens[.gpt] = 150_000
        tokens[.claude] = 150_000
        clock.advance(30)
        _ = try await turn(first, "큰 문맥", tokens: tokens)
        clock.advance(30)
        let before = await fakes.calls.count
        _ = try await turn(first, "그다음")
        calls = await fakes.calls
        let fullReason = await first.stateForTesting().generation?.reason
        try require(calls.count == before + 2 && calls[before].prompt == DarvisSelfCheckpoint.handOffPrompt
                    && fullReason == "문맥 가득", "S4 a full context rolls over with a hand-off")
        _ = try await first.requestRollover(reason: "새로 시작", resetContext: true)
        let second = core()
        let keyBefore = await second.stateForTesting().generation?.key
        clock.advance(30)
        let beforeRelaunch = await fakes.calls.count
        let resetID = UUID()
        _ = try await turn(second, "재시작 뒤", id: resetID)
        calls = await fakes.calls
        state = await second.stateForTesting()
        try require(calls.count == beforeRelaunch + 1 && calls.last?.key != keyBefore && state.generation?.resetContext == true
                    && state.story.isEmpty && state.generation?.reason == "새로 시작" && state.contextResetTurn != nil,
                    "S4 after a relaunch the pending reset applies without a note and marks its turn")
        _ = try await second.requestRollover(reason: "다음", resetContext: false)
        clock.advance(30)
        _ = try await turn(second, "리셋 다음")
        let carried = await fakes.calls.last?.history ?? []
        try require(carried.contains { $0.id == resetID } && !carried.contains { $0.text.contains("두 번째") },
                    "S4 the next generation gets the reset turn and no turn from before the reset")
        _ = try await second.requestRollover(reason: "동시", resetContext: false)
        await fakes.setDelay(50_000_000)
        let number = await second.stateForTesting().generation?.number ?? 0
        async let x = turn(second, "동시 1")
        async let y = turn(second, "동시 2")
        _ = try await (x, y)
        await fakes.setDelay(0)
        let after = await second.stateForTesting().generation?.number
        try require(after == number + 1, "S4 concurrent turns start one generation")
        let status = await second.statusText()
        try require(status.contains("본체 \(number + 1)세대") && status.contains("모델 순서: 1. Claude opus xhigh → 2. Codex") && status.contains("Codex 한도"),
                    "S4 the status names the generation, order and limits")
        clock.advance(10)
        let agyID = UUID()
        turnsBox.add(.init(id: agyID, at: clock.now, prompt: "Antigravity로 정리해줘", answer: "정리 끝났어요."))
        await second.noteExternalTurn(turnID: agyID, engine: .antigravity)
        clock.advance(10)
        let keyID = UUID()
        turnsBox.add(.init(id: keyID, at: clock.now, prompt: "API 키로 번역해줘", answer: "번역 완료했어요."))
        await second.noteExternalTurn(turnID: keyID, engine: nil)
        clock.advance(10)
        _ = try await turn(second, "방금 두 개 이어서 확인해줘")
        let caughtUp = await fakes.calls.last?.catchUp.map(\.text) ?? []
        try require(caughtUp.contains { $0.contains("Antigravity로 정리해줘") } && caughtUp.contains { $0.contains("API 키로 번역해줘") },
                    "S4 external Antigravity and API-key turns are caught up by the next frontier turn (got \(caughtUp))")
    }

    static func darvisSelfToolCases(_ root: URL) async throws {
        let core = DarvisSelfCore(store: DarvisSelfStore(file: nil, defaultPrimary: gpt), usage: { .empty }, material: { DarvisSelfMaterial() },
                                  now: { selfNow })
        let tools = ConversationTools(darvisSelf: core)
        let names = Set(tools.lunaDefinitions.compactMap { $0["name"] as? String })
        try require(names.isSuperset(of: ConversationTools.darvisSelfNames) && ConversationTools.darvisSelfNames.count == 4
                    && Set(ConversationTools().lunaDefinitions.compactMap { $0["name"] as? String }).isDisjoint(with: ConversationTools.darvisSelfNames),
                    "S5 the 본체 tools are offered only with a DarvisSelfControlling")
        let parsed = try ConversationTools.parse("darvis_self_models", arguments: ["presets": [
            ["engine": "claude", "model": "opus", "effort": "xhigh"], ["engine": "gpt", "model": "", "effort": ""]]])
        try require(parsed == .darvisSelf(.setOrder([claude, gpt])), "S5 darvis_self_models parses an order")
        for bad: [String: Any] in [["presets": []], ["presets": [["engine": "gemini", "model": "", "effort": ""]]],
                                   ["presets": [["engine": "gpt", "model": "x --y", "effort": ""]]],
                                   ["presets": Array(repeating: ["engine": "gpt", "model": "", "effort": ""], count: 5)],
                                   ["presets": [["engine": "gpt", "model": "", "effort": "", "extra": 1]]]] {
            do {
                _ = try ConversationTools.parse("darvis_self_models", arguments: bad)
                throw DarvisError.unsupported("S5 bad darvis_self_models arguments must be refused: \(bad)")
            } catch DarvisError.unsupported(let message) where message.contains("인수") {}
        }
        try require(try ConversationTools.parse("darvis_self_new_generation", arguments: ["reason": "새로", "reset_context": true])
                    == .darvisSelf(.newGeneration(reason: "새로", resetContext: true)), "S5 darvis_self_new_generation parses")
        let added: String = try await tools.performConfirmed(try ConversationTools.parse("darvis_self_instructions", arguments: ["action": "add", "text": "답은 짧게"]), confirm: nil)
        _ = try await tools.performConfirmed(try ConversationTools.parse("darvis_self_instructions", arguments: ["action": "add", "text": "답은 짧게"]), confirm: nil)
        let listed: String = try await tools.performConfirmed(try ConversationTools.parse("darvis_self_instructions", arguments: ["action": "list", "text": ""]), confirm: nil)
        try require(added.contains("답은 짧게") && listed.components(separatedBy: "\n").count == 1, "S5 instructions add once and list")
        let id = String(listed.prefix(8))
        let removed: String = try await tools.performConfirmed(try ConversationTools.parse("darvis_self_instructions", arguments: ["action": "remove", "text": id]), confirm: nil)
        let emptied = await core.stateForTesting().instructions.isEmpty
        try require(removed.contains("지웠어요") && emptied, "S5 an instruction is removed by its id")
        do {
            _ = try await tools.performConfirmed(try ConversationTools.parse("darvis_self_instructions", arguments: [
                "action": "add", "text": "키는 OPENAI_API_KEY=sk-proj-" + String(repeating: "Zx9", count: 16)]), confirm: nil)
            throw DarvisError.invalidRequest
        } catch DarvisError.unsupported {}
        let stillEmpty = await core.stateForTesting().instructions.isEmpty
        try require(stillEmpty, "S5 an instruction with a secret is refused")
        let torn = root.appendingPathComponent("torn/darvis-self.json")
        try FileManager.default.createDirectory(at: torn.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tornBytes = Data("{\"version\":1,\"primary\":".utf8)
        try tornBytes.write(to: torn)
        let tornTools = ConversationTools(darvisSelf: DarvisSelfCore(store: DarvisSelfStore(file: torn, defaultPrimary: gpt),
                                                                     usage: { .empty }, material: { DarvisSelfMaterial() }, now: { selfNow }))
        do {
            _ = try await tornTools.performConfirmed(try ConversationTools.parse("darvis_self_instructions", arguments: ["action": "add", "text": "답은 짧게"]), confirm: nil)
            throw DarvisError.invalidRequest
        } catch DarvisError.unsupported(let message) where message == DarvisSelfStore.saveFailed {}
        try require((try Data(contentsOf: torn)) == tornBytes, "S5 the tool refuses on an unreadable file and leaves it byte for byte")
        let blocker = root.appendingPathComponent("not-a-folder")
        try Data("x".utf8).write(to: blocker)
        let unwritable = DarvisSelfCore(store: DarvisSelfStore(file: blocker.appendingPathComponent("darvis-self.json"), defaultPrimary: gpt),
                                        usage: { .empty }, material: { DarvisSelfMaterial() }, now: { selfNow })
        do {
            _ = try await unwritable.instruction(.add("답은 짧게"))
            throw DarvisError.invalidRequest
        } catch DarvisError.unsupported(let message) where message.contains("저장하지 못했어요") {}
        let nothing = await unwritable.stateForTesting().instructions.isEmpty
        try require(nothing, "S5 an instruction that could not be written is not reported saved")
        try require(ConversationTools.darvisSelfNames.allSatisfy { ConversationToolCatalog.irreversibleMark($0) == nil }, "S5 every 본체 tool can be taken back")
    }

    static func darvisSelfEngineCases() throws {
        let args = ClaudeConversation.arguments(sessionID: "s", resume: true, grant: nil, effort: "xhigh", systemPrompt: "p", model: "opus")
        try require(args.contains("--model") && args[args.firstIndex(of: "--model")! + 1] == "opus" && args.suffix(2) == ["--resume", "s"]
                    && args[args.firstIndex(of: "--effort")! + 1] == "xhigh", "S6 Claude gets --model and the preset effort")
        let unsafe = ClaudeConversation.arguments(sessionID: "s", resume: false, grant: nil, effort: "minimal", systemPrompt: "p", model: "x --y")
        try require(!unsafe.contains("--model") && unsafe[unsafe.firstIndex(of: "--effort")! + 1] == "low", "S6 an unsafe model name is never passed")
        var parser = ClaudeStreamParser(sessionID: "s")
        _ = try parser.receive(#"{"type":"system","subtype":"init","session_id":"s"}"#)
        _ = try parser.receive(#"{"type":"assistant","message":{"usage":{"input_tokens":12,"cache_read_input_tokens":40000,"cache_creation_input_tokens":500,"output_tokens":300},"content":[]}}"#)
        _ = try parser.receive(#"{"type":"assistant","parent_tool_use_id":"t","message":{"usage":{"input_tokens":999999},"content":[]}}"#)
        try require(parser.contextTokens == 40_812, "S6 Claude's context size comes from the last top-level request")
        let models: [[String: Any]] = [["id": "gpt-6-luna", "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "high"]], "defaultReasoningEffort": "low"]]
        try require(CodexConversationServer.selectRequested(models, model: "gpt-6-luna", effort: "xhigh").map { [$0.model, $0.effort] } == ["gpt-6-luna", "high"]
                    && CodexConversationServer.selectRequested(models, model: "gpt-9", effort: "low") == nil, "S6 a named Codex model steps down its effort, an unlisted one is refused")
        try require(CodexConversationServer.contextTokens(["tokenUsage": ["last": ["inputTokens": 50_000, "outputTokens": 700], "total": ["inputTokens": 9_999_999]]]) == 50_700
                    && CodexConversationServer.contextTokens(["tokenUsage": ["total": [:]]]) == nil, "S6 Codex's context size is the last request")
    }
}
