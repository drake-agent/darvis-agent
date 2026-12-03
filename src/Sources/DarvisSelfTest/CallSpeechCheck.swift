import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callSpeechCheck() async throws {
    func settle(_ label: String, _ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CheckError.failed("did not settle: \(label)")
    }

    let long = "서울은 지금 맑고 18도예요. 오후에는 구름이 조금 껴요. 내일은 비가 와요. 우산 챙기세요. 주말은 다시 맑아요."
    try require(SpokenOpening.opening(of: long) == "서울은 지금 맑고 18도예요. 오후에는 구름이 조금 껴요.",
                "a long result opens with two short sentences, not one clipped one")
    try require(SpokenOpening.opening(of: "끝났어요. 테스트 3개 통과했어요. 커밋했어요.") == "끝났어요. 테스트 3개 통과했어요. 커밋했어요.",
                "a result of three sentences or fewer is said whole")
    try require(SpokenOpening.opening(of: "**완료**했어요.\n- 파일 2개") == "완료했어요. 파일 2개", "the opening is plain text (no markdown)")
    try require(SpokenOpening.opening(of: "  ").isEmpty, "an empty result has no opening")
    let empty = CallJob(id: "4", state: .done, kind: "conversation", text: "x", usesScreen: false, steerable: true)
    try require(DarvisViewModel.callSpokenOpening(job: empty, source: "", kind: .result) == "4번 끝났어요."
                && DarvisViewModel.callSpokenOpening(job: empty, source: "", kind: .failure) == "4번은 잘 안 됐어요.",
                "a result with no text still says the job finished")

    try require(CallSpeakRouter.speaksAfterRelease(kind: .result, live: true, listening: true, voiceOn: true)
                && !CallSpeakRouter.speaksAfterRelease(kind: .result, live: true, listening: true, voiceOn: false)
                && !CallSpeakRouter.speaksAfterRelease(kind: .result, live: true, listening: false, voiceOn: true)
                && !CallSpeakRouter.speaksAfterRelease(kind: .progress, live: true, listening: true, voiceOn: true),
                "a result held back only by the mic is said after release")

    let output = CallSpeechOutput()
    let model = DarvisViewModel(speech: CallSpeechInput(), speechOutput: output)
    model.beginCall()
    func finish(_ text: String, result: String) -> (CallJob, UUID) {
        let job = model.callJobs.add(text: text)
        let task = UUID(), request = UUID()
        model.callJobs.bind(id: job.id, taskID: task, requestID: request)
        model.tasks.append(TaskRecord(id: task, requestID: request, kind: .conversation, title: text, prompt: text,
                                      target: "Darvis", status: .completed, result: result))
        return (job, task)
    }
    let (weather, weatherTask) = finish("서울 날씨 알려줘", result: long)
    let opening = "서울은 지금 맑고 18도예요. 오후에는 구름이 조금 껴요."
    try require(output.spoken == [opening], "the call says the opening once (\(output.spoken))")
    try require(model.spokenWithin(5).contains(opening), "the echo filter knows the spoken opening")
    try require(model.spokenNow?.text == opening && model.spokenNow?.answer == weatherTask,
                "the avatar's mouth follows the opening (spokenNow is set for the job's answer)")
    try require(model.callJobs.job(weather.id)?.resultDelivered == true, "the result counts as delivered")

    output.spoken.removeAll()
    model.isListening = true
    _ = finish("부산 뉴스 알려줘", result: "부산 소식 두 개 있어요.")
    try require(output.spoken.isEmpty && model.deferredNoticeTexts == ["부산 소식 두 개 있어요."],
                "while the mic is held the result waits instead of being dropped")
    try require(model.callNotice?.contains("부산 소식") == true, "the notch shows it at once")
    model.isListening = false
    try await settle("spoken after release") { output.spoken == ["부산 소식 두 개 있어요."] }
    try require(model.deferredNoticeTexts.isEmpty && model.spokenWithin(5).contains("부산 소식 두 개 있어요."),
                "released: the waiting result is spoken once and registered")

    output.spoken.removeAll()
    model.speakNotice("Claude Code에 넘길게요.")
    try require(output.spoken == ["Claude Code에 넘길게요."] && model.spokenWithin(5).contains("Claude Code에 넘길게요."),
                "speakNotice goes through the answer queue (echo filter sees it)")

    output.spoken.removeAll()
    model.isListening = true
    _ = finish("일정 알려줘", result: "오늘 일정 두 개예요.")
    for n in 1...9 { model.speakNotice("알림 \(n)") }
    try require(model.deferredNoticeTexts.count == 9 && model.deferredNoticeTexts.first == "오늘 일정 두 개예요."
                && !model.deferredNoticeTexts.contains("알림 1") && model.deferredNoticeTexts.contains("알림 2"),
                "over 8 waiting plain notices, the oldest plain one goes and the call result stays (\(model.deferredNoticeTexts))")
    model.isListening = false
    try await settle("call result spoken after many notices") { output.spoken.count == 9 }
    try require(output.spoken.first == "오늘 일정 두 개예요." && model.deferredNoticeTexts.isEmpty,
                "released: the call result is spoken, not lost to the notice bound (\(output.spoken))")

    output.spoken.removeAll()
    model.isListening = true
    let many = (1...65).map { "질문 \($0)번 답이에요." }
    for (n, result) in many.enumerated() { _ = finish("질문 \(n + 1)번 알려줘", result: result) }
    try require(output.spoken.isEmpty && model.deferredNoticeTexts.count == 65,
                "65 call results all wait while the mic is held (\(model.deferredNoticeTexts.count))")
    model.isListening = false
    let collapsed = Array(many.prefix(3)) + ["결과 62개가 더 있어요. 화면에서 확인해 주세요."]
    try await settle("65 call results drained after release") { output.spoken.count == collapsed.count }
    try require(output.spoken == collapsed && model.deferredNoticeTexts.isEmpty,
                "released: the first 3 openings, then one line for the other 62 (\(output.spoken))")
    try require(collapsed.allSatisfy { model.spokenWithin(5).contains($0) }, "every drained line is registered")

    output.spoken.removeAll()
    model.isListening = true
    _ = finish("메일 요약해줘", result: "메일 세 통 왔어요.")
    model.endCall()
    model.isListening = false
    try await Task.sleep(for: .milliseconds(50))
    try require(output.spoken.isEmpty && model.deferredNoticeTexts.isEmpty, "a waiting call line is dropped when the call ends")

    let delayed = DelayedCallSpeechOutput()
    let late = DarvisViewModel(speech: CallSpeechInput(), speechOutput: delayed)
    late.beginCall()
    late.isListening = true
    let five = (1...5).map { "늦은 질문 \($0)번 답이에요." }
    for (n, result) in five.enumerated() {
        let job = late.callJobs.add(text: "늦은 질문 \(n + 1)번 알려줘")
        let task = UUID(), request = UUID()
        late.callJobs.bind(id: job.id, taskID: task, requestID: request)
        late.tasks.append(TaskRecord(id: task, requestID: request, kind: .conversation, title: job.text, prompt: job.text,
                                     target: "Darvis", status: .completed, result: result))
    }
    try require(delayed.lines.isEmpty && late.deferredNoticeTexts.count == 5, "5 call results wait while the mic is held")
    late.isListening = false
    let lateExpected = Array(five.prefix(3)) + ["결과 2개가 더 있어요. 화면에서 확인해 주세요."]
    try await settle("delayed drain queued") { delayed.lines.count == lateExpected.count }
    try require(delayed.lines.map(\.text) == lateExpected, "the delayed output got the capped drain (\(delayed.lines.map(\.text)))")
    try require(late.spokenNow == nil, "nothing counts as playing before the output reports a start")
    for line in delayed.lines {
        delayed.onLineStart?(line)
        try require(late.spokenNow?.text == line.text && late.spokenNow?.answer == line.answer,
                    "spokenNow follows the late start of \(line.text) (\(String(describing: late.spokenNow?.text)))")
        try require(late.spokenWithin(5).contains(line.text), "the echo filter knows \(line.text)")
    }

    let mixedOutput = DelayedCallSpeechOutput()
    let mixed = DarvisViewModel(speech: CallSpeechInput(), speechOutput: mixedOutput)
    mixed.beginCall()
    mixed.isListening = true
    let mixedOpening = "혼합 질문 답이에요."
    let mixedJob = mixed.callJobs.add(text: "혼합 질문 알려줘")
    let mixedTask = UUID(), mixedRequest = UUID()
    mixed.callJobs.bind(id: mixedJob.id, taskID: mixedTask, requestID: mixedRequest)
    mixed.tasks.append(TaskRecord(id: mixedTask, requestID: mixedRequest, kind: .conversation, title: mixedJob.text,
                                  prompt: mixedJob.text, target: "Darvis", status: .completed, result: mixedOpening))
    for n in 1...8 { mixed.speakNotice("혼합 알림 \(n)") }
    try require(mixedOutput.lines.isEmpty && mixed.deferredNoticeTexts.count == 9, "1 call result + 8 notices wait")
    mixed.isListening = false
    try await settle("mixed drain queued") { mixedOutput.lines.count == 9 }
    let first = mixedOutput.lines[0]
    try require(first.text == mixedOpening, "the call opening drains first (\(mixedOutput.lines.map(\.text)))")
    mixedOutput.onLineStart?(first)
    try require(mixed.spokenNow?.text == mixedOpening, "the opening is playing")
    mixedOutput.spokenLines.removeAll()
    mixed.replayLastAnswer()
    try require(mixedOutput.spokenLines.map(\.text) == [mixedOpening],
                "↻ during the opening replays it, not nothing (\(mixedOutput.spokenLines.map(\.text)))")
}

@MainActor private final class CallSpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    func start() async throws { isCapturing = true }
    func stop() { isCapturing = false }
    func cancel() { isCapturing = false }
}

@MainActor private final class CallSpeechOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    var spoken: [String] = []
    func speak(_ text: String) -> Bool { spoken.append(text); return true }
    func enqueue(_ text: String) -> Bool { spoken.append(text); return true }
    func stop() { onSpeakingChange?(false) }
}

@MainActor private final class DelayedCallSpeechOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    var onLineStart: ((SpokenLine) -> Void)?
    var reportsLineStarts: Bool { true }
    var lines: [SpokenLine] = []
    var spokenLines: [SpokenLine] = []
    func speak(_ text: String) -> Bool { speak(line: SpokenLine(text)) }
    func enqueue(_ text: String) -> Bool { enqueue(line: SpokenLine(text)) }
    func speak(line: SpokenLine) -> Bool { lines = [line]; spokenLines.append(line); return true }
    func enqueue(line: SpokenLine) -> Bool { lines.append(line); return true }
    func stop() { lines.removeAll(); onSpeakingChange?(false) }
}
