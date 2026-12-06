import Foundation

public enum CallTurnJoin {
    public static let graceEndSilence: TimeInterval = 0.70
    public static let holdCap: TimeInterval = 20
    public static let startReportLag: TimeInterval = max(VoiceActivityDetector.Config().startHold, VoiceActivityDetector.Config().speakingHold) + 0.10
    public static let countdownWaitCap: TimeInterval = 15

    static let finalSyllables: Set<Character> = [
        "다", "요", "줘", "까", "죠", "니", "래", "자", "라", "해", "봐", "냐", "네", "지", "군", "게", "야", "세", "셔",
        "오", "소", "음", "함", "됨", "임", "렴", "걸"
    ]
    static let openWords: Set<String> = ["and", "but", "so", "or", "then", "because", "with", "to", "the", "a", "an", "of", "for", "plus"]

    public static func endsSentence(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return true }
        if ".?!。？！".contains(last) { return true }
        if ",，、…~-".contains(last) { return false }
        let word = trimmed.split(whereSeparator: { $0.isWhitespace }).last.map(String.init) ?? trimmed
        let core = word.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols))
        guard let end = core.last else { return true }
        if core.hasSuffix("으니") { return false }
        if let scalar = end.unicodeScalars.first, (0xAC00...0xD7A3).contains(scalar.value) {
            if end == "게" {
                let chars = Array(core)
                guard chars.count >= 2, let previous = chars[chars.count - 2].unicodeScalars.first,
                      (0xAC00...0xD7A3).contains(previous.value) else { return false }
                return (previous.value - 0xAC00) % 28 == 8
            }
            return finalSyllables.contains(end)
        }
        if end.isLetter, end.isASCII { return !openWords.contains(core.lowercased()) }
        return true
    }

    public enum Step: Equatable, Sendable {
        case deliver
        case holdForNext
        case waitUntil(Date)
    }

    public static func step(text: String, endedAt: Date, nextStartedAt: Date?, now: Date, answering: Bool,
                            endSilence: TimeInterval = VoiceActivityDetector.Config.callEndSilence) -> Step {
        guard !answering, !endsSentence(text) else { return .deliver }
        let deadline = endedAt.addingTimeInterval(max(0, graceEndSilence - endSilence))
        if let next = nextStartedAt { return next <= deadline ? .holdForNext : .deliver }
        let reportBy = deadline.addingTimeInterval(startReportLag)
        return now < reportBy ? .waitUntil(reportBy) : .deliver
    }

    public static func countdownWaits(lineEndedAt: Date, pendingVoice: [Date], voiceRising: Bool = false, countdownStarted: Date,
                                      now: Date) -> Bool {
        guard now < countdownStarted.addingTimeInterval(CallVisible.countdown + countdownWaitCap) else { return false }
        return voiceRising || pendingVoice.contains { $0 > lineEndedAt }
    }

    public static func joined(_ first: String, _ second: String) -> String {
        let left = first.trimmingCharacters(in: .whitespacesAndNewlines), right = second.trimmingCharacters(in: .whitespacesAndNewlines)
        if left.isEmpty { return right }
        if right.isEmpty { return left }
        return left + " " + right
    }

    public static func appending(_ line: String, to send: CallVisibleSend) -> CallVisibleSend? {
        let words = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return nil }
        let body = joined(send.body, words)
        func insert(into text: String) -> String {
            guard !send.body.isEmpty, let range = text.range(of: send.body, options: .backwards) else { return joined(text, words) }
            return text.replacingCharacters(in: range, with: body)
        }
        var next = send
        switch send.kind {
        case .newJob(let text): next.kind = .newJob(insert(into: text))
        case .steer(let jobID, let text): next.kind = .steer(jobID: jobID, text: insert(into: text))
        case .cancel: return nil
        }
        next.body = body
        next.risky = CallVisible.isRisky(body)
        return next
    }
}

public enum CallCardLine: Equatable, Sendable {
    case route
    case control
    case join
    case keep(reason: String)
}

public enum CallCardReason {
    public static let picker = "번호 기다리는 중 · 안 보냄"
    public static let held = "허용 기다리는 중 · 안 보냄"
    public static let justSent = "방금 보냄 · 안 보냄"
    public static let joinRefused = "붙이기 실패 · 안 보냄"
    public static func joined(_ jobID: String) -> String { "\(jobID)번에 붙임" }
}
