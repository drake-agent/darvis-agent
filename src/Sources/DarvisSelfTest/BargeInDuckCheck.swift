import Foundation
import DarvisCore
import DarvisUI

@MainActor
func bargeInDuckCheck() async throws {
    setbuf(stdout, nil)
    var detector = VoiceActivityDetector(config: .call)
    for _ in 0..<40 { _ = detector.feed(level: -60, duration: 0.05, speaking: true) }
    var started = false, sustained = 0
    for _ in 0..<7 {
        if case .started(let barge) = detector.feed(level: -30, duration: 0.05, speaking: true) { started = barge }
        if detector.takeSustained() { sustained += 1 }
    }
    try require(started && sustained == 0, "a 0.35 s cough over Darvis starts a barge-in but is not speech yet")
    for _ in 0..<6 {
        _ = detector.feed(level: -30, duration: 0.05, speaking: true)
        if detector.takeSustained() { sustained += 1 }
    }
    try require(sustained == 1, "0.6 s of voice is real speech, reported once (\(sustained))")
    try require(BargeInDuck.decide(voiced: 0.3, ended: false, words: false) == .duck
                && BargeInDuck.decide(voiced: 0.3, ended: true, words: false) == .resume
                && BargeInDuck.decide(voiced: 0.3, ended: true, words: true) == .cut
                && BargeInDuck.decide(voiced: 0.7, ended: false, words: false) == .cut, "duck, resume and cut rules")

    let output = DuckSpeechOutput()
    let model = DarvisViewModel(client: DuckClient(), speech: DuckSpeechInput(), speechOutput: output)
    output.onSpeakingChange?(true)
    try require(model.isSpeaking, "Darvis is speaking")
    let cough = try unwrapOrFail(model.bargeIn(), "a barge-in id")
    try require(output.ducked && output.stops == 0 && model.isSpeaking, "a voice over Darvis turns it down, it does not stop it")
    model.settleBargeIn(cough, words: false)
    try require(!output.ducked && output.stops == 0, "a cough lets Darvis come back up: no dead air")
    let speech = try unwrapOrFail(model.bargeIn(), "a barge-in id")
    model.cutBargeIn(speech)
    try require(output.stops == 1 && !model.isSpeaking, "real speech over Darvis cuts it")
    try require(!output.ducked, "after a cut the next answer is not read turned down")
    model.settleBargeIn(speech, words: true)
    output.onSpeakingChange?(true)
    let short = try unwrapOrFail(model.bargeIn(), "a barge-in id")
    model.settleBargeIn(short, words: true)
    try require(output.stops == 2 && !output.ducked, "words sent cut the turned-down answer, and the volume comes back")
    output.onSpeakingChange?(true)
    let late = try unwrapOrFail(model.bargeIn(), "a barge-in id")
    try require(output.ducked, "turned down")
    output.onSpeakingChange?(false)
    try require(!output.ducked, "the answer ended by itself: back to full volume")
    output.onSpeakingChange?(true)
    model.settleBargeIn(late, words: true)
    model.cutBargeIn(late)
    try require(!output.ducked && output.stops == 2 && model.isSpeaking, "a barge-in on an answer that ended cuts nothing later")
    output.onSpeakingChange?(false)
    output.canDuck = false
    output.onSpeakingChange?(true)
    _ = model.bargeIn()
    try require(output.stops == 3 && !output.ducked, "no duck available: it stops at once")
    print("PASS: a barge-in ducks first and cuts only on real speech")
    print("DARVIS_BARGE_IN_DUCK_OK")
}

@MainActor
private final class DuckClient: DarvisClient {
    nonisolated func listTasks() async throws -> [TaskRecord] { [] }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        TaskRecord(requestID: request.requestID, kind: .conversation, title: request.prompt, prompt: request.prompt,
                   target: "Darvis", status: .running)
    }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        TaskRecord(requestID: requestID, kind: .conversation, title: text, prompt: text, target: "Darvis", status: .running)
    }
    nonisolated func cancel(_ id: UUID) async throws -> TaskRecord {
        TaskRecord(id: id, kind: .conversation, title: "cancelled", prompt: "", target: "Darvis", status: .cancelled)
    }
}

@MainActor
private final class DuckSpeechOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    var canDuck = true
    var ducked = false
    var stops = 0
    func speak(_ text: String) -> Bool { onSpeakingChange?(true); return true }
    func stop() { stops += 1; onSpeakingChange?(false) }
    var supportsDuck: Bool { canDuck }
    func setDucked(_ ducked: Bool) { self.ducked = ducked }
}

@MainActor
private final class DuckSpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    func start() async throws { isCapturing = true }
    func stop() { isCapturing = false }
    func cancel() { isCapturing = false }
}
