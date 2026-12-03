import Foundation
import DarvisCore
import DarvisUI

@MainActor
func liveDictationCheck() async throws {
    var failed: [String] = []
    func run(_ id: String, _ label: String, _ body: () async throws -> Void) async {
        do { try await body(); print("PASS \(id) \(label)") }
        catch { print("FAIL \(id) \(label): \(error)"); failed.append(id) }
    }

    await run("L1", "final swaps only the changed words") {
        let line = LiveDictationLine.live("내일 세시에 봐요").locked().finalized("내일 세 시에 봐요")
        try require(line.phase == .final, "phase \(line.phase)")
        try require(line.text == "내일 세 시에 봐요", "text \(line.text)")
        try require(line.words.map(\.changed) == [false, true, true, false], "marks \(line.words.map(\.changed))")
        try require(!line.settled().hasChanges, "settled clears the marks")
        let same = LiveDictationLine.live("회의 메모 남겨 줘").locked().finalized("회의 메모 남겨 줘")
        try require(!same.hasChanges, "an unchanged final marks nothing")
    }

    await run("L2", "a key said aloud is scrubbed before it shows") {
        let line = LiveDictationLine.live("키는 sk-abcdefghijklmnop1234 이에요")
        try require(!line.text.contains("sk-abc"), "key shown: \(line.text)")
        try require(line.text.contains(SecretText.mark), "mark missing: \(line.text)")
    }

    await run("L3", "held → live, release → locked, final → marked, then gone; typed text is the final") {
        let f = LiveFixture()
        f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await f.until("capture") { f.model.isListening }
        f.speech.onText?("내일 세시에")
        try require(f.model.liveDictation?.phase == .live && f.model.liveDictation?.text == "내일 세시에",
                    "live partial \(String(describing: f.model.liveDictation))")
        f.speech.onText?("내일 세시에 봐요")
        try require(f.model.liveDictation?.text == "내일 세시에 봐요", "partial updates while held")
        f.model.endPushToTalk()
        try require(f.model.liveDictation?.phase == .locked, "locked at release (\(String(describing: f.model.liveDictation)))")
        f.speech.onText?("내일 세시에 봐요 그럼")
        try require(f.model.liveDictation?.text == "내일 세시에 봐요", "a late partial does not move the locked line")
        f.speech.onFinish?("내일 세 시에 봐요", nil)
        try await f.settle()
        try require(f.typed == ["내일 세 시에 봐요"], "typed \(f.typed)")
        let final = f.model.liveDictation
        try require(final?.phase == .final, "final shown (\(String(describing: final)))")
        try require(final?.words.filter(\.changed).map(\.text) == ["세", "시에"], "changed \(String(describing: final))")
        try await f.until("cleared after the highlight", tries: 300) { f.model.liveDictation == nil }
    }

    await run("L4", "an ordinary hold shows no dictation line") {
        let f = LiveFixture()
        f.model.beginPushToTalk()
        try await f.until("capture") { f.model.isListening }
        f.speech.onText?("오늘 일정 알려 줘")
        try require(f.model.liveDictation == nil, "ordinary partial made a line")
        try require(f.model.speechText == "오늘 일정 알려 줘", "composer still gets the partial")
    }

    await run("L5", "a cancelled hold clears the line and types nothing") {
        let f = LiveFixture()
        f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await f.until("capture") { f.model.isListening }
        f.speech.onText?("보내지 마")
        f.model.stopListening(reason: "check")
        try require(f.model.liveDictation == nil, "line left after cancel")
        f.speech.onFinish?("보내지 마", nil)
        try await f.settle()
        try require(f.typed.isEmpty, "typed after cancel \(f.typed)")
    }

    await run("L6", "no partials (no on-device model): the final shows once, unmarked") {
        let f = LiveFixture()
        f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await f.until("capture") { f.model.isListening }
        f.model.endPushToTalk()
        try require(f.model.liveDictation == nil, "nothing shown before the final")
        f.speech.onFinish?("파일 이름 바꿔 줘", nil)
        try await f.settle()
        try require(f.model.liveDictation?.text == "파일 이름 바꿔 줘", "final shown")
        try require(f.model.liveDictation?.hasChanges == false, "batch final is not marked")
    }

    await run("L7", "display partials for Whisper/xAI are on-device only") {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let partials = try String(contentsOf: sources.appendingPathComponent("DarvisUI/OnDevicePartials.swift"), encoding: .utf8)
        try require(partials.contains("request.requiresOnDeviceRecognition = true"), "OnDevicePartials must require on-device")
        try require(partials.contains("supportsOnDeviceRecognition"), "OnDevicePartials must check for an on-device model")
        let studio = try String(contentsOf: sources.appendingPathComponent("DarvisUI/RemoteSpeechInput.swift"), encoding: .utf8)
        try require(!studio.contains("SFSpeechRecognizer"), "Studio input must get its partials only from OnDevicePartials")
    }

    await run("L8", "a key in a partial is scrubbed on every display path; the typed final is unchanged") {
        let key = ["sk", "abcdefghijklmnop1234"].joined(separator: "-")
        let f = LiveFixture()
        f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await f.until("capture") { f.model.isListening }
        f.speech.onText?("키는 \(key) 이에요")
        try require(!f.model.speechText.contains(key), "speechText shows the key: \(f.model.speechText)")
        try require(f.model.speechText.contains(SecretText.mark), "speechText mark missing: \(f.model.speechText)")
        try require(!(f.model.liveDictation?.text ?? "").contains(key), "pill shows the key")
        f.model.endPushToTalk()
        f.speech.onFinish?("키는 \(key) 이에요", nil)
        try await f.settle()
        try require(f.typed == ["키는 \(key) 이에요"], "typed \(f.typed)")
        let plain = LiveFixture()
        plain.model.beginPushToTalk()
        try await plain.until("capture") { plain.model.isListening }
        plain.speech.onText?("키는 \(key) 이에요")
        try require(!plain.model.speechText.contains(key), "ordinary hold speechText shows the key: \(plain.model.speechText)")
    }

    if !failed.isEmpty { throw CheckError.failed("live dictation: \(failed.joined(separator: " "))") }
    print("LIVE_DICTATION_OK")
}

@MainActor private final class LiveFixture {
    let speech = LiveSpeech()
    let model: DarvisViewModel
    var typed: [String] = []

    init() {
        model = DarvisViewModel(client: LiveClient(), speech: speech, speechOutput: LiveOutput())
        model.isConnected = true
        model.onDictation = { [weak self] in self?.typed.append($0) }
    }

    func until(_ label: String, tries: Int = 200, _ predicate: () -> Bool) async throws {
        for _ in 0..<tries {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CheckError.failed("did not settle: \(label)")
    }

    func settle() async throws {
        for _ in 0..<40 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(20))
    }
}

@MainActor private final class LiveSpeech: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    func start() async throws { isCapturing = true }
    func stop() { isCapturing = false }
    func cancel() { isCapturing = false }
}

@MainActor private final class LiveOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    func speak(_ text: String) -> Bool { true }
    func enqueue(_ text: String) -> Bool { true }
    func stop() { onSpeakingChange?(false) }
}

private actor LiveClient: DarvisClient {
    func listTasks() async throws -> [TaskRecord] { [] }
    func decideApproval(_ id: UUID, submission: CodexApprovalSubmission) async throws -> TaskRecord { throw DarvisError.missingTask }
    func submit(_ request: TaskRequest) async throws -> TaskRecord { throw DarvisError.missingTask }
    func cancel(_ id: UUID) async throws -> TaskRecord { throw DarvisError.missingTask }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord { throw DarvisError.missingTask }
}
