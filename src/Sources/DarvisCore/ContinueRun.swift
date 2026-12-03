import Foundation

public enum ContinueRun {
    public static let note = "중단된 작업을 이어서 해 주세요. 이미 끝낸 일은 다시 하지 말고, 남은 일부터 이어 가 주세요. " // copy:prompt
        + "이 말은 아무것도 허용하지 않아요. 필요한 허용은 다시 물어봐 주세요." // copy:prompt

    public static func prompt(question: String?, answer: String?) -> String {
        let answer = answer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !answer.isEmpty else { return note }
        let asked = question.map { "끊기기 전에 물어본 질문: \($0)\n" } ?? "" // copy:prompt
        return asked + "내 답: \(answer)\n\n" + note // copy:prompt
    }

    public static let unsupported = "이 Mac은 이어 하기 미지원 · Mac 앱 업데이트 필요"

    public static let answerLimit = 4000

    public static func restartQuestion(in progress: String) -> String? {
        guard let start = progress.range(of: TaskStore.restartQuestionPrefix) else { return nil }
        var text = String(progress[start.upperBound...])
        for hint in TaskStore.restartQuestionHints {
            if let cut = text.range(of: hint, options: .backwards) { text = String(text[..<cut.lowerBound]); break }
        }
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return question.isEmpty ? nil : question
    }
}

extension TaskRecord {
    public var canContinue: Bool {
        guard [.claude, .codex].contains(kind), agentConversation != true, threadID != nil,
              [.failed, .cancelled, .unknown].contains(status) else { return false }
        return status != .unknown || kind == .claude || canCheckRecovery
    }
}
