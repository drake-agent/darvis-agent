import Foundation
import DarvisCore

package enum QuestionReplyChips {
    private static let koreanOpen = ["어느", "어떤", "어떻게", "무엇", "무슨", "뭘", "뭐", "언제", "어디", "누가", "누구", "왜", "몇", "얼마", "아니면"]
    private static let koreanNegative = ["말까", "않을까", "않나", "안 할까", "안 될까"]
    private static let koreanAct = ["까요", "까", "래요", "돼요"]  // copy:prompt
    private static let koreanConfirm = ["나요", "죠", "가요"]  // copy:prompt
    private static let englishAsk = ["should i ", "should we ", "can i ", "can we ", "could i ", "could we ", "may i ",
                                     "shall i ", "shall we ", "do you want ", "would you like ", "want me to ", "is it ok"]
    private static let englishOpen = [" or ", "n't ", " not "]

    package static func replies(for question: CodexInputQuestion) -> [String] {
        guard question.options.isEmpty, question.allowsFreeText, let sentence = lastSentence(question.question) else { return [] }
        if sentence.unicodeScalars.contains(where: { (0xAC00...0xD7A3).contains($0.value) }) {
            guard !koreanOpen.contains(where: sentence.contains), !koreanNegative.contains(where: sentence.contains) else { return [] }
            if koreanConfirm.contains(where: sentence.hasSuffix) { return ["네, 맞아요", "아니요"] }  // copy:prompt
            if koreanAct.contains(where: sentence.hasSuffix) { return ["네, 진행해 주세요", "아니요"] }  // copy:prompt
            return []
        }
        let lower = " " + sentence.lowercased() + " "
        guard englishAsk.contains(where: { lower.dropFirst().hasPrefix($0) }),
              !englishOpen.contains(where: lower.contains) else { return [] }
        return ["Yes, do it", "No"]
    }

    private static func lastSentence(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mark = trimmed.last, mark == "?" || mark == "？" else { return nil }
        let body = trimmed.dropLast().trimmingCharacters(in: .whitespaces)
        let start = body.lastIndex(where: { ".!?。！？\n".contains($0) }).map { body.index(after: $0) } ?? body.startIndex
        let sentence = body[start...].trimmingCharacters(in: .whitespacesAndNewlines)
        return sentence.isEmpty ? nil : sentence
    }
}

extension QuestionAnswerDraft {
    package mutating func applyReply(_ text: String, to question: CodexInputQuestion) {
        answers[question.id] = text
        customQuestions.insert(question.id)
    }
}
