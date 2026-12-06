import AVFoundation
import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func handsFreeCheck() async throws {
    let step = 0.02
    func run(_ detector: inout VoiceActivityDetector, level: Double, seconds: Double, speaking: Bool = false)
        -> [(time: Double, event: VoiceActivityDetector.Event)] {
        var events: [(Double, VoiceActivityDetector.Event)] = []
        var elapsed = 0.0
        while elapsed < seconds - 1e-9 {
            elapsed += step
            let event = detector.feed(level: level, duration: step, speaking: speaking)
            if event != .none { events.append((elapsed, event)) }
        }
        return events
    }

    try require(VoiceActivityDetector().config.endSilence == 0.8 && VoiceActivityDetector(config: .call).config.endSilence == 0.40,
                "0.40 s end silence only in a call, 0.8 s elsewhere")
    var vad = VoiceActivityDetector(config: .call)
    try require(run(&vad, level: -62, seconds: 3).isEmpty, "silence never starts a segment")
    try require(abs(vad.floor - (-62)) < 1.5, "the floor settles on the room's silence (\(String(format: "%.1f", vad.floor)) dB)")
    let speech = run(&vad, level: -30, seconds: 1.2)
    guard let first = speech.first, case .started(let bargeIn) = first.event else { throw CheckError.failed("speech did not start") }
    try require(!bargeIn && abs(first.time - 0.16) < 0.03, "speech starts after the 150 ms hold (at \(String(format: "%.2f", first.time)) s), no barge-in")
    let tail = run(&vad, level: -62, seconds: 1.2)
    guard let end = tail.first, case .ended(let voiced, _, let capped) = end.event else { throw CheckError.failed("speech did not end") }
    try require(abs(end.time - 0.40) < 0.03 && !capped, "the segment ends 400 ms after the voice stops (at \(String(format: "%.2f", end.time)) s)")
    try require(voiced > 1.1, "voiced time counts the hold and the words (\(String(format: "%.2f", voiced)) s)")

    var speaking = VoiceActivityDetector(config: .call)
    _ = run(&speaking, level: -60, seconds: 3)
    let leak = speaking.floor + 13
    try require(run(&speaking, level: leak, seconds: 1, speaking: true).isEmpty, "while Darvis speaks, its own leak (floor + 13 dB) starts nothing")
    var quiet = VoiceActivityDetector(config: .call)
    _ = run(&quiet, level: -60, seconds: 3)
    try require(run(&quiet, level: quiet.floor + 13, seconds: 0.4).contains { if case .started = $0.event { return true }; return false },
                "the same level starts a segment when Darvis is quiet")
    let barge = run(&speaking, level: speaking.floor + 25, seconds: 0.5, speaking: true)
    guard let interrupt = barge.first, case .started(let isBargeIn) = interrupt.event else { throw CheckError.failed("no barge-in") }
    try require(isBargeIn && abs(interrupt.time - 0.3) < 0.03, "a clear voice over Darvis barges in after 300 ms (at \(String(format: "%.2f", interrupt.time)) s)")

    for flip in [true, false] {
        var onset = VoiceActivityDetector(config: .call)
        _ = run(&onset, level: -60, seconds: 3)
        var elapsed = 0.0, startedAt: Double?
        while startedAt == nil, elapsed < 2 {
            let speakingNow = elapsed < 0.02 ? !flip : flip
            elapsed += step
            if case .started = onset.feed(level: onset.floor + 25, duration: step, speaking: speakingNow) { startedAt = elapsed }
        }
        guard let end = startedAt else { throw CheckError.failed("no start with a speaking flip") }
        try require(abs((end - onset.onsetLead) - 0) < 1e-9, "onset = first loud buffer when speaking flips \(flip ? "on" : "off") during the hold (lead \(String(format: "%.2f", onset.onsetLead)) s)")
    }

    var short = VoiceActivityDetector(config: .call)
    _ = run(&short, level: -60, seconds: 2)
    _ = run(&short, level: -25, seconds: 0.2)
    let afterShort = run(&short, level: -60, seconds: 1)
    try require(afterShort.contains { if case .dropped = $0.event { return true }; return false }, "a 200 ms burst is dropped (under 300 ms of voice)")

    var long = VoiceActivityDetector(config: .call)
    _ = run(&long, level: -60, seconds: 2)
    var minute: [(time: Double, event: VoiceActivityDetector.Event)] = []
    for _ in 0..<155 {
        minute += run(&long, level: -28, seconds: 0.3)
        minute += run(&long, level: -58, seconds: 0.1)
    }
    try require(minute.contains { if case .ended(_, let total, true) = $0.event { return abs(total - 60) < 0.05 }; return false },
                "a minute of talk is cut at 60 s and sent")
    var fan = VoiceActivityDetector(config: .call)
    _ = run(&fan, level: -60, seconds: 2)
    let fanEvents = run(&fan, level: -42, seconds: 15)
    try require(fanEvents.contains { if case .ended(_, let total, false) = $0.event { return total < 12 }; return false },
                "a steady new noise ends its segment within seconds (the floor rises inside it too)")

    var noisy = VoiceActivityDetector(config: .call)
    _ = run(&noisy, level: -40, seconds: 25)
    try require(noisy.floor > -42, "the floor follows a louder room (\(String(format: "%.1f", noisy.floor)) dB)")
    try require(run(&noisy, level: -35, seconds: 1).isEmpty, "talk 5 dB over a noisy floor does not start")

    let said = ["T7은 빠르고 튼튼해요.", "지금 장바구니에 두 개 담겨 있네요."]
    for junk in ["감사합니다.", "Thank you.", "구독과 좋아요 부탁드립니다", "시청해 주셔서 감사합니다", " ", "..."] {
        try require(HandsFreeFilter.verdict(junk, recentSpoken: []) != .send(junk.trimmingCharacters(in: .whitespaces)), "drops '\(junk)'")
    }
    try require(HandsFreeFilter.verdict("T7은 빠르고 튼튼해요", recentSpoken: said) == .drop("echo"), "Darvis's own sentence heard back is dropped")
    try require(HandsFreeFilter.verdict("장바구니에 두 개 담겨", recentSpoken: said) == .drop("echo"), "a fragment of what Darvis said is dropped")
    try require(HandsFreeFilter.verdict("감사합니다 그거 장바구니에서 빼 줘", recentSpoken: said) == .send("감사합니다 그거 장바구니에서 빼 줘"),
                "a real request that starts with 감사합니다 is sent")
    try require(HandsFreeFilter.verdict("요즘 외장 SSD 뭐가 괜찮아?", recentSpoken: said) == .send("요즘 외장 SSD 뭐가 괜찮아?"), "a new question is sent")

    var conditions = HandsFreeConditions()
    try require(conditions.pause == .closed, "closed window: not listening")
    conditions.windowOpen = true
    try require(conditions.pause == nil, "open window: listening")
    for (change, expected) in [({ (c: inout HandsFreeConditions) in c.mic = .muted }, HandsFreeConditions.Pause.muted),
                               ({ $0.pushToTalk = true }, .pushToTalk), ({ $0.thoughtRecording = true }, .thought),
                               ({ $0.textGrabbing = true }, .textGrab), ({ $0.mic = .stopped }, .stopped),
                               ({ $0.hasInputDevice = false }, .noDevice), ({ $0.microphoneAllowed = false }, .permission)] {
        var paused = conditions
        change(&paused)
        try require(paused.pause == expected, "pause: \(expected.rawValue)")
    }

    for yes in ["통화하자", "통화 하자.", "통화 모드", "다비스 통화 모드 켜 줘", "통화 시작", "call mode"] {
        try require(CallMode.isOpenRequest(yes), "'\(yes)' opens the call window")
    }
    for no in ["엄마랑 통화했어", "통화 기록 보여 줘", "통화하자고 했던 사람 누구야", "오늘 통화 몇 번 했어?"] {
        try require(!CallMode.isOpenRequest(no), "'\(no)' goes to the conversation")
    }

    let recognizer = ScriptedTranscriber()
    let listener = HandsFreeListener(transcriber: { recognizer }, inputAvailable: { false }, permission: { true })
    var sent: [String] = []
    listener.onUtterance = { sent.append($0.text) }
    listener.open()
    try require(listener.pause == .noDevice && !listener.running, "no input device: paused with a reason, no engine, no crash")
    MicrophoneArbiter.shared.claim("talk")
    try require(listener.conditions.pushToTalk && !listener.running, "push to talk claims the microphone: the listener holds nothing")
    MicrophoneArbiter.shared.release("talk")
    try require(!listener.conditions.pushToTalk, "the claim is released after push to talk")
    MicrophoneArbiter.shared.claim("thought")
    try require(listener.conditions.thoughtRecording, "생각 녹음 claims the microphone too")
    MicrophoneArbiter.shared.release("thought")
    listener.deliver("요즘 외장 SSD 뭐가 괜찮아?", spoken: [])
    try require(sent.isEmpty && listener.lastDrop == "paused", "nothing is sent while the listener is paused")
    let denied = HandsFreeListener(transcriber: { recognizer }, inputAvailable: { true }, permission: { false })
    denied.update { $0.windowOpen = true; $0.microphoneAllowed = false }
    try require(denied.pause == .permission && !denied.running, "no microphone permission: paused, no engine")

    let held = HeldTranscriber()
    let live = HandsFreeListener(transcriber: { held }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
    live.engineEnabled = false
    var heard: [String] = []
    var utterances: [HandsFreeUtterance] = []
    live.onUtterance = { heard.append($0.text); utterances.append($0) }
    live.open()
    try require(live.pause == nil, "open with a device and permission: listening")
    live.deliver("요즘 외장 SSD 뭐가 괜찮아?", spoken: said)
    live.deliver("Thank you.", spoken: said)
    live.deliver("T7은 빠르고 튼튼해요", spoken: said)
    try require(heard == ["요즘 외장 SSD 뭐가 괜찮아?"] && live.lastDrop == "echo", "the listener sends real words and drops the rest")

    live.deliver("네", spoken: said, voiced: 0.2)
    try require(heard.count == 1 && live.lastDrop == "hallucination", "a bare 네 with no question is filler")
    live.lastSpokenQuestion = { ("README도 고칠까요?", Date().addingTimeInterval(-2)) }
    live.deliver("네", spoken: said, voiced: 0.5)
    try require(heard.last == "네" && heard.count == 2, "a 네 right after Darvis asked is sent (\(heard))")
    live.deliver("네", spoken: said, voiced: 0.2)
    try require(heard.count == 2, "too little voice: still filler")
    live.lastSpokenQuestion = { ("README도 고칠까요?", Date().addingTimeInterval(-9)) }
    live.deliver("네", spoken: said, voiced: 0.5)
    try require(heard.count == 2, "past the follow-up window: still filler")
    live.lastSpokenQuestion = { nil }
    heard.removeAll(); utterances.removeAll()
    live.deliver("요즘 외장 SSD 뭐가 괜찮아?", spoken: said)

    let echoFile = try segmentFile()
    live.enqueue(.init(url: echoFile, spoken: ["지금 장바구니에 두 개 담겨 있네요."]))
    held.finish("지금 장바구니에 두 개 담겨 있네요")
    try require(heard.count == 1 && live.lastDrop == "echo" && !FileManager.default.fileExists(atPath: echoFile.path),
                "a segment's echo reference is the speech recorded with it; its audio is deleted after recognition")

    let inFlight = try segmentFile()
    let queued = try segmentFile()
    live.enqueue(.init(url: inFlight, spoken: []))
    live.enqueue(.init(url: queued, spoken: []))
    try require(live.transcribing && live.activeSegment == inFlight && live.segmentQueue.count == 1, "one segment in recognition, one queued")
    let before = live.generation
    live.update { $0.mic = .stopped }
    try require(held.cancelled && !FileManager.default.fileExists(atPath: inFlight.path) && !FileManager.default.fileExists(atPath: queued.path)
                && live.segmentQueue.isEmpty && live.activeSegment == nil && live.generation > before,
                "stop cancels recognition, deletes the active and queued audio, and bumps the generation")
    held.finish("장바구니에서 T7 지워 줘")
    try require(heard.count == 1, "a transcript that returns after ⌃⌥S is never sent")
    live.update { $0.mic = .live }

    let closing = try segmentFile()
    live.enqueue(.init(url: closing, spoken: []))
    live.close()
    try require(!FileManager.default.fileExists(atPath: closing.path) && live.activeSegment == nil, "closing during recognition deletes its audio")
    held.finish("닫힌 뒤 들린 말")
    try require(heard.count == 1, "nothing is sent after the window closed")

    do {
        let ears = HandsFreeListener(transcriber: { held }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
        ears.engineEnabled = false
        var holds: [UUID] = []
        var settled: [(UUID, Bool)] = []
        ears.onBargeIn = { let id = UUID(); holds.append(id); return id }
        ears.onBargeInSettled = { settled.append(($0, $1)) }
        ears.open()
        ears.receive(.started(bargeIn: true, audioStart: HandsFreeClock.now()), run: ears.engineRun)
        try require(ears.hearing && holds.count == 1 && ears.openSegment?.bargeIn == holds[0], "a barge-in opens a segment with its hold")
        let run = ears.engineRun
        ears.receive(.failed("input lost"), run: run)
        try require(!ears.hearing && settled.count == 1 && settled[0].0 == holds[0] && !settled[0].1 && ears.lastError == "input lost",
                    "a capture failure mid-segment ends it and settles its barge-in hold as no words")
        ears.receive(.started(bargeIn: true, audioStart: HandsFreeClock.now()), run: run)
        try require(!ears.hearing && holds.count == 1, "a start the stopped engine queued opens nothing and makes no hold")
        let late = try segmentFile()
        ears.receive(.segment(late, voiced: 1.2), run: run)
        try require(!FileManager.default.fileExists(atPath: late.path) && ears.segmentQueue.isEmpty && !ears.transcribing,
                    "a segment the stopped engine queued is deleted, never recognised")
        ears.receive(.started(bargeIn: true, audioStart: HandsFreeClock.now()), run: ears.engineRun)
        ears.receive(.dropped, run: ears.engineRun)
        try require(!ears.hearing && settled.count == 2 && settled[1].0 == holds[1] && ears.lastDrop == "short", "a short sound settles its hold")
        ears.receive(.started(bargeIn: false, audioStart: HandsFreeClock.now() - 0.5), run: ears.engineRun)
        guard let open = ears.openSegment else { throw CheckError.failed("a plain segment is open") }
        let file = try segmentFile()
        ears.receive(.segment(file, voiced: 0.6), run: ears.engineRun)
        try require(!ears.hearing && ears.activeSegment == file && open.bargeIn == nil && settled.count == 2,
                    "an ended segment goes to recognition; no hold to settle")
        ears.close()
        try require(!ears.transcribing && !ears.hearing, "closing ends recognition and hearing")
    }

    live.open()
    live.update { $0.mic = .muted }
    live.close()
    live.open()
    try require(live.conditions.mic == .live && live.pause == nil, "a reopened call is not left muted")

    let approvalID = UUID(), otherID = UUID()
    var onScreen: UUID? = nil
    live.currentApproval = { onScreen }
    live.deliver("네", spoken: [])
    try require(heard.count == 1 && live.lastDrop == "hallucination", "without an approval a bare 네 is dropped")
    onScreen = approvalID
    live.deliver("네", spoken: [], approval: nil)
    try require(heard.count == 1 && live.lastDrop == "hallucination", "a 네 recorded before the approval appeared is dropped")
    live.deliver("네", spoken: [], approval: otherID)
    try require(heard.count == 1, "a 네 recorded for another approval is dropped")
    live.deliver("네", spoken: [], approval: approvalID, voiced: 0.35)
    try require(heard.count == 1, "a 네 with under 0.45 s of voice is dropped")
    live.deliver("네", spoken: [], approval: approvalID, voiced: 0.6)
    live.deliver("아니 메모장에", spoken: [], approval: approvalID, voiced: 0.9)
    try require(heard.suffix(2) == ["네", "아니 메모장에"] && utterances.last?.approvalID == approvalID,
                "recorded for this approval with enough voice, 네 and 아니 … reach the approval gate with the approval's id")

    onScreen = nil
    let early = try segmentFile()
    live.enqueue(.init(url: early, spoken: [], approvalID: nil, startedAt: Date(), voiced: 0.8))
    onScreen = approvalID
    held.finish("네")
    try require(heard.count == 3, "a 네 whose recording began before the approval was shown never reaches the gate")
    live.close()

    let noSpeech = HandsFreeListener(transcriber: { held }, inputAvailable: { true }, permission: { true }, speechPermission: { .denied })
    noSpeech.engineEnabled = false
    noSpeech.usesOnDeviceRecognition = { true }
    noSpeech.open()
    try require(noSpeech.pause == .speechPermission && !(noSpeech.pause?.line ?? "").isEmpty, "on-device recognition without Speech permission: paused with a reason")
    noSpeech.close()

    let changing = HandsFreeListener(transcriber: { held }, inputAvailable: { false }, permission: { true }, speechPermission: { .authorized })
    changing.engineEnabled = false
    changing.update { $0.windowOpen = true }
    let pending = try segmentFile()
    changing.enqueue(.init(url: pending, spoken: []))
    changing.configurationChanged()
    try require(changing.pause == .noDevice && !FileManager.default.fileExists(atPath: pending.path), "an input change re-checks the device and drops pending audio")

    let warm = HandsFreeListener(transcriber: { held }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
    warm.engineEnabled = false
    warm.update { $0.windowOpen = true }
    warm.engineStartedAt = Date()
    let warmPending = try segmentFile()
    warm.enqueue(.init(url: warmPending, spoken: []))
    warm.configurationChanged()
    warm.configurationChanged()
    try require(warm.deferredConfiguration != nil && FileManager.default.fileExists(atPath: warmPending.path),
                "a change during the warm-up is deferred (coalesced), not dropped")
    try await Task.sleep(for: .seconds(1.4))
    try require(warm.deferredConfiguration == nil && !FileManager.default.fileExists(atPath: warmPending.path),
                "after the warm-up the deferred change is handled (engine not running → rebuilt, pending audio dropped)")
    warm.close()
    try await segmentQueueCheck()
    try await callErrorLineCheck()
    try await handsFreeCaptureFailureCheck()
    try handsFreeSelectionCheck()
    try handsFreeMonoCheck()
    try await handsFreeFileCheck()
    print("HANDS_FREE_OK")
}

@MainActor
private func handsFreeSelectionCheck() throws {
    let transcriber = HeldTranscriber()
    let listener = HandsFreeListener(transcriber: { transcriber }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
    listener.engineEnabled = false
    listener.open()
    defer { listener.close() }
    let catalog = BotCatalog()
    let first = CallJobSelection(catalog: catalog, botID: BotCatalog.researchID, codingFolder: "/tmp/speech-a")
    let second = CallJobSelection(catalog: catalog, botID: BotCatalog.codingID, codingFolder: "/tmp/speech-b")
    var selection: CallJobSelection? = first
    var delivered: [HandsFreeUtterance] = []
    listener.currentCallJobSelection = { selection }
    listener.onUtterance = { delivered.append($0) }
    listener.receive(.started(bargeIn: false, audioStart: HandsFreeClock.now()), run: listener.engineRun)
    try require(listener.openSegment?.selection == first, "the selection is read when the voice begins")
    selection = second
    listener.receive(.segment(try segmentFile(), voiced: 1.2), run: listener.engineRun)
    listener.receive(.started(bargeIn: false, audioStart: HandsFreeClock.now()), run: listener.engineRun)
    selection = nil
    listener.receive(.segment(try segmentFile(), voiced: 1.2), run: listener.engineRun)
    try require(listener.segmentQueue.count == 1 && listener.segmentQueue.first?.selection == second,
                "a queued segment keeps the selection from its own start")
    transcriber.finish("첫 번째 문장을 조사해 줘")
    transcriber.finish("두 번째 문장을 조사해 줘")
    try require(delivered.map(\.selection) == [first, second],
                "slow recognition delivers each line with the selection from its own start, after later changes")

    listener.receive(.started(bargeIn: false, audioStart: HandsFreeClock.now()), run: listener.engineRun)
    selection = first
    listener.receive(.segment(try segmentFile(), voiced: 1.2), run: listener.engineRun)
    transcriber.finish("셋째 문장도 조사해 줘")
    try require(delivered.count == 3 && delivered.last?.selection == nil,
                "a line begun with no selection stays without one; a later choice is not taken")
    print("PASS: hands-free lines keep the bot and folder chosen when the voice began")
}

@MainActor private func segmentQueueCheck() async throws {
    var failures: [String] = []
    let now = Date()
    var full = SegmentQueue<Int>()
    var dropped: [Int] = []
    for index in 1...9 { dropped += full.append(index, endedAt: now) }
    if !(dropped == [1] && full.waiting == Array(2...9)) { failures.append("13a: 9 appended -> dropped \(dropped), left \(full.waiting)") }

    var aged = SegmentQueue<String>()
    _ = aged.append("old", endedAt: now.addingTimeInterval(-61))
    _ = aged.append("new", endedAt: now.addingTimeInterval(-1))
    let next = aged.next(now: now)
    if !(next.segment == "new" && next.dropped == ["old"] && aged.active == "new") {
        failures.append("13b: next -> \(String(describing: next.segment)), dropped \(next.dropped), active \(String(describing: aged.active))")
    }

    var cancelled = SegmentQueue<Int>()
    for index in 1...3 { _ = cancelled.append(index, endedAt: now) }
    _ = cancelled.next(now: now)
    let all = cancelled.cancelAll()
    let after = cancelled.next(now: now).segment
    if !(Set(all) == [1, 2, 3] && all.count == 3 && after == nil) { failures.append("14: cancelAll -> \(all), then next \(String(describing: after))") }

    let made = SilentTranscribers()
    let listener = HandsFreeListener(transcriber: { made.make() }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
    listener.engineEnabled = false
    listener.transcribeDeadline = .milliseconds(50)
    listener.open()
    let firstFile = try segmentFile(), secondFile = try segmentFile()
    listener.enqueue(.init(url: firstFile, spoken: []))
    listener.enqueue(.init(url: secondFile, spoken: []))
    var moved = false
    for _ in 0..<40 {
        try await Task.sleep(for: .milliseconds(50))
        if !FileManager.default.fileExists(atPath: firstFile.deletingLastPathComponent().path), made.all.count >= 2 { moved = true; break }
    }
    let firstCancels = made.all.first?.cancels ?? 0
    let secondHeard = made.all.count >= 2 && made.all[1].audio == secondFile
    if !(moved && firstCancels == 1 && secondHeard && listener.lastError == "말이 밀려 오래된 말을 버렸어요") {
        failures.append("13c: deadline -> moved \(moved), first cancels \(firstCancels), second heard \(secondHeard), notice \(String(describing: listener.lastError))")
    }
    listener.close()
    try? FileManager.default.removeItem(at: secondFile.deletingLastPathComponent())
    try require(failures.isEmpty, "call segments are bounded: " + failures.joined(separator: "; "))
    print("PASS: segment queue budget, age, cancel and recogniser deadline (13a-c, 14)")
}

@MainActor private func callErrorLineCheck() async throws {
    var failures: [String] = []
    let made = SilentTranscribers()
    let dropping = HandsFreeListener(transcriber: { made.make() }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
    dropping.engineEnabled = false
    dropping.transcribeDeadline = .milliseconds(50)
    dropping.open()
    let droppedFile = try segmentFile()
    dropping.enqueue(.init(url: droppedFile, spoken: []))
    for _ in 0..<40 where dropping.lastError == nil { try await Task.sleep(for: .milliseconds(50)) }
    if dropping.stateLine != SegmentQueue<HandsFreeListener.Segment>.dropNotice {
        failures.append("dropped speech -> \(String(describing: dropping.stateLine))")
    }
    dropping.update { $0.mic = .muted }
    if dropping.stateLine != HandsFreeConditions.Pause.muted.line { failures.append("muted over a drop -> \(String(describing: dropping.stateLine))") }
    dropping.update { $0.mic = .live }
    dropping.close()

    let held = HeldTranscriber()
    let failing = HandsFreeListener(transcriber: { held }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
    failing.engineEnabled = false
    failing.open()
    failing.enqueue(.init(url: try segmentFile(), spoken: []))
    held.fail(URLError(.notConnectedToInternet))
    let failedLine = failing.stateLine
    if failedLine == nil || failedLine == URLError(.notConnectedToInternet).localizedDescription || (failedLine?.count ?? 0) > 40 {
        failures.append("recogniser failure -> \(String(describing: failedLine))")
    }
    failing.enqueue(.init(url: try segmentFile(), spoken: []))
    held.finish("")
    if failing.stateLine != failedLine { failures.append("failure, then an empty answer -> \(String(describing: failing.stateLine))") }
    failing.enqueue(.init(url: try segmentFile(), spoken: []))
    held.finish("안녕")
    if failing.stateLine != nil { failures.append("failure, then a transcript -> \(String(describing: failing.stateLine))") }
    failing.transcribeDeadline = .milliseconds(50)
    failing.enqueue(.init(url: try segmentFile(), spoken: []))
    for _ in 0..<40 where failing.lastError == nil { try await Task.sleep(for: .milliseconds(50)) }
    let dropLine = failing.stateLine
    failing.enqueue(.init(url: try segmentFile(), spoken: []))
    held.finish("안녕")
    if dropLine != SegmentQueue<HandsFreeListener.Segment>.dropNotice || failing.stateLine != nil {
        failures.append("drop \(String(describing: dropLine)), then a transcript -> \(String(describing: failing.stateLine))")
    }
    failing.close()
    try require(failures.isEmpty, "the Mac call shows the listener's error: " + failures.joined(separator: "; "))
    print("PASS: Mac call state line shows dropped speech and recogniser failure, pause wins, cleared by a transcript (13d)")
}

@MainActor
private final class SilentTranscribers {
    final class One: HandsFreeTranscribing {
        private(set) var audio: URL?
        private(set) var cancels = 0
        func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) { self.audio = audio }
        func cancel() { cancels += 1 }
    }
    private(set) var all: [One] = []
    func make() -> One { let one = One(); all.append(one); return one }
}

private func segmentFile() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-call-check-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("segment.caf")
    try Data([0]).write(to: url)
    return url
}

@MainActor
private final class ScriptedTranscriber: HandsFreeTranscribing {
    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) { completion(.success("")) }
    func cancel() {}
}

@MainActor
private final class HeldTranscriber: HandsFreeTranscribing {
    private var completion: ((Result<String, Error>) -> Void)?
    private(set) var cancelled = false
    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) { self.completion = completion; cancelled = false }
    func cancel() { cancelled = true }
    func finish(_ text: String) { let done = completion; completion = nil; done?(.success(text)) }
    func fail(_ error: Error) { let done = completion; completion = nil; done?(.failure(error)) }
}

extension HandsFreeListener {
    func deliver(_ text: String, spoken: [String], approval: UUID? = nil, voiced: Double = 1) {
        deliver(text, segment: .init(url: URL(fileURLWithPath: "/nonexistent"), spoken: spoken, approvalID: approval, voiced: voiced))
    }
}

func handsFreeMonoCheck() throws {
    let rate = 48_000.0, frames: AVAudioFrameCount = 4_800
    guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 10),
          case let wide = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: true, channelLayout: layout),
          let buffer = AVAudioPCMBuffer(pcmFormat: wide, frameCapacity: frames), let data = buffer.floatChannelData?[0] else {
        throw CheckError.failed("10-channel test buffer")
    }
    buffer.frameLength = frames
    for frame in 0..<Int(frames) {
        let value = Float(0.3 * sin(2 * Double.pi * 440 * Double(frame) / rate))
        for channel in 0..<10 { data[frame * 10 + channel] = value }
    }
    guard let mono = HandsFreeAudio.mono(buffer), let samples = mono.floatChannelData?[0] else { throw CheckError.failed("mono buffer") }
    try require(mono.format.channelCount == 1 && !mono.format.isInterleaved && mono.frameLength == frames, "mono keeps every frame in one channel")
    try require(abs(samples[100] - data[1000]) < 1e-6, "mono takes channel 0 of each interleaved frame")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-mono-check-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let segment = folder.appendingPathComponent("segment.caf"), upload = folder.appendingPathComponent("upload.caf")
    do {
        let file = try AVAudioFile(forWriting: segment, settings: mono.format.settings, commonFormat: mono.format.commonFormat, interleaved: false)
        try file.write(from: mono)
    }
    let convert = Process()
    convert.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
    convert.arguments = ["-f", "caff", "-d", "LEI16@16000", "-c", "1", segment.path, upload.path]
    try convert.run(); convert.waitUntilExit()
    let converted = try AVAudioFile(forReading: upload)
    guard let read = AVAudioPCMBuffer(pcmFormat: converted.processingFormat, frameCapacity: AVAudioFrameCount(converted.length)) else {
        throw CheckError.failed("converted buffer")
    }
    try converted.read(into: read)
    let peak = (0..<Int(read.frameLength)).reduce(Float(0)) { max($0, abs(read.floatChannelData?[0][$1] ?? 0)) }
    try require(convert.terminationStatus == 0 && peak > 0.1, "the mono segment is still loud after the Whisper upload conversion (peak \(peak))")
}

@MainActor
func handsFreeFileCheck() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-file-source-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let rate = 16_000.0
    let wav = folder.appendingPathComponent("burst.wav")
    do {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(3 * rate)) else { throw CheckError.failed("burst buffer") }
        buffer.frameLength = AVAudioFrameCount(3 * rate)
        for frame in 0..<Int(3 * rate) {
            let time = Double(frame) / rate
            let value = time >= 0.5 && time < 1.7 ? Float(0.15 * sin(2 * Double.pi * 440 * time)) : 0
            buffer.floatChannelData![0][frame] = value
            buffer.floatChannelData![1][frame] = value
        }
        let file = try AVAudioFile(forWriting: wav, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                                              AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false],
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }
    let source = try HandsFreeFileSource(url: wav)
    try require(abs(source.duration - 3) < 0.02 && source.format.sampleRate == 48_000 && source.format.channelCount == 1,
                "the file is read and converted to a 48 kHz mono stream (\(String(format: "%.3f", source.duration)) s)")
    let link = folder.appendingPathComponent("link.wav")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: wav)
    try require((try? HandsFreeFileSource(url: link)) == nil, "a symbolic link is refused (regular files only)")
    try require((try? HandsFreeFileSource(url: folder)) == nil, "a folder is refused")
    let notAudio = folder.appendingPathComponent("notes.wav")
    try Data("not audio".utf8).write(to: notAudio)
    try require((try? HandsFreeFileSource(url: notAudio)) == nil, "a file that is not audio is refused")

    let recognizer = FileSegmentTranscriber()
    let listener = HandsFreeListener(transcriber: { recognizer }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
    listener.fileSource = source
    listener.detectorConfig = .call
    var events: [String] = []
    var sent: [String] = []
    listener.onTrace = { event, _ in events.append(event) }
    listener.onUtterance = { sent.append($0.text) }
    listener.open()
    try require(listener.running && listener.voiceProcessing == false && events.contains("engine on"),
                "the listener starts on the file (no input device, no voice processing)")
    var peak = 0.0
    let begun = Date()
    while sent.isEmpty, Date().timeIntervalSince(begun) < 9 {
        peak = max(peak, MicLevel.shared.value)
        try await Task.sleep(for: .milliseconds(20))
    }
    let elapsed = Date().timeIntervalSince(begun)
    try require(sent == ["테스트 문장입니다"], "the tone became one segment, was recognised and sent (after \(String(format: "%.1f", elapsed)) s)")
    try require(events.filter { $0 == "segment start" }.count == 1 && events.filter { $0 == "segment end" }.count == 1,
                "exactly one segment (events: \(events.joined(separator: ", ")))")
    try require(peak > 0.5, "the level reached MicLevel while the tone played (peak \(String(format: "%.2f", peak)))")
    try require(elapsed > 3.2 && elapsed < 6.5, "fed at real-time pace (sent \(String(format: "%.1f", elapsed)) s after opening)")
    guard let heard = recognizer.heard.first else { throw CheckError.failed("no segment reached the recogniser") }
    try require(heard.seconds > 1.70 && heard.seconds < 3.0 && heard.peak > 0.1,
                "the segment holds the tone with its pre-roll and tail (\(String(format: "%.2f", heard.seconds)) s, peak \(String(format: "%.2f", heard.peak)))")
    listener.close()
    try require(!listener.running, "closing stops taking buffers")
    source.finish()
    if let index = CommandLine.arguments.firstIndex(of: "--hands-free-file"), CommandLine.arguments.indices.contains(index + 1) {
        let given = try HandsFreeFileSource(url: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
        let recording = FileSegmentTranscriber()
        let probe = HandsFreeListener(transcriber: { recording }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
        probe.fileSource = given
        var starts = 0
        probe.onTrace = { event, _ in if event == "segment start" { starts += 1 } }
        probe.open()
        try await Task.sleep(for: .seconds(HandsFreeFileSource.leadIn + given.duration + 1.5))
        probe.close()
        given.finish()
        let lengths = recording.heard.map { String(format: "%.2f s", $0.seconds) }.joined(separator: ", ")
        try require(starts >= 1 && !recording.heard.isEmpty, "the given file (\(String(format: "%.2f", given.duration)) s) makes \(recording.heard.count) segment(s): \(lengths)")
    }
    print("HANDS_FREE_FILE_OK")
}

@MainActor
private final class FileSegmentTranscriber: HandsFreeTranscribing {
    private(set) var heard: [(seconds: Double, peak: Float)] = []
    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {
        if let file = try? AVAudioFile(forReading: audio),
           let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
           (try? file.read(into: buffer)) != nil, let samples = buffer.floatChannelData?[0] {
            let peak = (0..<Int(buffer.frameLength)).reduce(Float(0)) { max($0, abs(samples[$1])) }
            heard.append((Double(file.length) / file.processingFormat.sampleRate, peak))
        }
        completion(.success("테스트 문장입니다"))
    }
    func cancel() {}
}
