import Foundation

public enum KeepGoing {
    public static let maxNotes = 2
    public static let maxAnswerLength = 400

    public static let note = "Continue with the remaining steps of your plan. " // copy:prompt
        + "This message approves nothing: any push, merge, deploy, release, delete, send, payment or change to secrets, keys or logins still needs an approval request to Alex, so ask for it and wait. " // copy:prompt
        + "If nothing is left, say so in one line and stop. Reply in the language you have been using." // copy:prompt

    public enum Reason: String, Codable, Sendable, Equatable {
        case notCoding, notCompleted, waitingOnAlex, steerAfterWaiting, noSignal, risky, capReached, sendFailed
        case stoppedByAlex
        public var shownLine: String? {
            switch self {
            case .capReached: "자동 계속 2번 했어요 · 확인 필요"
            case .risky: "위험한 작업 요청 · 직접 확인"
            case .sendFailed: "자동 계속 못 보냄 · 확인 필요"
            default: nil
            }
        }
    }

    public enum Decision: Equatable, Sendable {
        case continueRun
        case stop(Reason)
    }

    public struct Input: Sendable {
        public var status: TaskStatus
        public var kind: TaskKind
        public var agentConversation: Bool
        public var waitingOnAlex: Bool
        public var plan: [AgentPlanItem]
        public var finalText: String
        public var notesSoFar: Int
        public var steerAfterWaiting: Bool
        public init(status: TaskStatus, kind: TaskKind, agentConversation: Bool, waitingOnAlex: Bool, plan: [AgentPlanItem],
                    finalText: String, notesSoFar: Int, steerAfterWaiting: Bool) {
            self.status = status; self.kind = kind; self.agentConversation = agentConversation; self.waitingOnAlex = waitingOnAlex
            self.plan = plan; self.finalText = finalText; self.notesSoFar = notesSoFar; self.steerAfterWaiting = steerAfterWaiting
        }
    }

    public static func decide(_ input: Input) -> Decision {
        guard input.kind.isCodingAgent, input.kind != .acp, !input.agentConversation else { return .stop(.notCoding) }
        guard input.status == .completed else { return .stop(.notCompleted) }
        guard !input.waitingOnAlex else { return .stop(.waitingOnAlex) }
        guard !input.steerAfterWaiting else { return .stop(.steerAfterWaiting) }
        let open = input.plan.filter { $0.status != .completed }
        guard !open.isEmpty || textSignal(input.finalText) else { return .stop(.noSignal) }
        guard !isRisky(([input.finalText] + open.map(\.text)).joined(separator: "\n")) else { return .stop(.risky) }
        guard input.notesSoFar < maxNotes else { return .stop(.capReached) }
        return .continueRun
    }

    static func textSignal(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count < maxAnswerLength, let sentence = lastSentence(text) else { return false }
        let lower = sentence.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if questionWords.contains(where: { lower.hasPrefix($0 + " ") }) || koreanQuestionWords.contains(where: { lower.contains($0) }) { return false }
        if lower.contains(" or ") || lower.contains("아니면") || lower.contains("또는") { return false }
        if lower.hasPrefix("if ") || lower.contains(" if ") || lower.contains("let me know") || lower.contains("다면") || lower.contains("하시면")
            || lower.contains("주시면") || lower.contains("주세요") { return false }
        if lower.hasSuffix("?") {
            if asks.contains(where: { lower.hasPrefix($0) || lower.contains(" " + $0) }) { return true }
            return lower.hasSuffix("까요?")
        }
        if announces.contains(where: { lower.hasPrefix($0) || lower.contains(" " + $0) }) { return true }
        let ending = lower.trimmingCharacters(in: CharacterSet(charactersIn: ".!~ "))
        return koreanNext.contains(where: { lower.contains($0) }) && ["게요", "겠습니다", "겠어요"].contains(where: { ending.hasSuffix($0) })
    }

    static func lastSentence(_ text: String) -> String? {
        let marks = CharacterSet(charactersIn: "*_`~#>")
        guard let line = text.split(whereSeparator: \.isNewline)
            .map({ String(String.UnicodeScalarView($0.unicodeScalars.filter { !marks.contains($0) })).trimmingCharacters(in: .whitespaces) })
            .last(where: { !$0.isEmpty }) else { return nil }
        var sentences: [String] = [], current = ""
        for character in line {
            current.append(character)
            if ".!?。".contains(character) { sentences.append(current); current = "" }
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { sentences.append(current) }
        return sentences.map { $0.trimmingCharacters(in: .whitespaces) }.last(where: { $0.count > 1 })
    }

    static func isRisky(_ text: String) -> Bool {
        let lower = text.lowercased()
        if koreanRisky.contains(where: { lower.contains($0) }) { return true }
        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "-" }).map(String.init)
        if words.contains(where: { word in riskyWords.contains(word) || riskyStems.contains(where: { word.hasPrefix($0) && word.count <= $0.count + 4 }) }) {
            return true
        }
        return riskyPhrases.contains(where: { lower.contains($0) })
    }

    static let questionWords = ["which", "what", "where", "who", "whom", "whose", "how", "when", "why"]
    static let koreanQuestionWords = ["어떤", "어느", "무엇", "뭘", "뭐", "어디", "언제", "누구", "어떻게", "왜", "몇"]
    static let asks = ["shall i", "should i continue", "should i proceed", "should i go ahead", "should i keep going", "should i move on",
                       "want me to", "would you like me to", "can i proceed", "may i proceed", "ok to proceed", "okay to proceed",
                       "ready for me to", "continue?", "proceed?", "keep going?", "go ahead?"]
    static let announces = ["i'll ", "i will ", "i'm going to ", "i am going to ", "let me ", "next is ", "next up", "next, ", "now i'll",
                            "now running", "i'm about to "]
    static let koreanNext = ["이제", "다음으로", "다음은", "이어서", "계속", "바로", "진행", "먼저", "지금"]
    static let riskyWords: Set<String> = ["rm", "dm", "pay", "pays", "paid", "paying", "buy", "buying", "bought", "send", "sends", "sending",
                                          "sent", "post", "posts", "posted", "posting", "drop", "drops", "dropped", "dropping", "mail",
                                          "mails", "mailed", "wipe", "wiped", "wiping", "key", "keys", "ship", "ships", "shipped", "shipping"]
    static let riskyStems = ["push", "merg", "deploy", "releas", "publish", "delet", "remov", "forc", "reset", "eras", "uninstall", "email",
                             "e-mail", "messag", "tweet", "payment", "purchas", "charg", "checkout", "subscrib", "secret", "token",
                             "password", "credential", "login", "logout", "rotat", "revok"]
    static let riskyPhrases = ["log in", "sign in", "sign out", "git reset", "--force"]
    static let koreanRisky = ["푸시", "머지", "병합", "배포", "릴리스", "릴리즈", "출시", "게시", "공개", "삭제", "지우", "지울", "지워", "제거",
                              "강제", "초기화", "리셋", "보내", "보낼", "보낸", "전송", "발송", "메일", "메시지", "올리", "올릴",
                              "결제", "구매", "구입", "비밀", "시크릿", "키", "토큰", "로그인", "인증"]
}

public struct KeepGoingMark: Codable, Sendable, Equatable {
    public var noteID: UUID?
    public var startedAt: Date?
    public var sentAt: Date?
    public var followUpTaskID: UUID?
    public var failure: String?
    public var stopped: KeepGoing.Reason?
    public init(noteID: UUID? = nil, startedAt: Date? = nil, sentAt: Date? = nil, followUpTaskID: UUID? = nil,
                failure: String? = nil, stopped: KeepGoing.Reason? = nil) {
        self.noteID = noteID; self.startedAt = startedAt; self.sentAt = sentAt; self.followUpTaskID = followUpTaskID
        self.failure = failure; self.stopped = stopped
    }
    enum CodingKeys: String, CodingKey { case noteID, startedAt, sentAt, followUpTaskID, failure, stopped }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        noteID = try container.decodeIfPresent(UUID.self, forKey: .noteID)
        startedAt = try container.decodeIfPresent(Date.self, forKey: .startedAt)
        sentAt = try container.decodeIfPresent(Date.self, forKey: .sentAt)
        followUpTaskID = try container.decodeIfPresent(UUID.self, forKey: .followUpTaskID)
        failure = try container.decodeIfPresent(String.self, forKey: .failure)
        stopped = try container.decodeIfPresent(String.self, forKey: .stopped).map { KeepGoing.Reason(rawValue: $0) ?? .noSignal }
    }
}
