import Foundation
import Observation
import DarvisCore
import DarvisUI

@MainActor
func voiceStateCheck() async throws {
    var failed: [String] = []
    func run(_ id: String, _ label: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            print("PASS \(id) \(label)")
        } catch {
            print("FAIL \(id) \(label): \(error)")
            failed.append(id)
        }
    }

    await run("V1", "idle: all four flags false") {
        let f = VoiceFixture()
        try f.expectFlags(false, false, false, false, "idle")
        try require(f.model.voiceState == .idle, "idle projects to .idle (\(f.model.voiceState))")
    }

    await run("V2", "ordinary listening: only isListening") {
        let f = VoiceFixture()
        f.model.beginPushToTalk()
        try await f.until("ordinary capture") { f.model.isListening }
        try f.expectFlags(true, false, false, false, "ordinary listening")
        try require(f.model.voiceState == .listening, "ordinary capture projects to .listening (\(f.model.voiceState))")
    }

    await run("V3", "dictation capture: listening and dictating overlap") {
        let f = VoiceFixture()
        f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await f.until("dictation capture") { f.model.isListening }
        try f.expectFlags(true, true, false, false, "dictation capture")
        try require(f.model.voiceState == .dictating(.capturing), "capture projects to .dictating(.capturing) (\(f.model.voiceState))")
        try require(f.model.voiceStatus.contains("지금 칸에 입력"), "capture status says it types into the field (\(f.model.voiceStatus))")
    }

    await run("V4", "speaking: only isSpeaking") {
        let f = VoiceFixture()
        f.output.onSpeakingChange?(true)
        try f.expectFlags(false, false, true, false, "speaking")
        try require(f.model.voiceState == .speaking, "playback projects to .speaking (\(f.model.voiceState))")
    }

    await run("V5", "thought recording: only isRecordingThought") {
        let f = VoiceFixture()
        f.model.isRecordingThought = true
        try f.expectFlags(false, false, false, true, "thought recording")
        try require(f.model.voiceState == .recordingThought, "thought projects to .recordingThought (\(f.model.voiceState))")
    }

    await run("V6", "isListening=true during dictation keeps the destination") {
        let f = VoiceFixture()
        f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await f.until("dictation capture") { f.model.isListening }
        f.model.isListening = true
        try f.expectFlags(true, true, false, false, "after isListening=true")
        try require(f.model.voiceState == .dictating(.capturing), "still .dictating(.capturing) (\(f.model.voiceState))")
        try require(f.speech.cancels == 0, "the capture was not cancelled")
        f.model.endPushToTalk()
        f.speech.onFinish?("내일 세 시에 봐요", nil)
        try await f.settle()
        try require(f.typed == ["내일 세 시에 봐요"], "the held destination still types the words (\(f.typed))")
    }

    await run("V7", "approval blocked during ordinary listening") {
        let f = await VoiceFixture.approval()
        f.model.beginPushToTalk()
        try await f.until("ordinary capture") { f.model.isListening && !f.model.isBusy }
        f.model.decideApproval(task: f.task, decision: .accept)
        try await f.settle()
        try require(await f.client.decisionCount == 0, "no approval sent while listening")
    }

    await run("V8", "approval blocked during dictation capture") {
        let f = await VoiceFixture.approval()
        f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await f.until("dictation capture") { f.model.isListening && !f.model.isBusy }
        try require(f.model.isDictating, "dictation destination held")
        f.model.decideApproval(task: f.task, decision: .accept)
        try await f.settle()
        try require(await f.client.decisionCount == 0, "no approval sent while dictating")
    }

    await run("V9", "isListening adapter round-trip; false on another owner is harmless") {
        let f = VoiceFixture()
        f.model.isListening = true
        try f.expectFlags(true, false, false, false, "adapter listening")
        try require(f.model.voiceState == .listening, "adapter projects to .listening")
        f.model.isListening = false
        try f.expectFlags(false, false, false, false, "adapter released")
        try require(f.model.voiceState == .idle, "adapter release projects to .idle")
        f.model.isRecordingThought = true
        f.model.isListening = false
        try f.expectFlags(false, false, false, true, "false during thought recording")
        f.model.isRecordingThought = false
        f.output.onSpeakingChange?(true)
        f.model.isListening = false
        try f.expectFlags(false, false, true, false, "false during speaking")
        f.output.onSpeakingChange?(false)
        let held = VoiceFixture()
        held.speech.holdsStart = true
        held.model.beginPushToTalk()
        try await held.until("preparing") { held.speech.starts == 1 }
        held.model.isListening = false
        try require(held.model.isPreparingSpeech && held.model.voiceState == .preparing, "false while preparing leaves preparation")
        held.model.stopListening()
        held.speech.resumeStart()
    }

    await run("V10", "dictation preparation holds the destination; early release cancels") {
        let f = VoiceFixture()
        f.speech.holdsStart = true
        f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await f.until("start requested") { f.speech.starts == 1 }
        try f.expectFlags(false, true, false, false, "dictation waiting")
        try require(f.model.voiceState == .dictating(.waiting), "preparation projects to .dictating(.waiting) (\(f.model.voiceState))")
        try require(f.model.isPreparingSpeech, "TalkHold is preparing")
        let lateText = f.speech.onText, lateFinish = f.speech.onFinish
        f.model.endPushToTalk()
        try f.expectFlags(false, false, false, false, "after early release")
        try require(f.model.voiceState == .idle, "early release clears the destination")
        f.speech.resumeStart()
        try await f.settle()
        lateText?("늦게 온 말")
        lateFinish?("늦게 온 말", nil)
        try await f.settle()
        try require(!f.speech.isCapturing && !f.model.isListening, "a late startup does not capture")
        try require(f.typed.isEmpty && f.model.draft == "초안", "nothing typed, draft kept")
        try require(await f.client.sentCount == 0, "nothing sent")
    }

    await run("V11", "delayed final after release routes to dictation once") {
        let f = VoiceFixture()
        f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await f.until("dictation capture") { f.model.isListening }
        f.model.endPushToTalk()
        try f.expectFlags(false, true, false, false, "dictation finishing")
        try require(f.model.voiceState == .dictating(.finishing), "release projects to .dictating(.finishing) (\(f.model.voiceState))")
        try require(f.model.isFinishingSpeech, "TalkHold is finishing")
        try require(f.model.voiceStatus.contains("음성 정리 중 · 마이크 꺼짐"), "finishing status (\(f.model.voiceStatus))")
        try require(f.speech.stops == 1 && f.typed.isEmpty, "the fake stop emitted no final")
        let saved = f.speech.onFinish
        f.speech.onFinish?("내일 세 시에 봐요", nil)
        try await f.settle()
        try require(f.typed == ["내일 세 시에 봐요"], "typed exactly once (\(f.typed))")
        try require(f.model.draft == "초안", "draft unchanged")
        try require(await f.client.sentCount == 0, "no submit or follow-up")
        try f.expectFlags(false, false, false, false, "after delivery")
        try require(f.model.voiceState == .idle && !f.model.isBusy, "idle, speech busy released")
        saved?("내일 세 시에 봐요", nil)
        try await f.settle()
        let sentAfterDuplicate = await f.client.sentCount
        try require(f.typed.count == 1 && sentAfterDuplicate == 0, "a duplicate callback types and sends nothing")
    }

    await run("V12", "early final, cancel, empty/error and failed start") {
        let early = VoiceFixture()
        early.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await early.until("dictation capture") { early.model.isListening }
        early.speech.onFinish?("먼저 온 말", nil)
        try require(early.typed.isEmpty && early.model.voiceState == .dictating(.capturing), "an early final waits for release")
        early.model.endPushToTalk()
        try await early.settle()
        try require(early.typed == ["먼저 온 말"] && early.model.voiceState == .idle, "the early final types once at release")

        let cancelled = VoiceFixture()
        cancelled.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await cancelled.until("dictation capture") { cancelled.model.isListening }
        let late = cancelled.speech.onFinish
        cancelled.model.stopListening()
        try require(!cancelled.model.isDictating && cancelled.model.voiceState == .idle, "explicit stop clears the destination")
        late?("취소 뒤에 온 말", nil)
        try await cancelled.settle()
        let sentAfterCancel = await cancelled.client.sentCount
        try require(cancelled.typed.isEmpty && sentAfterCancel == 0, "a cancelled generation types and sends nothing")

        for (text, error) in [("  ", nil), ("", "인식 오류")] as [(String, String?)] {
            let f = VoiceFixture()
            f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
            try await f.until("dictation capture") { f.model.isListening }
            f.model.endPushToTalk()
            f.speech.onFinish?(text, error)
            try await f.settle()
            try require(f.typed.isEmpty && f.model.errorMessage != nil, "empty/error result types nothing and says why")
            try require(!f.model.isDictating && f.model.voiceState == .idle, "empty/error result clears the destination")
            try require(await f.client.sentCount == 0, "empty/error result sends nothing")
        }

        let broken = VoiceFixture()
        broken.speech.startError = DarvisError.transport("마이크를 열 수 없어요")
        broken.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        let lateBroken = broken.speech.onFinish
        try await broken.until("failed start") { broken.model.errorMessage != nil }
        try require(!broken.model.isDictating && broken.model.voiceState == .idle, "failed start clears the destination")
        lateBroken?("실패 뒤에 온 말", nil)
        try await broken.settle()
        let sentAfterFailure = await broken.client.sentCount
        try require(broken.typed.isEmpty && sentAfterFailure == 0, "failed start types and sends nothing")

        let plain = VoiceFixture()
        plain.speech.holdsStart = true
        plain.model.beginPushToTalk()
        try await plain.until("ordinary preparing") { plain.speech.starts == 1 }
        try plain.expectFlags(false, false, false, false, "ordinary preparing")
        try require(plain.model.voiceState == .preparing, "ordinary preparation projects to .preparing")
        plain.speech.resumeStart()
        try await plain.until("ordinary capture") { plain.model.isListening }
        plain.model.endPushToTalk()
        try plain.expectFlags(false, false, false, false, "ordinary finishing")
        try require(plain.model.voiceState == .finishing, "ordinary release projects to .finishing")
        plain.speech.onFinish?("메모 열어", nil)
        try await plain.settle()
        try plain.expectFlags(false, false, false, false, "after ordinary terminal cleanup")
        try require(plain.model.voiceState == .idle, "terminal cleanup projects to .idle")
    }

    await run("V13", "playback stop during capture leaves the capture alone") {
        for dictate in [false, true] {
            let f = VoiceFixture()
            if dictate { f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true) } else { f.model.beginPushToTalk() }
            try await f.until("capture") { f.model.isListening }
            let state = f.model.voiceState
            let operations: [(String, () -> Void)] = [
                ("stopSpeaking", { f.model.stopSpeaking() }),
                ("beginPushToTalk", { f.model.beginPushToTalk() }),
                ("onSpeakingChange(false)", { f.output.onSpeakingChange?(false) }),
            ]
            for (name, operation) in operations {
                operation()
                try await f.settle()
                try f.expectFlags(true, dictate, false, false, "\(dictate ? "dictation" : "ordinary") after \(name)")
                try require(f.model.voiceState == state, "state unchanged after \(name) (\(f.model.voiceState))")
                try require(f.speech.starts == 1 && f.speech.cancels == 0 && f.speech.isCapturing,
                            "capture not cancelled or restarted after \(name)")
            }
        }
        let f = VoiceFixture()
        f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true)
        try await f.until("dictation capture") { f.model.isListening }
        f.model.endPushToTalk()
        f.output.onSpeakingChange?(false)
        f.output.onSpeakingChange?(false)
        f.model.stopSpeaking()
        try require(f.model.voiceState == .dictating(.finishing), "finishing survives false playback callbacks (\(f.model.voiceState))")
        f.speech.onFinish?("정리된 말", nil)
        try await f.settle()
        try require(f.typed == ["정리된 말"], "the pending destination still types (\(f.typed))")
    }

    await run("V14", "thought recording survives playback stops") {
        let f = VoiceFixture()
        f.output.onSpeakingChange?(true)
        f.model.isRecordingThought = true
        try require(f.output.stops == 1, "entry stops playback once (\(f.output.stops))")
        try f.expectFlags(false, false, false, true, "after entry")
        f.model.isRecordingThought = true
        try require(f.output.stops == 1, "setting it again does not stop playback again")
        f.model.beginPushToTalk()
        try await f.settle()
        try require(f.output.stops == 2 && f.speech.starts == 0, "talk press stops playback, then is rejected")
        try require(f.model.isRecordingThought && !f.model.isPreparingSpeech, "thought survives the talk press")
        f.model.stopSpeaking()
        f.output.onSpeakingChange?(false)
        try f.expectFlags(false, false, false, true, "after stopSpeaking and false callback")
        try require(f.model.voiceState == .recordingThought, "still .recordingThought")
        f.model.speakNotice("메모로 정리할게요.")
        try require(f.model.deferredNoticeTexts == ["메모로 정리할게요."], "a notice waits for the recording to end")
        f.model.isRecordingThought = false
        try await f.until("deferred notice spoken") { f.model.deferredNoticeTexts.isEmpty }
        try require(f.output.spoken.contains("메모로 정리할게요."), "the waiting notice is said once the recording ends")
        try require(f.model.voiceState == .idle, "only its own release ends the recording")
    }

    await run("V15", "approval stays blocked after playback stops and in preparation/finishing") {
        for dictate in [false, true] {
            let f = await VoiceFixture.approval()
            if dictate { f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true) } else { f.model.beginPushToTalk() }
            try await f.until("capture") { f.model.isListening && !f.model.isBusy }
            let operations: [(String, () -> Void)] = [
                ("stopSpeaking", { f.model.stopSpeaking() }),
                ("beginPushToTalk", { f.model.beginPushToTalk() }),
                ("onSpeakingChange(false)", { f.output.onSpeakingChange?(false) }),
            ]
            for (name, operation) in operations {
                operation()
                f.model.decideApproval(task: f.task, decision: .accept)
                try await f.settle()
                try require(await f.client.decisionCount == 0, "\(dictate ? "dictation" : "ordinary"): no approval after \(name)")
            }
        }
        for dictate in [false, true] {
            let f = await VoiceFixture.approval()
            f.speech.holdsStart = true
            if dictate { f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true) } else { f.model.beginPushToTalk() }
            try await f.until("preparing") { f.speech.starts == 1 }
            f.model.isBusy = false
            f.model.decideApproval(task: f.task, decision: .accept)
            try await f.settle()
            try require(await f.client.decisionCount == 0, "no approval while preparing")
            f.speech.resumeStart()
            try await f.until("capture") { f.model.isListening }
            f.model.endPushToTalk()
            f.model.isBusy = false
            f.model.decideApproval(task: f.task, decision: .accept)
            try await f.settle()
            let decisionsWhileFinishing = await f.client.decisionCount
            try require(f.model.isFinishingSpeech && decisionsWhileFinishing == 0, "no approval while finishing")
        }
    }

    await run("V16", "eligible approval is sent exactly once") {
        let f = await VoiceFixture.approval()
        f.model.decideApproval(task: f.task, decision: .accept)
        try await f.until("approval sent") { await f.client.decisionCount == 1 }
        try await f.settle()
        try require(await f.client.decisionCount == 1, "exactly one approval")
        let held = await VoiceFixture.approval()
        held.model.beginPushToTalk()
        try await held.until("capture") { held.model.isListening && !held.model.isBusy }
        held.model.decideApproval(task: held.task, decision: .accept)
        try await held.settle()
        try require(await held.client.decisionCount == 0, "blocked while listening")
        held.model.stopListening()
        held.model.decideApproval(task: held.task, decision: .accept)
        try await held.until("approval sent after release") { await held.client.decisionCount == 1 }
        try require(await held.client.decisionCount == 1, "the same fixture approves once the mic is free")
    }

    await run("V17", "question answer blocked in preparation/finishing, sent once when quiet") {
        let answers = ["detail": "로그인 버튼"]
        for dictate in [false, true] {
            let f = await VoiceFixture.question()
            f.speech.holdsStart = true
            if dictate { f.model.beginPushToTalk(pointing: nil, talkKey: true, dictate: true) } else { f.model.beginPushToTalk() }
            try await f.until("preparing") { f.speech.starts == 1 }
            f.model.isBusy = false
            f.model.answer(task: f.task, answers: answers)
            try await f.settle()
            try require(await f.client.answerCount == 0 && f.model.answeringTaskID == nil, "no answer while preparing")
            f.speech.resumeStart()
            try await f.until("capture") { f.model.isListening }
            f.model.endPushToTalk()
            f.model.isBusy = false
            f.model.answer(task: f.task, answers: answers)
            try await f.settle()
            let answersWhileFinishing = await f.client.answerCount
            try require(f.model.isFinishingSpeech && answersWhileFinishing == 0 && f.model.answeringTaskID == nil,
                        "no answer while finishing")
            f.model.stopListening()
            try require(!f.model.isListening && !f.model.isPreparingSpeech && !f.model.isFinishingSpeech && !f.model.isBusy, "the hold is idle")
            f.model.isConnected = false
            f.model.answer(task: f.task, answers: answers)
            try await f.settle()
            try require(await f.client.answerCount == 0, "no answer while disconnected")
            f.model.isConnected = true
            f.model.answer(task: f.task, answers: answers)
            try await f.until("answer sent once quiet") { await f.client.answerCount == 1 }
            try await f.settle()
            try require(await f.client.answerCount == 1, "\(dictate ? "dictation" : "ordinary"): the same answer goes out exactly once")
        }
    }

    await run("V18", "model publishes idle → listening → finishing → idle in order") {
        let f = VoiceFixture()
        var seen: [VoiceState] = [f.model.voiceState]
        f.model.beginPushToTalk()
        try await f.until("ordinary capture") { f.model.isListening }
        seen.append(f.model.voiceState)
        f.model.endPushToTalk()
        seen.append(f.model.voiceState)
        f.speech.onFinish?("보내 줘", nil)
        try await f.until("hold released") { f.model.voiceState == .idle }
        seen.append(f.model.voiceState)
        try require(seen == [.idle, .listening, .finishing, .idle], "published order \(seen)")
    }

    await run("V19", "late final after an ordinary cancel is dropped") {
        let f = VoiceFixture()
        f.model.beginPushToTalk()
        try await f.until("ordinary capture") { f.model.isListening }
        guard let late = f.speech.onFinish else { throw CheckError.failed("onFinish callback was not registered before cancel") }
        f.model.stopListening()
        try require(f.model.voiceState == .idle, "cancel goes idle (\(f.model.voiceState))")
        late("취소 뒤에 온 말", nil)
        try await f.settle()
        try require(f.model.voiceState == .idle && f.model.draft == "초안", "state and draft unchanged")
        try require(await f.client.sentCount == 0, "a cancelled hold sends nothing")
    }

    await run("V20", "thought recording takes the voice from playback, in order") {
        let f = VoiceFixture()
        f.output.onSpeakingChange?(true)
        var seen: [VoiceState] = [f.model.voiceState]
        var stateDuringStop: VoiceState?
        f.output.onStop = { stateDuringStop = f.model.voiceState }
        f.model.isRecordingThought = true
        seen.append(f.model.voiceState)
        try require(f.output.stops >= 1 && stateDuringStop == .recordingThought,
                    "voiceState must already be .recordingThought when stopSpeaking runs (got \(String(describing: stateDuringStop)))")
        f.output.onSpeakingChange?(false)
        seen.append(f.model.voiceState)
        f.model.isRecordingThought = false
        seen.append(f.model.voiceState)
        try require(seen == [.speaking, .recordingThought, .recordingThought, .idle], "published order \(seen)")
    }

    await run("V21", "voiceState does not subscribe to voiceOutput while listening") {
        let f = VoiceFixture()
        f.model.beginPushToTalk()
        try await f.until("ordinary capture") { f.model.isListening }
        var invalidated = false
        let state = withObservationTracking {
            f.model.voiceState
        } onChange: {
            invalidated = true
        }
        try require(state == .listening, "expected listening (\(state))")
        f.output.onSpeakingChange?(true)
        f.output.onSpeakingChange?(false)
        try require(!invalidated, "changing voiceOutput during a listening hold must not invalidate voiceState")
        f.model.stopListening()
    }

    for (id, label, body) in viewModelReducerCases() {
        await run(id, label) { try body() }
    }

    if !failed.isEmpty { fflush(stdout); throw CheckError.failed("voice state: \(failed.joined(separator: " "))") }
    print("VOICE_STATE_OK")
}

@MainActor private final class VoiceFixture {
    let speech = VoiceStateSpeech()
    let output = VoiceStateOutput()
    let client: VoiceStateClient
    let model: DarvisViewModel
    var typed: [String] = []
    var task: TaskRecord

    init(client: VoiceStateClient = VoiceStateClient(), task: TaskRecord? = nil) {
        self.client = client
        self.task = task ?? TaskRecord(kind: .conversation, title: "없음", prompt: "없음", target: "Darvis", status: .completed)
        model = DarvisViewModel(client: client, speech: speech, speechOutput: output)
        model.isConnected = true
        model.draft = "초안"
        model.onDictation = { [weak self] in self?.typed.append($0) }
    }

    static func approval() async -> VoiceFixture {
        let client = VoiceStateClient()
        let task = await client.record
        let fixture = VoiceFixture(client: client, task: task)
        fixture.model.draft = ""
        fixture.model.tasks = [task]
        return fixture
    }

    static func question() async -> VoiceFixture {
        let client = VoiceStateClient()
        let task = await client.question
        let fixture = VoiceFixture(client: client, task: task)
        fixture.model.draft = ""
        fixture.model.tasks = [task]
        return fixture
    }

    func expectFlags(_ listening: Bool, _ dictating: Bool, _ speaking: Bool, _ thought: Bool, _ label: String) throws {
        let actual = (model.isListening, model.isDictating, model.isSpeaking, model.isRecordingThought)
        try require(actual == (listening, dictating, speaking, thought),
                    "\(label): (listening, dictating, speaking, thought) = \(actual), expected \((listening, dictating, speaking, thought))")
    }

    func settle() async throws {
        for _ in 0..<40 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(20))
        for _ in 0..<40 { await Task.yield() }
    }

    func until(_ label: String, _ predicate: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CheckError.failed("did not settle: \(label)")
    }
}

@MainActor private final class VoiceStateSpeech: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    var starts = 0, stops = 0, cancels = 0
    var holdsStart = false
    var startError: Error?
    private var gate: CheckedContinuation<Void, Never>?
    private var generation = 0

    func start() async throws {
        starts += 1
        let current = generation
        if holdsStart { await withCheckedContinuation { gate = $0 } }
        guard current == generation else { throw CancellationError() }
        if let startError { throw startError }
        isCapturing = true
    }
    func resumeStart() { gate?.resume(); gate = nil }
    func stop() { stops += 1; isCapturing = false }
    func cancel() { cancels += 1; generation += 1; isCapturing = false }
}

@MainActor private final class VoiceStateOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    var onStop: (() -> Void)?
    var spoken: [String] = []
    var stops = 0
    func speak(_ text: String) -> Bool { spoken.append(text); return true }
    func enqueue(_ text: String) -> Bool { spoken.append(text); return true }
    func stop() { stops += 1; onStop?(); onSpeakingChange?(false) }
}

private actor VoiceStateClient: DarvisClient {
    var record: TaskRecord = {
        var task = TaskRecord(kind: .codex, title: "Synthetic", prompt: "test", target: "Codex", status: .awaitingApproval)
        task.pendingApproval = .init(kind: .command, command: "swift test", cwd: "/tmp/project")
        task.pendingApproval?.proposalDigest = String(repeating: "ab", count: 32)
        return task
    }()
    var question: TaskRecord = {
        var task = TaskRecord(kind: .codex, title: "질문", prompt: "질문", target: "Codex", status: .awaitingInput)
        task.pendingInput = CodexInputRequest(questions: [.init(id: "detail", header: "내용", question: "무슨 문제인가요?",
                                                                options: [], allowsFreeText: true)], isBlocking: true)
        return task
    }()
    private(set) var decisions: [CodexApprovalSubmission] = []
    private(set) var answers: [CodexInputSubmission] = []
    private(set) var submits = 0
    private(set) var followUps = 0
    var decisionCount: Int { decisions.count }
    var answerCount: Int { answers.count }
    var sentCount: Int { submits + followUps }
    func listTasks() async throws -> [TaskRecord] { [record] }
    func decideApproval(_ id: UUID, submission: CodexApprovalSubmission) async throws -> TaskRecord {
        decisions.append(submission)
        record.pendingApproval = nil; record.status = .running; record.updatedAt = Date()
        return record
    }
    func answer(_ id: UUID, submission: CodexInputSubmission) async throws -> TaskRecord {
        answers.append(submission)
        question.pendingInput = nil; question.status = .running; question.updatedAt = Date()
        return question
    }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        submits += 1
        return TaskRecord(kind: request.kind, title: "시험", prompt: request.prompt, target: request.target)
    }
    func cancel(_ id: UUID) async throws -> TaskRecord { throw DarvisError.missingTask }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        followUps += 1
        throw DarvisError.missingTask
    }
}
