import Foundation

public enum DarvisSelfEngine: String, Codable, Sendable, CaseIterable {
    case gpt, claude

    public var conversation: ModelPreferences.Conversation { self == .gpt ? .gpt : .claude }
    public var usageAgent: UsageAgent { self == .gpt ? .codex : .claude }
    public var title: String { self == .gpt ? "Codex" : "Claude" }

    public init?(_ conversation: ModelPreferences.Conversation) {
        switch conversation {
        case .gpt: self = .gpt
        case .claude: self = .claude
        case .antigravity, .local: return nil
        }
    }

    public var cacheSeconds: TimeInterval { self == .gpt ? 1_500 : 3_300 }
}

public struct DarvisSelfPreset: Codable, Sendable, Equatable {
    public var engine: DarvisSelfEngine
    public var model: String?
    public var effort: String?

    public static let efforts = ["low", "medium", "high", "xhigh", "max"]

    public init(engine: DarvisSelfEngine, model: String? = nil, effort: String? = nil) {
        self.engine = engine
        let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = (trimmed?.isEmpty ?? true) ? nil : trimmed
        self.effort = effort.flatMap { Self.efforts.contains($0) ? $0 : nil }
    }

    public func effort(base: String) -> String {
        guard let effort else { return base }
        let rank = { (value: String) in Self.efforts.firstIndex(of: value) ?? 0 }
        return rank(base) > rank(effort) ? base : effort
    }

    public var title: String { ([engine.title] + [model, effort].compactMap { $0 }).joined(separator: " ") }

    public static func validModel(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.utf8.count <= 80 else { return false }
        return trimmed.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || ".-_:/".unicodeScalars.contains($0) }
            && trimmed.unicodeScalars.allSatisfy(\.isASCII)
    }
}

public struct DarvisSelfInstruction: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var text: String
    public var createdAt: Date
    public init(id: UUID = UUID(), text: String, createdAt: Date) { self.id = id; self.text = text; self.createdAt = createdAt }
}

public struct DarvisSelfGeneration: Codable, Sendable, Equatable {
    public var number: Int
    public var key: UUID
    public var preset: DarvisSelfPreset
    public var startedAt: Date
    public var reason: String
    public var turns: Int = 0
    public var lastTurnAt: Date?
    public var contextTokens: Int?
    public var bytes: Int = 0
    public var checkpointChars: Int = 0
    public var resetContext: Bool?

    public init(number: Int, key: UUID, preset: DarvisSelfPreset, startedAt: Date, reason: String, resetContext: Bool? = nil) {
        self.number = number; self.key = key; self.preset = preset; self.startedAt = startedAt; self.reason = reason
        self.resetContext = resetContext
    }
}

public struct DarvisSelfPending: Codable, Sendable, Equatable {
    public var reason: String
    public var preset: DarvisSelfPreset?
    public var resetContext: Bool
    public init(reason: String, preset: DarvisSelfPreset? = nil, resetContext: Bool = false) {
        self.reason = reason; self.preset = preset; self.resetContext = resetContext
    }
}

public struct DarvisSelfState: Codable, Sendable, Equatable {
    public static let maximumFallbacks = 3
    public static let maximumInstructions = 50
    public static let maximumInstructionChars = 500
    public static let maximumStoryChars = 6_000

    public var version = 1
    public var id = UUID()
    public var primary: DarvisSelfPreset
    public var fallbacks: [DarvisSelfPreset]
    public var generation: DarvisSelfGeneration?
    public var pending: DarvisSelfPending?
    public var instructions: [DarvisSelfInstruction] = []
    public var story: String = ""
    public var generations: Int = 0
    public var contextResetAt: Date?
    public var contextResetTurn: UUID?

    public init(primary: DarvisSelfPreset, fallbacks: [DarvisSelfPreset] = []) {
        self.primary = primary
        self.fallbacks = Array(fallbacks.prefix(Self.maximumFallbacks))
    }

    public var order: [DarvisSelfPreset] {
        var seen: [DarvisSelfPreset] = []
        for preset in [primary] + fallbacks where !seen.contains(preset) { seen.append(preset) }
        return seen
    }

    public mutating func appendStory(_ note: String) {
        let clean = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let joined = story.isEmpty ? clean : story + "\n\n" + clean
        story = joined.count > Self.maximumStoryChars ? String(joined.suffix(Self.maximumStoryChars)) : joined
    }
}

public enum DarvisSelfDecision: Sendable, Equatable {
    case keep
    case rollover(reason: String, preset: DarvisSelfPreset, resetContext: Bool, handOff: Bool)
}

public enum DarvisSelfRules {
    public static let budgetTokens = 120_000
    public static let headroomTokens = 80_000
    public static let coldRatio = 1.25
    public static let tokensPerChar = 0.6
    public static let bytesPerToken = 3

    public static func checkpointTokens(_ generation: DarvisSelfGeneration) -> Int {
        max(1, Int(Double(generation.checkpointChars) * tokensPerChar))
    }

    public static func contextTokens(_ generation: DarvisSelfGeneration) -> Int {
        generation.contextTokens ?? (checkpointTokens(generation) + generation.bytes / bytesPerToken)
    }

    public static func budget(_ generation: DarvisSelfGeneration) -> Int {
        max(budgetTokens, checkpointTokens(generation) + headroomTokens)
    }

    public static func exhausted(_ engine: DarvisSelfEngine, usage: PlanUsageSnapshot, now: Date) -> Bool {
        UsageGauge.skipReason(usage, agent: engine.usageAgent, now: now) != nil
    }

    public static func best(_ state: DarvisSelfState, usage: PlanUsageSnapshot, now: Date,
                            excluding: DarvisSelfEngine? = nil) -> DarvisSelfPreset? {
        state.order.first { $0.engine != excluding && !exhausted($0.engine, usage: usage, now: now) }
    }

    public static func decide(_ state: DarvisSelfState, usage: PlanUsageSnapshot, now: Date,
                              available: Set<DarvisSelfEngine>) -> DarvisSelfDecision {
        let usable = { (preset: DarvisSelfPreset) in available.contains(preset.engine) }
        func pick(excluding: DarvisSelfEngine? = nil) -> DarvisSelfPreset? {
            state.order.first { usable($0) && $0.engine != excluding && !exhausted($0.engine, usage: usage, now: now) }
                ?? state.order.first { usable($0) && $0.engine != excluding }
        }
        guard let current = state.generation else {
            guard let preset = state.pending?.preset.flatMap({ usable($0) ? $0 : nil }) ?? pick() else { return .keep }
            return .rollover(reason: state.pending?.reason ?? "처음", preset: preset, resetContext: state.pending?.resetContext ?? false, handOff: false)
        }
        if let pending = state.pending {
            let preset = pending.preset.flatMap { usable($0) ? $0 : nil } ?? pick() ?? current.preset
            return .rollover(reason: pending.reason, preset: preset, resetContext: pending.resetContext, handOff: true)
        }
        if !usable(current.preset) || !state.order.contains(current.preset) {
            guard let preset = pick(), preset != current.preset else { return .keep }
            return .rollover(reason: "모델 설정 바뀜", preset: preset, resetContext: false, handOff: usable(current.preset))
        }
        if exhausted(current.preset.engine, usage: usage, now: now) {
            if let preset = state.order.first(where: { usable($0) && $0.engine != current.preset.engine && !exhausted($0.engine, usage: usage, now: now) }) {
                return .rollover(reason: "\(current.preset.engine.title) 한도", preset: preset, resetContext: false, handOff: false)
            }
            return .keep
        }
        let context = contextTokens(current)
        let idle = current.lastTurnAt.map { now.timeIntervalSince($0) } ?? 0
        let cold = idle > current.preset.engine.cacheSeconds
        if cold, let better = pick(), better != current.preset,
           let rankBetter = state.order.firstIndex(of: better), let rankNow = state.order.firstIndex(of: current.preset), rankBetter < rankNow {
            return .rollover(reason: "앞 순서 모델로 돌아감", preset: better, resetContext: false, handOff: false)
        }
        if !cold, context > budget(current) {
            return .rollover(reason: "문맥 가득", preset: current.preset, resetContext: false, handOff: true)
        }
        if cold, current.turns > 0, Double(context) > coldRatio * Double(checkpointTokens(current)) {
            return .rollover(reason: "캐시 식음", preset: current.preset, resetContext: false, handOff: false)
        }
        return .keep
    }
}

public struct DarvisSelfMaterial: Sendable {
    public struct Turn: Sendable, Equatable {
        public var id: UUID, at: Date, prompt: String, answer: String
        public var contextNotes: [ConversationMessage]
        public init(id: UUID = UUID(), at: Date, prompt: String, answer: String, contextNotes: [ConversationMessage] = []) {
            self.id = id; self.at = at; self.prompt = prompt; self.answer = answer; self.contextNotes = contextNotes
        }
    }
    public var openWork: [String]
    public var goals: [String]
    public var turns: [Turn]
    public var reportNotes: [ConversationMessage]
    public init(openWork: [String] = [], goals: [String] = [], turns: [Turn] = [], reportNotes: [ConversationMessage] = []) {
        self.openWork = openWork; self.goals = goals; self.turns = turns; self.reportNotes = reportNotes
    }

    public static func openWork(_ records: [TaskRecord], limit: Int = 20) -> [String] {
        records.filter { !$0.status.isTerminal }.sorted { $0.updatedAt > $1.updatedAt }.prefix(limit).map { record in
            let words = record.title.isEmpty ? record.prompt : record.title
            let progress = record.progress.isEmpty ? "" : " — " + record.progress
            return "[\(record.status.title)] \(record.kind.rawValue): " + DarvisSelfCheckpoint.cut(words, 160) + DarvisSelfCheckpoint.cut(progress, 160)
        }
    }

    public static func turns(_ records: [TaskRecord], limit: Int = 40) -> [Turn] {
        records.filter { $0.kind == .conversation && $0.status == .completed && !($0.result ?? "").isEmpty }
            .sorted { $0.createdAt < $1.createdAt }.suffix(limit)
            .map { Turn(id: $0.id, at: $0.createdAt, prompt: $0.prompt, answer: $0.result ?? "", contextNotes: $0.contextNotes ?? []) }
    }

    public static func reportNotes(_ records: [TaskRecord], limit: Int = 20) -> [ConversationMessage] {
        var seen = Set<UUID>()
        let all = records.filter { $0.kind == .conversation }
            .flatMap { $0.contextNotes ?? [] }
            .sorted { $0.createdAt < $1.createdAt }
            .filter { seen.insert($0.id).inserted }
        return Array(all.suffix(limit))
    }
}

public enum DarvisSelfCheckpoint {
    public static let totalChars = 40_000
    public static let stateChars = 4_000
    public static let instructionChars = 6_000
    public static let recentMinimumPairs = 4
    public static let promptChars = 1_500
    public static let answerChars = 2_500
    public static let secretRemoved = "(비밀 정보가 있어 뺐어요)" // copy:prompt

    public static func cut(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(max(0, limit - 1))) + "…"
    }

    static func clean(_ text: String, _ limit: Int) -> String {
        let scrubbed = SecretText.scrub(text)
        guard !SecretText.containsCredentials(scrubbed) else { return secretRemoved }
        return cut(scrubbed, limit)
    }

    public static func build(_ state: DarvisSelfState, generation: DarvisSelfGeneration, material: DarvisSelfMaterial,
                             zone: TimeZone = .current) -> [ConversationMessage] {
        let resetContext = generation.resetContext == true
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        var head = ["[Darvis 본체 인계 자료 · \(generation.number)세대]", // copy:prompt
                    "너는 Darvis 본체다. 모든 대화(노치, 폰, 통화)를 같은 한 명으로 이어 받는다. 모델 세션은 세대마다 바뀌지만 너는 같은 Darvis다. 아래는 앞 세대가 남긴 인계 자료다. 사용자에게 세대나 인계 자료 이야기를 먼저 꺼내지 말고, 하던 일을 그대로 이어가라. 여기 없는 오래된 대화는 recall 도구로 찾는다."] // copy:prompt
        let work = material.openWork.isEmpty ? ["(없음)"] : material.openWork.map { clean($0, 400) }
        let goals = material.goals.isEmpty ? ["(없음)"] : material.goals.map { clean($0, 400) }
        head.append(cut("## 지금 상태\n열린 작업:\n" + work.map { "- " + $0 }.joined(separator: "\n")
                        + "\n목표:\n" + goals.map { "- " + $0 }.joined(separator: "\n"), stateChars)) // copy:prompt
        if !state.instructions.isEmpty {
            head.append(cut("## 지속 지시 (Alex가 계속 지키라고 한 것)\n" // copy:prompt
                            + state.instructions.map { "- " + clean($0.text, DarvisSelfState.maximumInstructionChars) }.joined(separator: "\n"), instructionChars))
        }
        if !resetContext, !state.story.isEmpty {
            head.append(clean("## 줄거리 (앞 세대들의 인계 메모, 오래된 것부터)\n" + state.story, DarvisSelfState.maximumStoryChars + 200)) // copy:prompt
        }
        let first = head.joined(separator: "\n\n")
        var messages = [ConversationMessage(role: .user, text: first),
                        ConversationMessage(role: .assistant, text: "인계 자료를 읽었어요. 이어서 할게요.")] // copy:prompt
        var budget = totalChars - first.count
        var kept: [[ConversationMessage]] = []
        let since = state.contextResetAt ?? (resetContext ? generation.startedAt : nil)
        var seenNoteIDs = Set<UUID>()
        let allNotes = (material.reportNotes + material.turns.flatMap(\.contextNotes))
            .filter { note in since.map { note.createdAt >= $0 } ?? true }
            .sorted { $0.createdAt < $1.createdAt }
            .filter { seenNoteIDs.insert($0.id).inserted }
        var keptNotes: [[ConversationMessage]] = []
        var noteBudget = min(4_000, max(0, budget / 4))
        for note in allNotes.reversed() {
            let pair = [ConversationMessage(role: .user, text: CodingFanIn.contextPrompt),
                        ConversationMessage(id: note.id, role: .assistant, text: clean(note.text, 600))]
            let size = pair.reduce(0) { $0 + $1.text.count }
            guard size <= noteBudget else { break }
            noteBudget -= size
            budget -= size
            keptNotes.append(pair)
        }
        for turn in material.turns.reversed() where since.map({ turn.at >= $0 }) ?? true || turn.id == state.contextResetTurn {
            let pair = [ConversationMessage(role: .user, text: "[" + formatter.string(from: turn.at) + "] " + clean(turn.prompt, promptChars)),
                        ConversationMessage(id: turn.id, role: .assistant, text: clean(turn.answer, answerChars))]
            let size = pair.reduce(0) { $0 + $1.text.count }
            guard size <= budget || kept.count < recentMinimumPairs else { break }
            budget -= size
            kept.append(pair)
        }
        messages += kept.reversed().flatMap { $0 }
        messages += keptNotes.reversed().flatMap { $0 }
        return messages
    }

    public static func chars(_ messages: [ConversationMessage]) -> Int { messages.reduce(0) { $0 + $1.text.count } }

    public static let handOffPrompt = "[본체 세대 교체] 이 모델 세션은 곧 끝나고 다음 세대가 이어받는다. 다음 세대에게 넘길 인계 메모를 써라: 진행 중인 일과 약속, Alex가 정한 것과 선호, 아직 열린 질문, 다음에 할 일. 이미 인계 자료 줄거리에 있는 내용은 되풀이하지 않는다. 도구를 쓰지 말고, 1500자 이하의 메모 본문만 답한다." // copy:prompt
    public static let handOffChars = 2_000
}

public actor DarvisSelfStore {
    public static let fileName = "darvis-self.json"
    public static let saveFailed = "본체 상태를 저장하지 못했어요 · 디스크 공간과 권한 확인" // copy:prompt
    private let file: URL?
    private var state: DarvisSelfState
    public private(set) var unreadable = false
    public private(set) var lastWriteError: String?

    public init(file: URL?, defaultPrimary: DarvisSelfPreset, defaultFallbacks: [DarvisSelfPreset] = []) {
        self.file = file
        var loaded: DarvisSelfState?
        var bad = false
        if let file, let data = try? Data(contentsOf: file) {
            if let decoded = try? JSONDecoder.darvisSelf.decode(DarvisSelfState.self, from: data), decoded.version == 1 {
                loaded = decoded
            } else { bad = true }
        } else if let file, FileManager.default.fileExists(atPath: file.path) { bad = true }
        state = loaded ?? DarvisSelfState(primary: defaultPrimary, fallbacks: defaultFallbacks)
        unreadable = bad
    }

    public func current() -> DarvisSelfState { state }

    @discardableResult
    public func update(strict: Bool = false, _ change: (inout DarvisSelfState) throws -> Void) throws -> DarvisSelfState {
        if strict, file != nil, unreadable { throw DarvisError.unsupported(Self.saveFailed) }
        var next = state
        try change(&next)
        do { try write(next); lastWriteError = nil } catch {
            lastWriteError = error.localizedDescription
            if strict { throw DarvisError.unsupported(Self.saveFailed) }
        }
        state = next
        return next
    }

    private func write(_ value: DarvisSelfState) throws {
        guard let file, !unreadable else { return }
        let data = try JSONEncoder.darvisSelf.encode(value)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

extension JSONEncoder {
    static var darvisSelf: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }
}

extension JSONDecoder {
    static var darvisSelf: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
