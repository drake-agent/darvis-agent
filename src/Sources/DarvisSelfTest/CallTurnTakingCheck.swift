import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callTurnTakingCheck() async throws {
    setbuf(stdout, nil)
    let parts: [(String, @MainActor () async throws -> Void)] = [
        ("#6 grace rules", { try graceRulesCheck() }),
        ("#6 grace window in the listener", { try await graceListenerCheck() }),
        ("#6 countdown join, one job", { try await countdownJoinCheck() }),
        ("#6 cards keep lines with a reason", { try cardKeepsCheck() }),
        ("#6 only a real send keeps the next line", { try flashKeepsCheck() })
    ]
    var failed: [String] = []
    for (name, part) in parts {
        do {
            try await part()
            print("PART PASS: \(name)")
        } catch {
            failed.append(name)
            print("PART FAIL: \(name): \(error)")
        }
    }
    guard failed.isEmpty else { throw CheckError.failed("call turn-taking: \(failed.count) part(s) failed: \(failed.joined(separator: "; "))") }
    print("DARVIS_CALL_TURN_TAKING_OK")
}

@MainActor private func graceRulesCheck() throws {
    for done in ["README 고쳐 줘", "README 고쳐 줘.", "테스트 돌려 줄래?", "끝났다", "고마워요", "확인해 봐", "README 수정함",
                 "fix the readme", "ok"] {
        try require(CallTurnJoin.endsSentence(done), "'\(done)' reads as a finished sentence")
    }
    try require(CallTurnJoin.endsSentence("내가 할게") && CallTurnJoin.endsSentence("README 고쳐 줄게"), "할게 / 줄게 are finished")
    try require(!CallTurnJoin.endsSentence("README는 다 고쳤으니") && CallTurnJoin.endsSentence("README 고쳤니"),
                "…으니 goes on; 했니 is a question")
    for open in ["README 고쳐 주고", "README를", "README 고치고,", "그리고", "테스트 돌린 다음에", "fix the readme and", "동영상이 끊기지 않게"] {
        try require(!CallTurnJoin.endsSentence(open), "'\(open)' is not finished")
    }
    try require(CallTurnJoin.graceEndSilence == 0.70, "the grace end silence is 0.70 s (one constant)")
    let end = Date(timeIntervalSince1970: 1_000)
    try require(CallTurnJoin.step(text: "README 고쳐 주고", endedAt: end, nextStartedAt: end.addingTimeInterval(0.15), now: end.addingTimeInterval(0.5),
                                  answering: false) == .holdForNext, "an open line whose next voice began at 0.55 s waits for it")
    try require(CallTurnJoin.step(text: "README 고쳐 주고", endedAt: end, nextStartedAt: end.addingTimeInterval(0.35), now: end.addingTimeInterval(0.5),
                                  answering: false) == .deliver, "a next voice after 0.75 s of silence is a new line")
    let reportBy = end.addingTimeInterval(max(0, CallTurnJoin.graceEndSilence - VoiceActivityDetector.Config.callEndSilence))
        .addingTimeInterval(CallTurnJoin.startReportLag)
    try require(CallTurnJoin.step(text: "README 고쳐 주고", endedAt: end, nextStartedAt: nil, now: end.addingTimeInterval(0.1), answering: false)
                == .waitUntil(reportBy), "an open line with no next voice yet waits for 0.70 s of silence and the detector's report lag")
    try require(CallTurnJoin.step(text: "README 고쳐 주고", endedAt: end, nextStartedAt: nil, now: end.addingTimeInterval(0.31), answering: false)
                == .waitUntil(reportBy), "at the 0.70 s mark the line still waits for a late start report")
    try require(CallTurnJoin.step(text: "README 고쳐 주고", endedAt: end, nextStartedAt: end.addingTimeInterval(0.25), now: end.addingTimeInterval(0.42),
                                  answering: false) == .holdForNext, "a voice that began at 0.65 s, reported at 0.80 s, still joins (its real start counts)")
    try require(CallTurnJoin.step(text: "README 고쳐 주고", endedAt: end, nextStartedAt: nil, now: reportBy, answering: false) == .deliver,
                "with no voice by then the line goes")
    let shown = end.addingTimeInterval(1)
    try require(CallTurnJoin.countdownWaits(lineEndedAt: end, pendingVoice: [end.addingTimeInterval(1.5)], countdownStarted: shown,
                                            now: shown.addingTimeInterval(2.1)), "time is up but the next words are still being recognised: wait")
    try require(!CallTurnJoin.countdownWaits(lineEndedAt: end, pendingVoice: [end.addingTimeInterval(-0.5)], countdownStarted: shown,
                                             now: shown.addingTimeInterval(2.1)), "a voice from before the line does not hold the send")
    try require(!CallTurnJoin.countdownWaits(lineEndedAt: end, pendingVoice: [], countdownStarted: shown, now: shown.addingTimeInterval(2.1)),
                "nothing pending: it goes at 2 s")
    try require(CallTurnJoin.countdownWaits(lineEndedAt: end, pendingVoice: [], voiceRising: true, countdownStarted: shown,
                                            now: shown.addingTimeInterval(2.05)), "a voice the detector is still confirming holds the send")
    var rising = VoiceActivityDetector(config: .call)
    for _ in 0..<40 { _ = rising.feed(level: -60, duration: 0.05, speaking: false) }
    _ = rising.feed(level: -30, duration: 0.05, speaking: false)
    try require(rising.isRising && !rising.inSpeech, "the detector says a voice is rising before its start hold passes")
    try require(CallTurnJoin.startReportLag >= VoiceActivityDetector.Config().speakingHold, "the report lag covers the speaking start hold")
    try require(!CallTurnJoin.countdownWaits(lineEndedAt: end, pendingVoice: [end.addingTimeInterval(1.5)], countdownStarted: shown,
                                             now: shown.addingTimeInterval(CallVisible.countdown + CallTurnJoin.countdownWaitCap)),
                "a stuck recogniser never holds the send past the cap")
    try require(CallTurnJoin.step(text: "README 고쳐 줘", endedAt: end, nextStartedAt: end.addingTimeInterval(0.1), now: end, answering: false)
                == .deliver, "a finished sentence goes at the call's normal end silence")
    try require(CallTurnJoin.step(text: "음 그러니까", endedAt: end, nextStartedAt: end.addingTimeInterval(0.1), now: end, answering: true)
                == .deliver, "an approval answer is never held")
    print("PASS: grace rules")
}

@MainActor private func graceListenerCheck() async throws {
    let held = TurnHeldTranscriber()
    let listener = HandsFreeListener(transcriber: { held }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
    listener.engineEnabled = false
    listener.detectorConfig = .call
    var timers: [(Date, @MainActor () -> Void)] = []
    listener.grace.schedule = { date, work in timers.append((date, work)) }
    var heard: [HandsFreeUtterance] = []
    listener.onUtterance = { heard.append($0) }
    listener.open()
    try require(listener.pause == nil, "the listener listens")

    let firstEnd = Date().addingTimeInterval(-0.15)
    listener.enqueue(.init(url: try turnSegmentFile(), spoken: [], startedAt: firstEnd.addingTimeInterval(-1.6), voiced: 1.2, endedAt: firstEnd))
    listener.audioStarted(at: HandsFreeClock.now(), bargeIn: false)
    try require(listener.pendingVoiceStarts.contains { $0 > firstEnd }, "the voice being heard counts as pending for a countdown")
    held.finish("README 고쳐 주고")
    try require(heard.isEmpty, "the first half is held while the rest is being said (sent: \(heard.map(\.text)))")
    listener.receive(.segment(try turnSegmentFile(), voiced: 1.1), run: listener.engineRun)
    held.finish("테스트도 돌려 줘")
    try require(heard.count == 1 && heard[0].text == "README 고쳐 주고 테스트도 돌려 줘",
                "a pause inside one sentence gives one line with both halves (sent: \(heard.map(\.text)))")
    try require(heard[0].startedAt == firstEnd.addingTimeInterval(-1.6), "the joined line starts where the first half began")

    heard.removeAll()
    let done = Date().addingTimeInterval(-0.1)
    listener.enqueue(.init(url: try turnSegmentFile(), spoken: [], startedAt: done.addingTimeInterval(-1), voiced: 0.8, endedAt: done))
    held.finish("README 고쳐 줘")
    try require(heard.map(\.text) == ["README 고쳐 줘"], "a finished sentence is not held")

    heard.removeAll(); timers.removeAll()
    let lone = Date()
    listener.enqueue(.init(url: try turnSegmentFile(), spoken: [], startedAt: lone.addingTimeInterval(-1), voiced: 0.8, endedAt: lone))
    held.finish("README 고쳐 주고")
    try require(heard.isEmpty && timers.count == 1, "an open line waits for the grace window")
    try await Task.sleep(for: .milliseconds(Int((0.30 + CallTurnJoin.startReportLag) * 1000) + 50))
    timers.removeFirst().1()
    try require(heard.map(\.text) == ["README 고쳐 주고"], "with no more voice it goes alone once the window is over")

    heard.removeAll(); timers.removeAll()
    let before = Date().addingTimeInterval(-0.1)
    listener.enqueue(.init(url: try turnSegmentFile(), spoken: [], startedAt: before.addingTimeInterval(-1), voiced: 0.8, endedAt: before))
    listener.audioStarted(at: HandsFreeClock.now(), bargeIn: false)
    held.finish("README 고쳐 주고")
    try require(heard.isEmpty, "held while the next voice is heard")
    listener.receive(.segment(try turnSegmentFile(), voiced: 0.5), run: listener.engineRun)
    held.finish("Thank you.")
    try require(heard.map(\.text) == ["README 고쳐 주고"], "the next segment was filler: the held half goes alone (\(heard.map(\.text)))")

    heard.removeAll(); timers.removeAll()
    let stopped = Date()
    listener.enqueue(.init(url: try turnSegmentFile(), spoken: [], startedAt: stopped.addingTimeInterval(-1), voiced: 0.8, endedAt: stopped))
    held.finish("README 고쳐 주고")
    listener.update { $0.mic = .stopped }
    for timer in timers { timer.1() }
    try require(heard.isEmpty && listener.grace.heldText == nil, "a stop drops the held half too")
    listener.update { $0.mic = .live }
    listener.close()
    print("PASS: grace window joins a pause inside a sentence")
}

@MainActor private func countdownJoinCheck() async throws {
    let client = TurnClient()
    let model = DarvisViewModel(client: client)
    model.isDemo = false
    model.isConnected = true
    let visible = CallVisibleSession()
    let start = Date()

    let first = "README 고쳐 줘"
    let draft = try model.prepareCallJob(first)
    var send = CallVisible.makeSend(kind: .newJob(first), jobs: [], nextID: model.callJobs.nextSpokenID, say: "고칠게요", draft: draft)
    send.kind = .newJob(first)
    try require(CallVisible.route(send, riskyHeld: false) == .countdown, "a safe new job counts down")
    let intake = model.admitCallNewJob(send, countdown: true, heardAt: start) { _ in }
    let id = try unwrapOrFail(intake.jobID, "the held job is saved")
    visible.present(.countdown(send), jobs: [], decidedAt: start, now: start)
    try require(visible.blocksUtterance, "the countdown card owns the next words")

    let second = "그리고 테스트도 돌려 줘"
    let at = start.addingTimeInterval(0.5)
    try require(visible.lineOnCard(second, typed: false) == .join, "a line said while a safe countdown shows joins it, never dropped")
    try require(visible.lineOnCard("취소", typed: false) == .control && visible.lineOnCard("지금 보내기", typed: false) == .control,
                "취소 and 지금 보내기 stay the card's own words")
    let pending = try unwrapOrFail(visible.countdownSend, "the countdown's send")
    let joined = try unwrapOrFail(CallTurnJoin.appending(second, to: pending), "the joined send")
    guard case .newJob(let body) = joined.kind else { throw CheckError.failed("the joined send is still the new job") }
    try require(model.amendHeldCallIntake(body), "the held job takes the joined words")
    visible.restartCountdown(joined, now: at)
    if case .routing(let face) = visible.face {
        try require(face.say.contains("테스트도 돌려 줘"), "the restarted card shows the joined words (\(face.say))")
    } else { throw CheckError.failed("the countdown card shows") }
    try require(visible.fire(now: at.addingTimeInterval(1.9)) == nil, "the countdown starts again from the joined line")
    let fired = try unwrapOrFail(visible.fire(now: at.addingTimeInterval(CallVisible.countdown)), "the countdown fires")
    try require(model.takeHeldCallIntake() == id && model.startHeldCallIntake(id), "the one held job starts")
    try await turnSettle("job submitted") { client.prompts.count == 1 }
    let jobs = model.callJobs.snapshots(activeOnly: false)
    try require(jobs.count == 1, "one job, not two (\(jobs.map(\.text)))")
    try require(jobs[0].text == "README 고쳐 줘 그리고 테스트도 돌려 줘" && fired.body == jobs[0].text,
                "the one job holds both halves in order (\(jobs[0].text))")
    try require(client.prompts[0].contains("README 고쳐 줘") && client.prompts[0].contains("그리고 테스트도 돌려 줘"),
                "what went to Darvis carries both halves (\(client.prompts[0]))")

    let steer = CallVisibleSend(kind: .steer(jobID: "3", text: "보드\n\n폰트 키워 줘\n\n사진 (Darvis 리드라인):\n① /tmp/a.png"), say: "",
                                recipient: "", risky: false, body: "폰트 키워 줘")
    let more = try unwrapOrFail(CallTurnJoin.appending("버튼도", to: steer), "a steer joins")
    try require(more.kind == .steer(jobID: "3", text: "보드\n\n폰트 키워 줘 버튼도\n\n사진 (Darvis 리드라인):\n① /tmp/a.png") && more.body == "폰트 키워 줘 버튼도",
                "the joined words sit right after the steer's own words (\(more.kind))")
    let risky = try unwrapOrFail(CallTurnJoin.appending("그리고 main에 머지해", to: CallVisible.makeSend(kind: .steer(jobID: "3", text: "README 고쳐 줘"), jobs: [], nextID: "3", say: "")),
                                 "a joined steer")
    try require(risky.risky && CallVisible.route(risky, riskyHeld: true) == .held, "a join that turns risky waits for a tap")
    print("PASS: a line after a pause joins the countdown's one job")
}

@MainActor private func cardKeepsCheck() throws {
    let visible = CallVisibleSession()
    let now = Date()
    let held = CallVisible.makeSend(kind: .steer(jobID: "2", text: "main에 머지해"), jobs: [], nextID: "2", say: "")
    try require(held.risky, "a merge is risky")
    visible.present(.held(held), jobs: [], decidedAt: now, now: now)
    try require(visible.lineOnCard("그리고 테스트도 돌려 줘", typed: false) == .keep(reason: CallCardReason.held),
                "a held send keeps a line that is not its answer, with the reason")
    try require(visible.lineOnCard("취소", typed: false) == .control, "취소 still answers the held card")
    try require(visible.lineOnCard("1", typed: true) == .control, "a typed 1 still answers the held card")
    try require(visible.lineOnCard("아니, 테스트만 돌려 줘", typed: false) == .control, "a no answers the held card")
    _ = visible.hear("아니, 테스트만 돌려 줘", typed: false, now: now)
    try require(visible.pending == nil && visible.takeDeclinedFollowUp() == "테스트만 돌려 줘" && visible.takeDeclinedFollowUp() == nil,
                "the held send is cancelled and the follow-up is handed on once")
    visible.present(.held(held), jobs: [], decidedAt: now, now: now)
    try require(visible.lineOnCard("3번 작업 진행 상황 알려 줘", typed: false) == .keep(reason: CallCardReason.held),
                "a job number line is kept whole on a held card")
    _ = visible.hear("3번 작업 진행 상황 알려 줘", typed: false, now: now)
    try require(visible.pending == held && visible.takeDeclinedFollowUp() == nil, "the held merge is not cancelled by a job number")
    let jobs = [CallJobSnapshot(id: "1", state: .running, text: "날씨", usesScreen: false, summary: nil, lane: .research, startedAt: now, interrupted: false),
                CallJobSnapshot(id: "2", state: .running, text: "README", usesScreen: false, summary: nil, lane: .coding, startedAt: now, interrupted: false)]
    visible.present(.picker(kind: .steer(jobID: "", text: "더 빨리"), say: "어느 작업이요?"), jobs: jobs, decidedAt: now, now: now)
    try require(visible.lineOnCard("두 번째", typed: false) == .control, "a pick answers the picker")
    try require(visible.lineOnCard("그리고 테스트도 돌려 줘", typed: false) == .keep(reason: CallCardReason.picker),
                "a picker keeps another line with the reason")
    let safe = CallVisible.makeSend(kind: .steer(jobID: "2", text: "README 고쳐 줘"), jobs: [], nextID: "2", say: "")
    visible.present(.countdown(safe), jobs: [], decidedAt: now, now: now)
    _ = visible.fire(now: now.addingTimeInterval(CallVisible.countdown))
    try require(visible.lineOnCard("몇 시야", typed: false) == .keep(reason: CallCardReason.justSent) && visible.holdsLines,
                "after an automatic send a line is kept like after 지금 보내기")
    visible.tick(now: now.addingTimeInterval(CallVisible.countdown + CallVisible.sentHold + 0.1))
    try require(!visible.holdsLines && visible.lineOnCard("몇 시야", typed: false) == .route, "once the flash is gone lines go on")
    visible.reset()
    try require(visible.lineOnCard("README 고쳐 줘", typed: false) == .route, "no card: the line goes the normal way")

    let gate = AddresseeGate(judge: { _, _ in .toDarvis }, isSecret: { _ in false }, send: { _, _ in })
    let kept = gate.recordKept("그리고 테스트도 돌려 줘", reason: CallCardReason.held)
    try require(gate.lines.first { $0.id == kept }?.state == .ignored(CallCardReason.held), "the kept line shows in 들은 말 with its reason")
    try require(!AddresseeGate.wasPressed(gate.lines.first { $0.id == kept }!.state), "kept, not sent yet")
    gate.sendLine(kept)
    try require(AddresseeGate.wasPressed(gate.lines.first { $0.id == kept }!.state), "보내기 marks the line as Alex's own send")
    try require(!AddresseeGate.wasPressed(.sent(AddresseeReason.toMe)), "a line the judge sent is not a press")
    print("PASS: cards keep what they cannot take, with a reason")
}

@MainActor private func flashKeepsCheck() throws {
    let visible = CallVisibleSession()
    let now = Date()
    let jobs = [CallJobSnapshot(id: "1", state: .running, text: "날씨", usesScreen: false, summary: nil, lane: .research, startedAt: now, interrupted: false),
                CallJobSnapshot(id: "2", state: .running, text: "README", usesScreen: false, summary: nil, lane: .coding, startedAt: now, interrupted: false)]
    visible.present(.picker(kind: .steer(jobID: "", text: "더 빨리"), say: "어느 작업이요?"), jobs: jobs, decidedAt: now, now: now)
    let closed = now.addingTimeInterval(CallVisible.pickerTimeout)
    visible.tick(now: closed)
    try require(visible.flashUntil != nil, "the closed picker flashes its line")
    try require(!visible.holdsLines, "a picker that closed with no pick holds no line")
    try require(visible.lineOnCard("새 캔버스 회의 기록", typed: true) == .route
                && visible.lineOnCard("새 캔버스 회의 기록", typed: false) == .route,
                "after a picker timed out a new request goes on at once")
    visible.present(.status(jobID: nil, say: "진행 상황"), jobs: [], decidedAt: now, now: now)
    try require(!visible.holdsLines && visible.lineOnCard("몇 시야", typed: false) == .route, "a status with no job holds no line")
    let safe = CallVisible.makeSend(kind: .steer(jobID: "2", text: "README 고쳐 줘"), jobs: [], nextID: "2", say: "")
    visible.present(.countdown(safe), jobs: [], decidedAt: now, now: now)
    _ = visible.fire(now: now.addingTimeInterval(CallVisible.countdown))
    try require(visible.holdsLines && visible.lineOnCard("몇 시야", typed: false) == .keep(reason: CallCardReason.justSent),
                "right after a real send a spoken line is kept")
    try require(visible.lineOnCard("새 캔버스 회의 기록", typed: true) == .route, "a typed request right after a send is never parked")
    visible.present(.countdown(safe), jobs: [], decidedAt: now, now: now)
    _ = visible.sendNow(now: now)
    try require(visible.holdsLines && visible.lineOnCard("새 캔버스 회의 기록", typed: true) == .route, "after 지금 보내기 too")
    print("PASS: only a send that went keeps the next spoken line; a typed line is never parked")
}

@MainActor
private final class TurnHeldTranscriber: HandsFreeTranscribing {
    private var completions: [(Result<String, Error>) -> Void] = []
    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) { completions.append(completion) }
    func cancel() { completions.removeAll() }
    func finish(_ text: String) { guard !completions.isEmpty else { return }; completions.removeFirst()(.success(text)) }
}

private func turnSegmentFile() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-turn-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("segment.caf")
    try Data().write(to: url)
    return url
}

@MainActor
private func turnSettle(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<500 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw CheckError.failed("call turn-taking did not settle: \(label)")
}

@MainActor
private final class TurnClient: DarvisClient {
    var failures = 0
    var attempts: [UUID] = []
    var prompts: [String] = []
    var onFailure: (() -> Void)?

    nonisolated func listTasks() async throws -> [TaskRecord] { [] }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        attempts.append(request.requestID)
        if failures > 0 {
            failures -= 1
            onFailure?()
            throw URLError(.networkConnectionLost)
        }
        prompts.append(request.prompt)
        return TaskRecord(requestID: request.requestID, kind: .conversation, title: request.prompt, prompt: request.prompt,
                          target: "Darvis", status: .running)
    }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        attempts.append(requestID)
        prompts.append(text)
        return TaskRecord(requestID: requestID, kind: .conversation, title: text, prompt: text, target: "Darvis", status: .running)
    }
    nonisolated func cancel(_ id: UUID) async throws -> TaskRecord {
        TaskRecord(id: id, kind: .conversation, title: "cancelled", prompt: "", target: "Darvis", status: .cancelled)
    }
}
