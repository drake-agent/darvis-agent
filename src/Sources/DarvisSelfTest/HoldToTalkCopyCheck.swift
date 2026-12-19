import Foundation
import DarvisUI

/// The hold-to-talk button's VoiceOver text (hold mode, `HoldToTalkCopy`): the label names the hold, and each hint is
/// one short chrome line (design/COPY.md) that still says what releasing does and how VoiceOver starts and finishes.
func holdToTalkCopyCheck() throws {
    var problems: [String] = []
    for answering in [false, true] {
        problems += holdToTalkCopyProblems(answering: answering, label: HoldToTalkCopy.label(answering: answering),
                                           hint: HoldToTalkCopy.hint(answering: answering))
    }
    // The rules themselves catch the old two-sentence 합니다 hints.
    let oldHold = "놓으면 요청을 전달합니다. VoiceOver에서는 두 번 탭해 시작하고 다시 두 번 탭해 마칩니다."
    let oldAnswer = "놓으면 답변을 글로 남깁니다. 확인 후 답변 보내기를 눌러 주세요. VoiceOver에서는 두 번 탭해 시작하고 다시 두 번 탭해 마칩니다."
    if holdToTalkCopyProblems(answering: false, label: "누른 채 말하기", hint: oldHold).isEmpty {
        problems.append("the rules pass the old hold hint")
    }
    if holdToTalkCopyProblems(answering: true, label: "누른 채 말로 답하기", hint: oldAnswer).isEmpty {
        problems.append("the rules pass the old answer hint")
    }
    guard problems.isEmpty else {
        throw CheckError.failed("hold-to-talk copy: " + problems.joined(separator: "; "))
    }
    print("PASS: hold-to-talk copy: labels and short hints with both double-tap steps")
}

func holdToTalkCopyProblems(answering: Bool, label: String, hint: String) -> [String] {
    let mode = answering ? "answer" : "hold"
    var problems: [String] = []
    let wantLabel = answering ? "누른 채 말로 답하기" : "누른 채 말하기"
    if label != wantLabel { problems.append("\(mode) label is \(label), not \(wantLabel)") }
    for ending in ["니다", "요"] where hint.contains(ending + ".") || hint.trimmingCharacters(in: .punctuationCharacters).hasSuffix(ending) {
        problems.append("\(mode) hint has a sentence ending \(ending)")
    }
    for word in ["요청", "주세요"] where hint.contains(word) { problems.append("\(mode) hint uses \(word)") }
    let lint = CopyLint.rules(kind: .hint, text: hint)
    if !lint.isEmpty { problems.append("\(mode) hint breaks the copy lint: \(lint.joined(separator: ","))") }
    if CopyLint.width(hint) > Double(CopyLint.otherLimit) { problems.append("\(mode) hint is over \(CopyLint.otherLimit)") }
    if hint.components(separatedBy: "두 번").count - 1 < 2 { problems.append("\(mode) hint misses a double-tap step") }
    if !hint.contains("시작") || !hint.contains("마치") { problems.append("\(mode) hint misses start or finish") }
    if !hint.hasPrefix("놓으면") { problems.append("\(mode) hint does not say what releasing does") }
    if answering ? !hint.contains("글로") : !hint.contains("보내기") {
        problems.append(answering ? "answer hint does not say the answer is written as text" : "hold hint does not say releasing sends")
    }
    return problems
}

