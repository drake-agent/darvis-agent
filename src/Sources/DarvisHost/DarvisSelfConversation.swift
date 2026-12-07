import Foundation
import DarvisCore

public protocol DarvisSelfControlling: Sendable {
    func statusText() async -> String
    func setOrder(_ presets: [DarvisSelfPreset]) async throws -> String
    func requestRollover(reason: String, resetContext: Bool) async throws -> String
    func instruction(_ call: DarvisSelfCall.Instruction) async throws -> String
}

public enum DarvisSelfCall: Sendable, Equatable {
    public enum Instruction: Sendable, Equatable { case list, add(String), remove(String) }
    case status
    case setOrder([DarvisSelfPreset])
    case newGeneration(reason: String, resetContext: Bool)
    case instruction(Instruction)
}

public actor DarvisSelfCore: DarvisSelfControlling {
    public typealias Engine = @Sendable (_ preset: DarvisSelfPreset, _ key: UUID, _ prompt: String, _ history: [ConversationMessage],
                                         _ catchUp: ConversationCatchUp.Block, _ accepted: @escaping @Sendable () -> Void,
                                         _ onDelta: @escaping @Sendable (String) async -> Void) async throws -> String
    public typealias Tokens = @Sendable (DarvisSelfEngine, UUID) async -> Int?

    public static let enabledSetting = Setting("darvis.self.enabled", default: true)
    public static let noEngine = "본체가 쓸 모델 없음 · Codex나 Claude Code 로그인 확인" // copy:prompt
    public static let handOffSeconds: UInt64 = 120
    public static let screenPreset = DarvisSelfPreset(engine: .gpt, model: "gpt-6.2-sol")

    public static func isScreenTurn(_ prompt: String) -> Bool {
        ConversationPrompting.worksScreen(prompt) || !ConversationTurn.attachments.isEmpty
    }

    private let store: DarvisSelfStore
    private let usage: @Sendable () -> PlanUsageSnapshot
    private let material: @Sendable () async -> DarvisSelfMaterial
    private let now: @Sendable () -> Date
    private let ledger: ConversationChainLedger
    private var lastAvailable: Set<DarvisSelfEngine> = []
    private var liveKeys: Set<UUID> = []
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    public private(set) var lastEvent: String?
    public private(set) var lastAnswered: DarvisSelfPreset?

    public init(store: DarvisSelfStore, usage: @escaping @Sendable () -> PlanUsageSnapshot,
                material: @escaping @Sendable () async -> DarvisSelfMaterial,
                now: @escaping @Sendable () -> Date = Date.init, ledger: ConversationChainLedger = .shared) {
        self.store = store; self.usage = usage; self.material = material; self.now = now; self.ledger = ledger
    }

    private func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }

    public func turn(prompt: String, turnID: UUID, named: DarvisSelfEngine? = nil, screen: Bool = false, preferred: DarvisSelfPreset? = nil,
                     engines: [DarvisSelfEngine: Engine],
                     tokens: @escaping Tokens, onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        lastAvailable = Set(engines.keys)
        var state = await store.current()
        if case .rollover(let reason, let preset, let reset, let handOff) = DarvisSelfRules.decide(
            state, usage: usage(), now: now(), available: lastAvailable) {
            state = await rollover(state, reason: reason, preset: preset, resetContext: reset, handOff: handOff, turnID: turnID, engines: engines)
        }
        guard let generation = state.generation else { throw DarvisError.unsupported(Self.noEngine) }
        if let named, engines[named] == nil { throw DarvisError.unsupported(AlexConversation.missing(named.conversation)) }
        let history = DarvisSelfCheckpoint.build(state, generation: generation, material: await material())
        let presets = Self.answerOrder(state, generation: generation, named: named, screen: screen, preferred: preferred, available: lastAvailable,
                                       usage: usage(), now: now())
        guard !presets.isEmpty else { throw DarvisError.unsupported(Self.noEngine) }
        let answered = AnsweredEngine()
        var runs: [(@escaping @Sendable (String) async -> Void) async throws -> String] = []
        for preset in presets {
            guard let engine = engines[preset.engine] else { continue }
            let session: GuestConversation.SessionEngine = { key, prompt, history, catchUp, accepted, onDelta in
                try await engine(preset, key, prompt, history, catchUp, accepted, onDelta)
            }
            runs.append { [ledger] onDelta in
                let text = try await ledger.run(session, preset.engine.conversation, chain: generation.key, turnID: turnID,
                                                prompt: prompt, history: history, onDelta: onDelta)
                await answered.set(preset)
                return text
            }
        }
        let text = try await Self.firstThatAnswers(runs, onDelta: onDelta)
        liveKeys.insert(generation.key)
        let by = await answered.value
        lastAnswered = by
        let reported: Int? = by?.engine == generation.preset.engine ? await tokens(generation.preset.engine, generation.key) : nil
        let checkpointChars = DarvisSelfCheckpoint.chars(history)
        _ = try? await store.update { state in
            guard var current = state.generation, current.key == generation.key else { return }
            if current.turns == 0 { current.checkpointChars = checkpointChars }
            current.turns += 1
            current.lastTurnAt = now()
            current.bytes += prompt.utf8.count + text.utf8.count
            if let reported { current.contextTokens = reported }
            state.generation = current
        }
        return text
    }

    static func answerOrder(_ state: DarvisSelfState, generation: DarvisSelfGeneration, named: DarvisSelfEngine?, screen: Bool = false,
                            preferred: DarvisSelfPreset? = nil,
                            available: Set<DarvisSelfEngine>, usage: PlanUsageSnapshot, now: Date) -> [DarvisSelfPreset] {
        if let named {
            if generation.preset.engine == named { return [generation.preset] }
            return [state.order.first { $0.engine == named } ?? DarvisSelfPreset(engine: named)]
        }
        var order = screen && !DarvisSelfRules.exhausted(screenPreset.engine, usage: usage, now: now) ? [screenPreset] : []
        if let preferred, !order.contains(preferred), !DarvisSelfRules.exhausted(preferred.engine, usage: usage, now: now) {
            order.append(preferred)
        }
        if !order.contains(generation.preset) { order.append(generation.preset) }
        for preset in state.order where !order.contains(preset) && !DarvisSelfRules.exhausted(preset.engine, usage: usage, now: now) {
            order.append(preset)
        }
        return order.filter { available.contains($0.engine) }
    }

    static func firstThatAnswers(_ runs: [(@escaping @Sendable (String) async -> Void) async throws -> String],
                                 onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        guard let first = runs.first else { throw DarvisError.unsupported(noEngine) }
        let rest = Array(runs.dropFirst())
        guard !rest.isEmpty else { return try await first(onDelta) }
        return try await ConversationFallback.primaryFirst(onDelta: onDelta, primary: first) { onDelta in
            try await firstThatAnswers(rest, onDelta: onDelta)
        }
    }

    private func rollover(_ state: DarvisSelfState, reason: String, preset: DarvisSelfPreset, resetContext: Bool, handOff: Bool,
                          turnID: UUID, engines: [DarvisSelfEngine: Engine]) async -> DarvisSelfState {
        var note: String?
        if handOff, !resetContext, let old = state.generation, liveKeys.contains(old.key), let engine = engines[old.preset.engine] {
            note = await Self.handOffNote(engine: engine, generation: old)
        }
        let started = now()
        let next = (try? await store.update { state in
            if let note, let old = state.generation {
                state.appendStory("### \(old.number)세대 인계 (\(Self.stamp(started)))\n" + note) // copy:prompt
            }
            if resetContext { state.story = ""; state.contextResetAt = started; state.contextResetTurn = turnID }
            state.generations = max(state.generations, state.generation?.number ?? 0) + 1
            state.generation = DarvisSelfGeneration(number: state.generations, key: UUID(), preset: preset, startedAt: started,
                                                    reason: reason, resetContext: resetContext ? true : nil)
            state.pending = nil
        }) ?? state
        lastEvent = "\(next.generation?.number ?? 0)세대 시작 · \(reason) · \(preset.title)" // copy:prompt
        return next
    }

    static func handOffNote(engine writer: @escaping Engine, generation: DarvisSelfGeneration) async -> String? {
        let note = Task.detached { () -> String? in
            try? await writer(generation.preset, generation.key, DarvisSelfCheckpoint.handOffPrompt, [], ConversationCatchUp.Block.empty, {}, { _ in })
        }
        let text: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                await withTaskCancellationHandler { await note.value } onCancel: { note.cancel() }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: handOffSeconds * 1_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let text else { return nil }
        let clean = SecretText.scrub(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !SecretText.containsCredentials(clean) else { return nil }
        return DarvisSelfCheckpoint.cut(clean, DarvisSelfCheckpoint.handOffChars)
    }

    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    public func contextResetAt() async -> Date? { await store.current().contextResetAt }

    public func noteExternalTurn(turnID: UUID, engine: ModelPreferences.Conversation? = .local) async {
        guard let key = await store.current().generation?.key else { return }
        if let engine {
            ledger.answeredWithoutSession(chain: key, engine: engine, turnID: turnID)
        } else {
            ledger.answeredOutsideSessions(chain: key, turnID: turnID)
        }
    }

    public func noteOutsideContextNote(noteID: UUID) async {
        guard let key = await store.current().generation?.key else { return }
        ledger.answeredOutsideSessions(chain: key, turnID: noteID)
    }

    public func statusText() async -> String {
        let state = await store.current()
        let snapshot = usage(), at = now()
        var lines: [String] = []
        if let generation = state.generation {
            let context = DarvisSelfRules.contextTokens(generation), budget = DarvisSelfRules.budget(generation)
            lines.append("본체 \(generation.number)세대 · \(generation.preset.title) · \(Self.stamp(generation.startedAt))부터 · 시작 이유: \(generation.reason)") // copy:prompt
            lines.append("이번 세대 \(generation.turns)턴 · 문맥 약 \(context / 1_000)k / \(budget / 1_000)k 토큰") // copy:prompt
        } else {
            lines.append("본체 세대 없음 · 다음 말에 시작") // copy:prompt
        }
        lines.append("모델 순서: " + state.order.enumerated().map { "\($0.offset + 1). \($0.element.title)" }.joined(separator: " → ")) // copy:prompt
        for agent in UsageAgent.allCases {
            guard let reading = snapshot.reading(agent) else { lines.append("\(agent.title) 한도: 아직 못 읽음"); continue } // copy:prompt
            let windows = reading.windows.filter { !$0.hasReset(at: at) }.map { UsageGauge.usageLine($0, now: at) + " (\($0.title))" }
            let stale = reading.isStale(at: at) ? " · 오래된 값" : "" // copy:prompt
            lines.append("\(agent.title) 한도: " + (windows.isEmpty ? "리셋됨" : windows.joined(separator: ", ")) + stale) // copy:prompt
        }
        if let pending = state.pending { lines.append("다음 말에 새 세대: \(pending.reason)") } // copy:prompt
        lines.append("지속 지시 \(state.instructions.count)개") // copy:prompt
        if let lastAnswered { lines.append("마지막 답한 모델: " + lastAnswered.title) } // copy:prompt
        if let lastEvent { lines.append("최근: " + lastEvent) } // copy:prompt
        return lines.joined(separator: "\n")
    }

    public func setOrder(_ presets: [DarvisSelfPreset]) async throws -> String {
        guard let primary = presets.first, presets.count <= 1 + DarvisSelfState.maximumFallbacks else {
            throw DarvisError.unsupported("모델은 1~\(1 + DarvisSelfState.maximumFallbacks)개로 정해 주세요.") // copy:prompt
        }
        let snapshot = usage(), at = now(), available = lastAvailable
        let updated = try await store.update(strict: true) { state in
            state.primary = primary
            state.fallbacks = Array(presets.dropFirst())
            let best = state.order.first { (available.isEmpty || available.contains($0.engine)) && !DarvisSelfRules.exhausted($0.engine, usage: snapshot, now: at) }
            if let current = state.generation?.preset, let best, best != current {
                state.pending = DarvisSelfPending(reason: "모델 설정 바뀜", preset: best, // copy:prompt
                                                  resetContext: state.pending?.resetContext ?? false)
            }
        }
        let order = updated.order.map(\.title).joined(separator: " → ")
        if let pending = updated.pending, let preset = pending.preset {
            return "모델 순서를 \(order)로 바꿨어요. 다음 말부터 \(preset.title)(으)로 새 세대가 이어받아요." // copy:prompt
        }
        return "모델 순서를 \(order)로 바꿨어요. 지금 세대가 이미 맞는 모델이라 그대로 이어가요." // copy:prompt
    }

    public func requestRollover(reason: String, resetContext: Bool) async throws -> String {
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        try await store.update(strict: true) { state in
            state.pending = DarvisSelfPending(reason: why.isEmpty ? "요청" : DarvisSelfCheckpoint.cut(why, 80), // copy:prompt
                                              preset: state.pending?.preset,
                                              resetContext: resetContext || state.pending?.resetContext == true)
        }
        return resetContext ? "다음 말부터 새 세대로 시작해요. 줄거리는 비우고, 지금 상태와 지속 지시만 넘겨요." // copy:prompt
            : "다음 말부터 새 세대가 인계 메모를 받아 이어가요." // copy:prompt
    }

    public func instruction(_ call: DarvisSelfCall.Instruction) async throws -> String {
        switch call {
        case .list:
            let list = await store.current().instructions
            guard !list.isEmpty else { return "지속 지시가 없어요." } // copy:prompt
            return list.map { "\($0.id.uuidString.prefix(8)): \($0.text)" }.joined(separator: "\n")
        case .add(let text):
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.count <= DarvisSelfState.maximumInstructionChars, !SecretText.containsCredentials(clean) else {
                throw DarvisError.unsupported("지시는 비밀 정보 없이 \(DarvisSelfState.maximumInstructionChars)자 이하로 써 주세요.") // copy:prompt
            }
            let state = try await store.update(strict: true) { state in
                guard !state.instructions.contains(where: { $0.text == clean }) else { return }
                guard state.instructions.count < DarvisSelfState.maximumInstructions else {
                    throw DarvisError.unsupported("지속 지시는 \(DarvisSelfState.maximumInstructions)개까지예요. 하나를 지운 뒤 다시 해 주세요.") // copy:prompt
                }
                state.instructions.append(DarvisSelfInstruction(text: clean, createdAt: now()))
            }
            return "지속 지시로 저장했어요(모두 \(state.instructions.count)개): \(clean)" // copy:prompt
        case .remove(let target):
            let key = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var removed: String?
            try await store.update(strict: true) { state in
                let matches = state.instructions.filter { $0.id.uuidString.lowercased().hasPrefix(key) || $0.text.lowercased() == key }
                guard !key.isEmpty, matches.count == 1, let match = matches.first else {
                    throw DarvisError.unsupported("지울 지시를 하나로 찾지 못했어요. list로 id를 본 뒤 다시 해 주세요.") // copy:prompt
                }
                removed = match.text
                state.instructions.removeAll { $0.id == match.id }
            }
            return "지속 지시를 지웠어요: \(removed ?? "")" // copy:prompt
        }
    }

    public func stateForTesting() async -> DarvisSelfState { await store.current() }
}

private actor AnsweredEngine {
    private(set) var value: DarvisSelfPreset?
    func set(_ preset: DarvisSelfPreset) { value = preset }
}
