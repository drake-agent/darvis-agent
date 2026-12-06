import Foundation

public enum AddresseeVerdict: Codable, Sendable, Equatable {
    case toDarvis
    case notForDarvis(String)
    case unsure(String)
}

public enum AddresseeReason {
    public static let person = "옆 사람에게 한 말"
    public static let otherVoice = "다른 사람 목소리"
    public static let selfTalk = "혼잣말 같아요"
    public static let failed = "판단 못 했어요"
    public static let modelWords = [person, otherVoice, selfTalk]
    public static let toMe = "나한테 한 말"
    public static let sentByMe = "내가 보냄"
    public static let confirmed = "확인하고 보냄"
    public static let stopped = "멈춰서 안 보냄"
}

public enum AddresseeSettings {
    public static let enabledKey = "darvis.call.addressee"
    public static let unsureKey = "darvis.call.addressee.unsure"
    public static let showIgnoredKey = "darvis.call.addressee.showIgnored"
    public static let enabledSetting = Setting(enabledKey, default: true)
    public static let unsureSetting = Setting(unsureKey, default: Unsure.send.rawValue)
    public static let showIgnoredSetting = Setting(showIgnoredKey, default: true)

    public enum Unsure: String, CaseIterable, Sendable {
        case send, ask, drop
        public var title: String {
            switch self {
            case .send: return "보내기"
            case .ask: return "물어보기"
            case .drop: return "무시"
            }
        }
    }

    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        enabledSetting.value(in: defaults)
    }

    public static func unsure(_ defaults: UserDefaults = .standard) -> Unsure {
        Unsure(rawValue: unsureSetting.value(in: defaults)) ?? .send
    }

    public static func showsIgnored(_ defaults: UserDefaults = .standard) -> Bool {
        showIgnoredSetting.value(in: defaults)
    }
}

public enum AddresseeRouting {
    public enum Route: Sendable, Equatable { case direct, gate }

    public static func route(_ text: String, gateOn: Bool, approvalPending: Bool) -> Route {
        guard gateOn else { return .direct }
        if approvalPending, SpokenApprovalAnswer.looksLikeAnswer(text) { return .direct }
        return .gate
    }
}

public enum AddresseeRules {
    public static let followUpWindow: TimeInterval = 8
    static let names = ["다비스", "darvis", "자비스"]
    static let vocatives: Set<String> = ["여보", "자기야", "여보세요", "얘들아", "애들아"]
    static let kin = ["엄마", "아빠", "형", "누나", "언니", "오빠"]
    static let notNames: Set<String> = ["아니야", "이거야", "그거야", "저거야", "이제야", "그제야", "뭐라야", "그래야", "이래야", "저래야"]
    static let notNameEnds: Set<Character> = ["어", "아", "여", "워", "와", "봐", "해", "래", "줘", "돼", "져", "쳐", "거", "니", "잖", "찮"]

    public static func local(_ text: String, heardAt: Date, darvisFinishedAt: Date?) -> AddresseeVerdict? {
        let flat = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return nil }
        if addressesPerson(flat) { return .notForDarvis(AddresseeReason.person) }
        let lower = flat.lowercased()
        if names.contains(where: { lower.contains($0) }) { return .toDarvis }
        return nil
    }

    public static func addressesPerson(_ text: String) -> Bool {
        let scalars = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = scalars.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) else { return false }
        let punctuation = CharacterSet(charactersIn: ",.!?~…")
        let word = first.trimmingCharacters(in: punctuation)
        guard !word.isEmpty, !names.contains(where: { word.lowercased().hasPrefix($0) }) else { return false }
        if vocatives.contains(word) { return true }
        let marked = first != word && first.last.map { ",!~".contains($0) } == true
        let alone = scalars.split(whereSeparator: { $0.isWhitespace }).count == 1
        for person in kin {
            if word == person, marked || alone { return true }
            if word.hasPrefix(person), ["야", "아", "님"].contains(String(word.dropFirst(person.count))) { return true }
        }
        return isNameCall(word)
    }

    static func isNameCall(_ word: String) -> Bool {
        let characters = Array(word)
        guard characters.count == 3, !notNames.contains(word), characters.allSatisfy(isHangulSyllable),
              !notNameEnds.contains(characters[1]) else { return false }
        let final = hasFinalConsonant(characters[1])
        return (characters[2] == "야" && !final) || (characters[2] == "아" && final)
    }

    static func isHangulSyllable(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else { return false }
        return (0xAC00...0xD7A3).contains(scalar.value)
    }

    static func hasFinalConsonant(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, isHangulSyllable(character) else { return false }
        return (scalar.value - 0xAC00) % 28 != 0
    }

}

public struct AddresseeContext: Codable, Sendable, Equatable {
    public struct Line: Codable, Sendable, Equatable {
        public enum Speaker: String, Codable, Sendable { case heard, darvis }
        public let speaker: Speaker
        public let text: String
        public let verdict: String?
        public init(speaker: Speaker, text: String, verdict: String?) {
            self.speaker = speaker; self.text = text; self.verdict = verdict
        }
    }
    public var lines: [Line]
    public var frontApp: String?
    public var secondsSinceDarvis: Int?
    public init(lines: [Line] = [], frontApp: String? = nil, secondsSinceDarvis: Int? = nil) {
        self.lines = lines; self.frontApp = frontApp; self.secondsSinceDarvis = secondsSinceDarvis
    }
}

public enum AddresseeFormat {
    public static let maxContext = 6
    static let lineLimit = 160

    public static let system = """
    너는 음성 비서 Darvis의 '말 가려듣기' 판정기야. 사용자가 Darvis와 통화하려고 직접 통화 창을 연 상태야. 그래서 들린 말은 기본적으로 Darvis에게 한 말이야.
    Darvis에게 한 말(darvis): 명령·부탁, 정보 질문, 그리고 평범한 대화 전부 — 의견 묻기(너는 어떻게 생각해?), 맞장구와 이어 묻기(아 그렇구나, 그럼 다음은?), 잡담, 감정 표현(오늘 좀 피곤하네), "너"라고 부르는 말. Darvis 이름을 안 불러도 돼.
    other는 분명한 근거가 있을 때만: 사람 이름이나 호칭으로 부르는 말(민수야, 여보, 엄마), 옆 사람과 함께 정하는 말이 명백할 때(예약은 내가 할게, 너 먼저 먹어), 방송·영상 같은 다른 목소리임이 문장에서 명백할 때(뉴스 앵커 말투, 광고 문구). 목소리는 들을 수 없으니 문장만 보고 '다른 사람 목소리'를 추측하지 마.
    짧은 혼잣말(어디 뒀더라, 아 맞다)은 other로 해도 되지만, Darvis에게 들으라고 하는 말일 수 있으면 darvis.
    최근 들린 말은 흐름을 보는 참고야. 직전에 Darvis와 대화가 오가고 있었다면 이어지는 말은 darvis야.
    망설여지면 darvis. unsure는 거의 쓰지 마.
    JSON 한 줄로만 답해: {"to":"darvis"|"other"|"unsure","why":"옆 사람에게 한 말"|"다른 사람 목소리"|"혼잣말 같아요"|""}
    """

    public static func input(line: String, context: AddresseeContext) -> String {
        var text = ""
        let recent = context.lines.suffix(maxContext)
        if !recent.isEmpty {
            text += "최근 들린 말 (오래된 것부터):\n"
            for item in recent {
                switch item.speaker {
                case .darvis: text += "- Darvis: \(clip(item.text))\n"
                case .heard: text += "- 들림 [\(item.verdict ?? "")]: \(clip(item.text))\n"
                }
            }
        }
        if let app = context.frontApp, !app.isEmpty { text += "지금 앞에 있는 앱: \(clip(app))\n" }
        if let seconds = context.secondsSinceDarvis { text += "Darvis가 말을 마친 지: \(seconds)초\n" }
        text += "판정할 줄: \(clip(line))"
        return text
    }

    static func clip(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > lineLimit ? String(flat.prefix(lineLimit)) + "…" : flat
    }

    public static func parse(_ output: String) -> AddresseeVerdict? {
        guard let open = output.firstIndex(of: "{"), let close = output.lastIndex(of: "}"), open < close,
              let data = String(output[open...close]).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let to = (object["to"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        let why = (object["why"] as? String).map { $0.trimmingCharacters(in: .whitespaces) }
        let word = why.flatMap { AddresseeReason.modelWords.contains($0) ? $0 : nil }
        switch to {
        case "darvis": return .toDarvis
        case "other": return .notForDarvis(word ?? AddresseeReason.person)
        case "unsure": return .unsure(word ?? AddresseeReason.selfTalk)
        default: return nil
        }
    }
}

@MainActor
public final class AddresseeGate {
    public typealias Judge = @Sendable (_ line: String, _ context: AddresseeContext) async -> AddresseeVerdict

    public struct Line: Identifiable, Sendable, Equatable {
        public enum State: Sendable, Equatable {
            case judging
            case sent(String)
            case ignored(String)
            case unsure(String)
            case reply
        }
        public let id: UUID
        public let text: String
        public var state: State
        public let heardAt: Date
        public var tag: String?
        public init(id: UUID = UUID(), text: String, state: State, heardAt: Date, tag: String? = nil) {
            self.id = id; self.text = text; self.state = state; self.heardAt = heardAt; self.tag = tag
        }
    }

    public enum Source: String, Sendable { case rule, credential, model }

    public static let maxLines = 60
    public static let unsureTimeout: Duration = .seconds(5)

    public private(set) var lines: [Line] = []
    public private(set) var heardCount = 0
    public private(set) var sentCount = 0
    public var policy: AddresseeSettings.Unsure = .ask
    public var canAsk: @MainActor () -> Bool = { true }
    public var darvisFinishedAt: Date?
    public var frontApp: @MainActor () -> String? = { nil }
    public var unsureTimeout: Duration = AddresseeGate.unsureTimeout
    public var now: @MainActor () -> Date = { Date() }
    public var onChange: (@MainActor () -> Void)?
    public var onIgnored: (@MainActor (Line) -> Void)?
    public var onJudged: (@MainActor (AddresseeVerdict, Source, TimeInterval) -> Void)?
    public var judgesNamed: @MainActor (String) -> Bool = { _ in false }

    private let judge: Judge
    private let isSecret: @MainActor (String) -> Bool
    private let send: @MainActor (UUID, String) -> Void
    private var queue: [UUID] = []
    private var worker: Task<Void, Never>?
    private var expiries: [UUID: Task<Void, Never>] = [:]
    private var generation = 0
    private var judging = 0

    public init(judge: @escaping Judge, isSecret: @escaping @MainActor (String) -> Bool, send: @escaping @MainActor (UUID, String) -> Void) {
        self.judge = judge; self.isSecret = isSecret; self.send = send
    }

    @discardableResult
    public func hear(_ text: String) -> UUID {
        let line = Line(text: text, state: .judging, heardAt: now())
        append(line)
        heardCount += 1
        queue.append(line.id)
        changed()
        pump()
        return line.id
    }

    @discardableResult
    public func recordSent(_ text: String, tag: String? = nil) -> UUID {
        let line = Line(text: text, state: .sent(AddresseeReason.toMe), heardAt: now(), tag: tag)
        append(line)
        heardCount += 1
        sentCount += 1
        changed()
        return line.id
    }

    @discardableResult
    public func recordKept(_ text: String, reason: String) -> UUID {
        let line = Line(text: text, state: .ignored(reason), heardAt: now())
        append(line)
        heardCount += 1
        changed()
        return line.id
    }

    public func addReply(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        append(Line(text: words, state: .reply, heardAt: now()))
        changed()
    }

    public static func wasPressed(_ state: Line.State) -> Bool {
        state == .sent(AddresseeReason.sentByMe) || state == .sent(AddresseeReason.confirmed)
    }

    public func sendLine(_ id: UUID) {
        guard let index = index(id) else { return }
        let note: String
        switch lines[index].state {
        case .ignored: note = AddresseeReason.sentByMe
        case .unsure: note = AddresseeReason.confirmed
        default: return
        }
        expiries.removeValue(forKey: id)?.cancel()
        lines[index].state = .sent(note)
        sentCount += 1
        changed()
        send(id, lines[index].text)
    }

    public func tag(_ id: UUID, _ tag: String) {
        guard let index = index(id) else { return }
        lines[index].tag = tag
        changed()
    }

    public func dismiss(_ id: UUID) {
        guard let index = index(id), case .unsure(let reason) = lines[index].state else { return }
        expiries.removeValue(forKey: id)?.cancel()
        lines[index].state = .ignored(reason)
        changed()
    }

    public func clear() {
        generation += 1
        worker?.cancel(); worker = nil
        queue.removeAll()
        expiries.values.forEach { $0.cancel() }
        expiries.removeAll()
        lines.removeAll()
        heardCount = 0; sentCount = 0
        darvisFinishedAt = nil
        changed()
    }

    public func dropJudging() {
        judging += 1
        worker?.cancel(); worker = nil
        for id in queue {
            guard let index = index(id), case .judging = lines[index].state else { continue }
            lines[index].state = .ignored(AddresseeReason.stopped)
        }
        queue.removeAll()
        changed()
    }

    private func pump() {
        guard worker == nil, !queue.isEmpty else { return }
        let generation = self.generation, judging = self.judging
        worker = Task { @MainActor [weak self] in
            while let self, generation == self.generation, judging == self.judging, let id = self.queue.first {
                guard let line = self.index(id).map({ self.lines[$0] }) else { self.queue.removeFirst(); continue }
                let started = Date()
                let verdict: AddresseeVerdict, source: Source
                let local = AddresseeRules.local(line.text, heardAt: line.heardAt, darvisFinishedAt: self.darvisFinishedAt)
                let judgeNamed = local == .toDarvis && !self.isSecret(line.text) && self.judgesNamed(line.text)
                if let local, !judgeNamed {
                    verdict = local; source = .rule
                } else if self.isSecret(line.text) {
                    verdict = .unsure(AddresseeReason.failed); source = .credential
                } else {
                    let context = self.context(before: id)
                    let judged = await self.judge(line.text, context)
                    verdict = judgeNamed ? .toDarvis : judged; source = .model
                }
                guard generation == self.generation, judging == self.judging else { return }
                if self.queue.first == id { self.queue.removeFirst() }
                self.apply(verdict, to: id)
                self.onJudged?(verdict, source, Date().timeIntervalSince(started))
            }
            if let self, generation == self.generation, judging == self.judging { self.worker = nil }
        }
    }

    private func apply(_ verdict: AddresseeVerdict, to id: UUID) {
        guard let index = index(id) else { return }
        switch verdict {
        case .toDarvis:
            markSent(index)
        case .notForDarvis(let reason):
            ignore(index, reason)
        case .unsure(let reason):
            switch policy {
            case .send: markSent(index)
            case .drop: ignore(index, reason)
            case .ask:
                guard canAsk() else { ignore(index, reason); return }
                lines[index].state = .unsure(reason)
                changed()
                let generation = self.generation, timeout = unsureTimeout
                expiries[id] = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    guard let self, !Task.isCancelled, generation == self.generation,
                          let index = self.index(id), case .unsure(let reason) = self.lines[index].state else { return }
                    self.expiries[id] = nil
                    self.lines[index].state = .ignored(reason)
                    self.changed()
                }
            }
        }
    }

    private func markSent(_ index: Int) {
        lines[index].state = .sent(AddresseeReason.toMe)
        sentCount += 1
        changed()
        send(lines[index].id, lines[index].text)
    }

    private func ignore(_ index: Int, _ reason: String) {
        lines[index].state = .ignored(reason)
        changed()
        onIgnored?(lines[index])
    }

    private func context(before id: UUID) -> AddresseeContext {
        guard let index = index(id) else { return AddresseeContext(frontApp: frontApp()) }
        let previous = lines[..<index].filter { !isSecret($0.text) }.suffix(AddresseeFormat.maxContext).map { line -> AddresseeContext.Line in
            switch line.state {
            case .reply: return .init(speaker: .darvis, text: line.text, verdict: nil)
            case .sent: return .init(speaker: .heard, text: line.text, verdict: "보냄")
            case .ignored: return .init(speaker: .heard, text: line.text, verdict: "무시함")
            case .unsure: return .init(speaker: .heard, text: line.text, verdict: "애매함")
            case .judging: return .init(speaker: .heard, text: line.text, verdict: "판단 중")
            }
        }
        let gap = darvisFinishedAt.map { lines[index].heardAt.timeIntervalSince($0) }
        let seconds = gap.flatMap { $0 >= 0 && $0 <= AddresseeRules.followUpWindow * 4 ? Int($0.rounded()) : nil }
        return AddresseeContext(lines: Array(previous), frontApp: frontApp(), secondsSinceDarvis: seconds)
    }

    private func index(_ id: UUID) -> Int? { lines.firstIndex { $0.id == id } }

    private func append(_ line: Line) {
        lines.append(line)
        while lines.count > Self.maxLines, let old = lines.firstIndex(where: { line in
            if case .judging = line.state { return false }
            if case .unsure = line.state { return false }
            return true
        }) { lines.remove(at: old) }
    }

    private func changed() { onChange?() }
}
