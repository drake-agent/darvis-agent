import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callShortAnswerCheck() async throws {
    setbuf(stdout, nil)
    let now = Date()
    try require(CallShortAnswer.expectsAnswer(lastSpoken: "README도 고칠까요?", spokenEndedAt: now.addingTimeInterval(-2), segmentStartedAt: now, voiced: 0.4),
                "a 네 2 s after Darvis asked is an answer")
    try require(!CallShortAnswer.expectsAnswer(lastSpoken: "README 고쳤어요.", spokenEndedAt: now.addingTimeInterval(-2), segmentStartedAt: now, voiced: 0.4),
                "after a statement it is not")
    try require(!CallShortAnswer.expectsAnswer(lastSpoken: "README도 고칠까요?", spokenEndedAt: now.addingTimeInterval(-9), segmentStartedAt: now, voiced: 0.4),
                "after the 8 s follow-up window it is not")
    try require(!CallShortAnswer.expectsAnswer(lastSpoken: "README도 고칠까요?", spokenEndedAt: now.addingTimeInterval(-2), segmentStartedAt: now, voiced: 0.2),
                "too little voice is still noise")
    let output = ShortAnswerSpeechOutput()
    let model = DarvisViewModel(speech: ShortAnswerSpeechInput(), speechOutput: output)
    output.onSpeakingChange?(true)
    output.onSpeakingChange?(false)
    let ended = try unwrapOrFail(model.speechEndedAt, "the end of Darvis's voice is noted")
    try await Task.sleep(for: .milliseconds(20))
    output.onSpeakingChange?(false)
    try require(model.speechEndedAt == ended, "a stop while quiet keeps the time Darvis really went quiet")
    print("PASS: a short reply to a question is kept")
    print("DARVIS_CALL_SHORT_ANSWER_OK")
}

@MainActor
private final class ShortAnswerSpeechOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    func speak(_ text: String) -> Bool { onSpeakingChange?(true); return true }
    func stop() { onSpeakingChange?(false) }
}

@MainActor
private final class ShortAnswerSpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    func start() async throws { isCapturing = true }
    func stop() { isCapturing = false }
    func cancel() { isCapturing = false }
}
