import Foundation

public enum CallMode {
    public static let enabledKey = "darvis.call.enabled"
    public static let shareScreenKey = "darvis.call.shareScreen"
    public static let enabledSetting = Setting(enabledKey, default: true)
    public static let shareScreenSetting = Setting(shareScreenKey, default: true)

    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        enabledSetting.value(in: defaults)
    }

    public static let xaiRealtimeKey = "darvis.call.xaiRealtime"
    public static let xaiRealtimeSetting = Setting(xaiRealtimeKey, default: false)

    public static func usesXAIRealtime(_ defaults: UserDefaults = .standard) -> Bool {
        xaiRealtimeSetting.value(in: defaults)
    }

    public static func sharesScreen(_ defaults: UserDefaults = .standard) -> Bool {
        shareScreenSetting.value(in: defaults)
    }

    public static let styleKey = "darvis.call.style"
    public static let styleSetting = Setting(styleKey, default: Style.full.rawValue)

    public enum Style: String, CaseIterable, Sendable {
        case full, lite

        public var title: String {
            switch self {
            case .full: return "기본"
            case .lite: return "라이트"
            }
        }
    }

    public static func style(_ defaults: UserDefaults = .standard) -> Style {
        Style(rawValue: styleSetting.value(in: defaults)) ?? .full
    }

    public static func isOpenRequest(_ text: String) -> Bool {
        let flat = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?~ ")).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard !flat.isEmpty, flat.count <= 30 else { return false }
        let pattern = #"^(?:(?:darvis|다비스|자비스)\s*,?\s*)?(?:우리\s*)?(?:통화\s*(?:하자|할래|해\s*줘|해|시작(?:해\s*줘|하자|해)?|모드(?:로|\s*켜\s*줘|\s*켜|\s*시작|\s*열어\s*줘)?|창\s*열어\s*줘|창\s*열어)|call\s*mode|start\s*(?:a\s*)?call)$"#
        return flat.range(of: pattern, options: .regularExpression) != nil
    }
}

public struct VoiceActivityDetector: Sendable, Equatable {
    public struct Config: Sendable, Equatable {
        public var startMargin: Double = 10
        public var speakingMargin: Double = 18
        public var startHold: Double = 0.15
        public var speakingHold: Double = 0.30
        public var endSilence: Double = 0.8
        public var minimumVoice: Double = 0.3
        public var cap: Double = 60
        public var floorRiseSeconds: Double = 4
        public var speechFloorRiseSeconds: Double = 8
        public var floorRange: ClosedRange<Double> = -80 ... -25
        public var initialFloor: Double = -55
        public init() {}

        public static let callEndSilence: Double = 0.40

        public static var call: Config {
            var config = Config()
            config.endSilence = callEndSilence
            return config
        }
    }

    public enum Event: Sendable, Equatable {
        case none
        case started(bargeIn: Bool)
        case ended(voiced: Double, total: Double, capped: Bool)
        case dropped(voiced: Double)
    }

    public var config: Config
    public private(set) var floor: Double
    public private(set) var inSpeech = false
    public private(set) var onsetLead: Double = 0
    private var above: Double = 0
    private var silence: Double = 0
    private var voiced: Double = 0
    private var total: Double = 0
    public private(set) var bargeInSegment = false
    private var sustainedReported = false

    public mutating func takeSustained(threshold: Double = BargeInDuck.cutVoiced) -> Bool {
        guard inSpeech, bargeInSegment, !sustainedReported, voiced >= threshold else { return false }
        sustainedReported = true
        return true
    }

    public init(config: Config = Config()) {
        self.config = config
        floor = config.initialFloor
    }

    public static func decibels(rms: Double) -> Double { rms > 0.000_001 ? 20 * log10(rms) : -120 }

    public mutating func reset() {
        inSpeech = false; above = 0; silence = 0; voiced = 0; total = 0
        bargeInSegment = false; sustainedReported = false
    }

    public var isRising: Bool { !inSpeech && above > 0 }

    public mutating func feed(level: Double, duration: Double, speaking: Bool) -> Event {
        let margin = speaking ? config.speakingMargin : config.startMargin
        if !inSpeech {
            if level > floor + margin {
                above += duration
                if above >= (speaking ? config.speakingHold : config.startHold) {
                    inSpeech = true
                    onsetLead = above
                    silence = 0; voiced = above; total = above; above = 0
                    bargeInSegment = speaking; sustainedReported = false
                    return .started(bargeIn: speaking)
                }
            } else {
                above = 0
                adaptFloor(level, duration: duration, rise: config.floorRiseSeconds)
            }
            return .none
        }
        total += duration
        adaptFloor(level, duration: duration, rise: config.speechFloorRiseSeconds)
        if level > floor + margin - 4 { voiced += duration; silence = 0 } else { silence += duration }
        if total >= config.cap {
            let event = Event.ended(voiced: voiced, total: total, capped: true)
            reset()
            return event
        }
        if silence >= config.endSilence {
            let event: Event = voiced >= config.minimumVoice ? .ended(voiced: voiced, total: total, capped: false) : .dropped(voiced: voiced)
            reset()
            return event
        }
        return .none
    }

    private mutating func adaptFloor(_ level: Double, duration: Double, rise: Double) {
        let clamped = min(max(level, config.floorRange.lowerBound), config.floorRange.upperBound)
        if clamped < floor { floor += (clamped - floor) * min(1, duration / 0.3) }
        else { floor += (clamped - floor) * min(1, duration / max(0.01, rise)) }
    }
}

public enum HandsFreeFilter {
    public enum Verdict: Sendable, Equatable {
        case send(String)
        case drop(String)
    }

    static let hallucinations: Set<String> = [
        "감사합니다", "고맙습니다", "감사해요", "네", "아", "음", "어",
        "시청해주셔서감사합니다", "구독과좋아요부탁드립니다", "구독좋아요알림설정", "다음영상에서만나요",
        "thankyou", "thankyouforwatching", "thanksforwatching", "thanks", "you", "bye", "byebye", "pleasesubscribe",
        "mbc뉴스", "kbs뉴스", "자막제공", "자막"
    ]

    public static func normalized(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    public static func verdict(_ transcript: String, recentSpoken: [String], expectsAnswer: Bool = false) -> Verdict {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let flat = normalized(text)
        guard !flat.isEmpty else { return .drop("empty") }
        if expectsAnswer, SpokenApprovalAnswer.looksLikeAnswer(text), !isEcho(flat, recentSpoken) { return .send(text) }
        if hallucinations.contains(flat) { return .drop("hallucination") }
        if flat.contains("구독") && (flat.contains("좋아요") || flat.contains("알림")) { return .drop("hallucination") }
        if flat.contains("시청해주셔서") || flat.contains("forwatching") { return .drop("hallucination") }
        if isEcho(flat, recentSpoken) { return .drop("echo") }
        return .send(text)
    }

    static func isEcho(_ flat: String, _ recentSpoken: [String]) -> Bool {
        for spoken in recentSpoken.suffix(8) {
            let said = normalized(spoken)
            guard said.count >= 2 else { continue }
            if said.contains(flat) && flat.count >= max(2, said.count / 4) { return true }
            if similarity(flat, said) >= 0.6 { return true }
        }
        return false
    }

    public static func similarity(_ a: String, _ b: String) -> Double {
        func bigrams(_ s: String) -> [String: Int] {
            let chars = Array(s)
            guard chars.count >= 2 else { return chars.isEmpty ? [:] : [String(chars): 1] }
            var result: [String: Int] = [:]
            for index in 0..<(chars.count - 1) { result[String(chars[index...index + 1]), default: 0] += 1 }
            return result
        }
        let left = bigrams(a), right = bigrams(b)
        let total = left.values.reduce(0, +) + right.values.reduce(0, +)
        guard total > 0 else { return 0 }
        let shared = left.reduce(0) { $0 + min($1.value, right[$1.key] ?? 0) }
        return Double(2 * shared) / Double(total)
    }
}

public enum CallMic: Sendable, Equatable {
    case live, muted
    case stopped
    public var toggled: CallMic { self == .live ? .muted : .live }
    public var isOff: Bool { self != .live }
}

public struct CallClosePhase: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case idle
        case closing(reopen: Bool)
    }
    public private(set) var state = State.idle
    public init() {}

    public var isClosing: Bool { state != .idle }

    public mutating func beginClose() -> Bool {
        guard state == .idle else { return false }
        state = .closing(reopen: false)
        return true
    }

    public mutating func requestOpen() -> Bool {
        guard isClosing else { return true }
        state = .closing(reopen: true)
        return false
    }

    public mutating func finishClose() -> Bool {
        defer { state = .idle }
        return state == .closing(reopen: true)
    }
}

public struct HandsFreeConditions: Sendable, Equatable {
    public var windowOpen = false
    public var mic = CallMic.live
    public var pushToTalk = false
    public var thoughtRecording = false
    public var textGrabbing = false
    public var hasInputDevice = true
    public var microphoneAllowed = true
    public var speechAllowed = true
    public init() {}

    public enum Pause: String, Sendable, Equatable {
        case closed, muted, pushToTalk, thought, textGrab, stopped, noDevice, permission, speechPermission
        public var line: String {
            switch self {
            case .closed: return ""
            case .muted: return "마이크 꺼짐 · 마이크 켜기로 다시 듣기"
            case .pushToTalk: return "누른 채 말하는 중"
            case .thought: return "생각 녹음 중에는 듣지 않아요"
            case .textGrab: return "화면 글자 복사 중"
            case .stopped: return "멈춤 · 마이크 버튼으로 다시 듣기"
            case .noDevice: return "마이크를 찾지 못했어요 · 글로 써 주세요"
            case .permission: return "마이크 권한이 없어요 · 시스템 설정에서 Darvis를 허용해 주세요"
            case .speechPermission: return "음성 인식 권한이 없어요 · 시스템 설정에서 Darvis를 허용해 주세요"
            }
        }
    }

    public var pause: Pause? {
        if !windowOpen { return .closed }
        if !microphoneAllowed { return .permission }
        if !speechAllowed { return .speechPermission }
        if !hasInputDevice { return .noDevice }
        if mic == .stopped { return .stopped }
        if mic == .muted { return .muted }
        if pushToTalk { return .pushToTalk }
        if thoughtRecording { return .thought }
        if textGrabbing { return .textGrab }
        return nil
    }
}

public struct ConversationStep: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable { case running, done, failed }
    public var id: UUID
    public var tool: String
    public var verb: String
    public var target: String
    public var result: String?
    public var state: State
    public var acts: Bool
    public var at: Date
    public var thumbnail: Data?

    public init(id: UUID = UUID(), tool: String, verb: String, target: String, result: String? = nil, state: State = .running,
                acts: Bool = false, at: Date = Date(), thumbnail: Data? = nil) {
        self.id = id; self.tool = tool; self.verb = verb; self.target = target; self.result = result
        self.state = state; self.acts = acts; self.at = at; self.thumbnail = thumbnail
    }

    public static let actingTools = Set(ConversationToolCatalog.all.filter { $0.screen == .acts }.map(\.name))
    public static let screenTools = Set(ConversationToolCatalog.all.filter { $0.screen != .none }.map(\.name))
    public var usesScreen: Bool { Self.screenTools.contains(tool) }
}

public struct ConversationPlan: Codable, Sendable, Equatable {
    public var title: String
    public var steps: [AgentPlanItem]
    public var startedAt: Date
    public init(title: String, steps: [AgentPlanItem], startedAt: Date = Date()) {
        self.title = title; self.steps = steps; self.startedAt = startedAt
    }
    public var done: Int { steps.filter { $0.status == .completed }.count }
    public var progressLine: String {
        guard !steps.isEmpty else { return "" }
        if done == steps.count { return "\(steps.count) / \(steps.count) 단계 · 끝" }
        let current = (steps.firstIndex { $0.status == .inProgress } ?? done) + 1
        return "\(min(current, steps.count)) / \(steps.count) 단계"
    }
    public var fraction: Double { steps.isEmpty ? 0 : Double(done) / Double(steps.count) }

    public static func shown(_ steps: [AgentPlanItem], running: Bool) -> [AgentPlanItem] {
        var result = steps
        if let first = steps.firstIndex(where: { $0.status == .inProgress }) {
            for index in result.indices where index != first && result[index].status == .inProgress { result[index].status = .pending }
        } else if running, let next = steps.firstIndex(where: { $0.status != .completed }) {
            result[next].status = .inProgress
        }
        return result
    }

    public static func nowLine(steps: [ConversationStep], plan: ConversationPlan?, running: Bool) -> String? {
        guard running else { return nil }
        if let step = steps.last, step.state == .running, step.tool != "approval" {
            return step.target.isEmpty ? "\(step.verb) 중…" : "\(step.verb) · \(step.target)"
        }
        if let plan, let item = shown(plan.steps, running: true).first(where: { $0.status == .inProgress }) { return item.text }
        return nil
    }
}

public enum CallApproval {
    public static let sendWords = SpokenApprovalGate.classWords.flatMap(\.1)
    public static let screenTarget = "Mac 화면"

    public static func binding(action: String, bundleID: String?, label: String) -> String? {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bundleID, !bundleID.isEmpty, !label.isEmpty, !isSendClass(label) else { return nil }
        return [action, bundleID, label].joined(separator: "|")
    }

    public static func isMoneyOrSend(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return SpokenApprovalGate.classWords.contains { ($0.0 == .pay || $0.0 == .send) && $0.1.contains { lowered.contains($0) } }
    }

    static let confirmWords = ["confirm", "continue", "proceed", "ok", "done", "next", "complete", "확인", "계속", "진행", "완료", "다음"]

    public static func isGenericConfirm(_ text: String) -> Bool {
        let lowered = text.lowercased()
        let words = lowered.split { !$0.isLetter || !$0.isASCII }
        return confirmWords.contains { word in word.first?.isASCII == true ? words.contains { $0.hasPrefix(word) } : lowered.contains(word) }
    }

    static func isSendClass(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return sendWords.contains { lowered.contains($0) }
    }

    public static func gateText(_ label: String, limit: Int = 60) -> String {
        let shown = String(label.prefix(limit))
        guard let word = SpokenApprovalGate.classifyingWord(in: label), !shown.lowercased().contains(word) else { return shown }
        return shown + " · " + word
    }

    public static func offersStanding(_ approval: CodexApprovalRequest) -> Bool {
        guard approval.kind == .browser, approval.cwd == screenTarget, let command = approval.command,
              let standing = approval.standing, !standing.isEmpty else { return false }
        return !isSendClass(command) && !isSendClass(standing)
    }

    public static func standingKey(_ approval: CodexApprovalRequest) -> String? {
        offersStanding(approval) ? approval.standing : nil
    }
}

public enum SpokenApprovalAnswer {
    public struct Answer: Sendable, Equatable {
        public let choice: Int
        public let followUp: String?
        public init(choice: Int, followUp: String? = nil) { self.choice = choice; self.followUp = followUp }
    }

    public static let ordinaryYes: Set<String> = [
        "응해줘", "응해", "네해줘", "네해주세요", "예해주세요", "좋아해줘", "그래해줘", "이번만", "이번만허용", "이번만허용해줘",
        "네이번만", "응이번만", "첫번째", "첫번째로", "일번", "1번", "진행해", "진행해줘", "응진행해", "응진행해줘", "네진행해주세요",
        "허용해줘", "응허용해줘", "네허용해주세요", "허락해줘", "응허락해줘"]
    public static let actionYes: [SpokenApprovalGate.ActionClass: Set<String>] = [
        .send: ["보내", "보내줘", "응보내", "응보내줘", "네보내줘", "보내주세요", "네보내주세요", "전송해줘", "응전송해줘", "네전송해주세요"],
        .pay: ["결제해", "결제해줘", "응결제해줘", "네결제해줘", "결제해주세요", "네결제해주세요", "구매해줘", "응구매해줘"],
        .delete: ["지워", "지워줘", "응지워줘", "네지워줘", "삭제해", "삭제해줘", "응삭제해줘", "네삭제해줘", "삭제해주세요", "네삭제해주세요"],
        .merge: ["머지", "머지해줘", "병합", "병합해줘", "merge"]]
    public static let standingYes: Set<String> = ["두번째", "두번째로", "2번", "계속허용", "계속허용해줘", "이작업동안계속",
                                                  "이작업동안계속허용", "이작업동안계속해줘"]
    public static let bareYes: Set<String> = ["네", "응", "예", "어", "좋아", "그래", "넵", "넹", "ok", "okay", "yes", "yeah", "해", "돼"]
    static let interruptions = ["잠깐", "잠시만", "기다려", "wait", "holdon"]
    static let negation = #"^\s*(?:아니(?:요|오|야)?|아뇨|안\s*돼(?:요)?|하지\s*마(?:세요)?|취소(?:해\s*줘)?|멈춰|그만(?:해)?|말고|세\s*번째|3\s*번|삼\s*번|다르게(?:\s*해\s*줘|\s*할게)?|no(?=$|[\s,.!?]))"#

    public static func isQuestion(_ text: String) -> Bool {
        if CodingIntent.isQuestion(text) { return true }
        if text.contains("?") || text.contains("？") { return true }
        let flat = normalized(text)
        return ["까", "까요", "냐", "니", "나요", "할래", "할래요", "줄래", "줄래요", "을래", "는지"].contains { flat.hasSuffix($0) }
    }

    public static func normalized(_ text: String) -> String {
        let folded = text.precomposedStringWithCanonicalMapping.lowercased()
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
                && !CharacterSet.symbols.contains($0)
        }))
    }

    public enum Heard: Sendable, Equatable {
        case answer(Answer)
        case interrupted
        case bareYes
        case needsActionWord
        case needsTap
        case none
    }

    public static func hear(_ text: String, actionClass: SpokenApprovalGate.ActionClass?,
                            tapOnly: SpokenApprovalGate.ActionClass? = nil, typed: Bool = false) -> Heard {
        let trimmed = text.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        let flat = normalized(trimmed)
        guard !flat.isEmpty, flat.count <= 60 else { return .none }
        if let range = trimmed.lowercased().range(of: negation, options: .regularExpression) {
            let offset = trimmed.lowercased().distance(from: trimmed.lowercased().startIndex, to: range.upperBound)
            let rest = String(trimmed.dropFirst(offset)).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?~…\"'“”").union(.whitespacesAndNewlines))
            return .answer(Answer(choice: 3, followUp: rest.isEmpty ? nil : rest))
        }
        if isQuestion(trimmed) { return .none }
        if interruptions.contains(where: { flat.contains($0) }) { return .interrupted }
        if typed {
            if flat == "1" { return .answer(Answer(choice: 1)) }
            if flat == "2" { return .answer(Answer(choice: 2)) }
            if flat == "3" { return .answer(Answer(choice: 3)) }
            if actionClass == nil,
               bareYes.contains(flat) || ordinaryYes.contains(flat) || actionYes.values.contains(where: { $0.contains(flat) }) {
                return .answer(Answer(choice: 1))
            }
            if let actionClass, actionYes[actionClass]?.contains(flat) == true { return .answer(Answer(choice: 1)) }
            if let tapOnly, actionClass != nil, actionYes[tapOnly]?.contains(flat) == true { return .answer(Answer(choice: 1)) }
        }
        let tapClass = tapOnly ?? (actionClass == .send || actionClass == .merge ? actionClass : nil)
        if !typed, let tapClass {
            if actionYes[tapClass]?.contains(flat) == true || actionClass.flatMap({ actionYes[$0] })?.contains(flat) == true
                || standingYes.contains(flat) || ordinaryYes.contains(flat) || bareYes.contains(flat) {
                return .needsTap
            }
            return .none
        }
        if standingYes.contains(flat) { return .answer(Answer(choice: 2)) }
        if let actionClass {
            if actionYes[actionClass]?.contains(flat) == true { return .answer(Answer(choice: 1)) }
            return ordinaryYes.contains(flat) || bareYes.contains(flat) ? .needsActionWord : .none
        }
        if ordinaryYes.contains(flat) { return .answer(Answer(choice: 1)) }
        return bareYes.contains(flat) ? .bareYes : .none
    }

    public static func parse(_ text: String) -> Answer? {
        if case .answer(let answer) = hear(text, actionClass: nil) { return answer }
        return nil
    }

    public static func looksLikeAnswer(_ text: String) -> Bool {
        switch hear(text, actionClass: nil) {
        case .none: return actionYes.values.contains { $0.contains(normalized(text)) }
        default: return true
        }
    }
}

public enum SpokenApprovalGate {
    public static let minimumVoiced = 0.45
    public static let actionWordLine = "보내기·결제·삭제: 말로 '보내줘' · 키 1"
    public static let tapLine = "보내기·머지: 화면에서 키 1 · 말로는 확정 안 됨"
    public static let bareYesLine = "말로 '응 해줘' · 키 1"
    public static let unclearLine = "다시 말해 주세요 · '응 해줘' 또는 '아니'"

    public enum ActionClass: String, Sendable, Equatable { case send, pay, delete, merge }

    public static func acceptsOnSilence() -> Bool { false }

    public enum Outcome: Sendable, Equatable {
        case decide(SpokenApprovalAnswer.Answer)
        case notForThisApproval
        case tooShort
        case needsActionWord
        case needsTap
        case bareYes
        case unclear
    }

    static let classWords: [(ActionClass, [String])] = [
        (.pay, ["buy", "pay", "구매", "결제", "purchase", "checkout", "check out", "place order", "place your order", "order now", "subscribe",
                "donate", "주문", "송금", "이체", "구독", "기부", "transfer"]), (.delete, ["delete", "삭제", "지우기", "지워", "empty trash", "비우기", "erase", "permanently", "영구"]),
        (.merge, ["merge", "머지", "병합"]),
        (.send, ["send", "submit", "post", "보내기", "전송", "제출", "게시"])]

    private static func normalizedForMatch(_ text: String) -> String {
        let folded = text.lowercased()
        let invisibles: Set<UInt32> = [0x00AD, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF]
        guard folded.unicodeScalars.contains(where: { invisibles.contains($0.value) }) else { return folded }
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { !invisibles.contains($0.value) }))
    }

    public static func classifyingWord(in text: String) -> String? {
        let lowered = normalizedForMatch(text)
        for (_, words) in classWords {
            if let word = words.first(where: { lowered.contains($0) }) { return word }
        }
        return nil
    }

    public static func actionClass(in text: String) -> ActionClass? {
        guard let word = classifyingWord(in: text) else { return nil }
        return classWords.first { $0.1.contains(word) }?.0
    }

    public static func tapOnlyClass(in text: String) -> ActionClass? {
        let lowered = normalizedForMatch(text)
        return [ActionClass.merge, .send].first { klass in
            classWords.contains { $0.0 == klass && $0.1.contains { lowered.contains($0) } }
        }
    }

    public static func actionClass(_ approval: CodexApprovalRequest) -> ActionClass? {
        actionClass(in: words(approval))
    }

    static func words(_ approval: CodexApprovalRequest) -> String {
        (approval.command ?? "") + " " + (approval.standing ?? "")
    }

    public struct Spoken: Sendable, Equatable {
        public let approvalID: UUID?
        public let voiced: Double
        public init(approvalID: UUID?, voiced: Double) { self.approvalID = approvalID; self.voiced = voiced }
    }

    public static func evaluate(_ text: String, approval: CodexApprovalRequest, spoken: Spoken?) -> Outcome {
        if let spoken {
            guard spoken.approvalID == approval.id else { return .notForThisApproval }
            guard spoken.voiced >= minimumVoiced else { return .tooShort }
        }
        switch SpokenApprovalAnswer.hear(text, actionClass: actionClass(approval), tapOnly: tapOnlyClass(in: words(approval)),
                                         typed: spoken == nil) {
        case .answer(let answer): return .decide(answer)
        case .needsActionWord: return .needsActionWord
        case .needsTap: return .needsTap
        case .bareYes: return .bareYes
        case .interrupted, .none: return .unclear
        }
    }
}

public struct ShownApproval: Sendable, Equatable, Hashable {
    public let taskID: UUID
    public let approvalID: UUID
    public let digest: String
    public init?(taskID: UUID, approvalID: UUID, digest: String?) {
        guard let digest, !digest.isEmpty else { return nil }
        self.taskID = taskID; self.approvalID = approvalID; self.digest = digest
    }
    public init?(pendingOf task: TaskRecord) {
        guard task.status == .awaitingApproval, let approval = task.pendingApproval else { return nil }
        self.init(taskID: task.id, approvalID: approval.id, digest: approval.proposalDigest)
    }
}

public struct ApprovalTimeline: Sendable, Equatable {
    public private(set) var entries: [(at: Double, id: UUID?, digest: String?, task: UUID?)] = []
    public init() {}

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entries.count == rhs.entries.count
            && zip(lhs.entries, rhs.entries).allSatisfy { $0.at == $1.at && $0.id == $1.id && $0.digest == $1.digest && $0.task == $1.task }
    }

    public mutating func note(_ id: UUID?, digest: String? = nil, task: UUID? = nil, at: Double) {
        if let last = entries.last, last.id == id, last.digest == digest, last.task == task { return }
        entries.append((at, id, digest, task))
        if entries.count > 32 { entries.removeFirst(entries.count - 32) }
    }

    public func approval(at time: Double) -> UUID? {
        entries.last { $0.at <= time }?.id
    }

    public func digest(at time: Double) -> String? {
        entries.last { $0.at <= time }?.digest
    }

    public func task(at time: Double) -> UUID? {
        entries.last { $0.at <= time }?.task
    }
}
