import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callStopCheck() async throws {
    let stop = CallVisible.makeSend(kind: .cancel(jobID: "1"), jobs: [], nextID: "1", say: "1번 멈출게요")
    try require(!stop.risky && CallVisible.route(stop, riskyHeld: true) == .immediate
                && CallVisible.route(stop, riskyHeld: false) == .immediate, "a named stop goes at once")
    let research = CallVisible.makeSend(kind: .newJob("서울 날씨 알아봐"), jobs: [], nextID: "2", say: "알아볼게요")
    try require(CallVisible.route(research, riskyHeld: false) == .countdown, "a safe new job still counts down")
    let running = CallJobSnapshot(id: "1", state: .running, text: "날씨", usesScreen: false, summary: nil, lane: .research, startedAt: Date())
    let picker = CallVisibleSession()
    let now = Date()
    picker.present(.picker(kind: .cancel(jobID: ""), say: "어느 걸 멈출까요?"), jobs: [running], decidedAt: now, now: now)
    guard case .commit(let picked) = picker.hear("1", typed: true, now: now), case .cancel(let id) = picked.kind, id == "1" else {
        throw CheckError.failed("a stop picked by number goes at once")
    }

    var conditions = HandsFreeConditions()
    conditions.windowOpen = true
    let window = CallWindowState()
    window.mic = .stopped; conditions.mic = window.mic
    try require(conditions.pause == .stopped && window.muted, "after ⌃⌥S the call is deaf and the button offers 켜기")
    window.mic = window.mic.toggled; conditions.mic = window.mic
    try require(conditions.pause == nil && !window.muted, "one press after ⌃⌥S listens again")
    window.mic = window.mic.toggled; conditions.mic = window.mic
    try require(conditions.pause == .muted && window.muted, "the next press mutes")
    window.mic = .stopped; conditions.mic = window.mic
    try require(conditions.pause == .stopped && window.mic.toggled == .live, "⌃⌥S while muted still needs one press")

    var phase = CallClosePhase()
    try require(phase.requestOpen() && !phase.isClosing, "an open with nothing closing goes at once")
    try require(phase.beginClose() && !phase.beginClose(), "a second close inside the animation is ignored")
    try require(!phase.requestOpen() && !phase.requestOpen(), "\"통화하자\" during the close waits")
    try require(phase.finishClose() && phase.state == .idle, "the close's end opens the waiting call")
    try require(phase.beginClose() && !phase.finishClose() && phase.requestOpen(), "a close with no open waiting stays closed")

    let card = CallVisibleSession()
    card.present(.countdown(research), jobs: [], decidedAt: now, now: now)
    try require(card.blocksUtterance, "the card counts down")
    card.cancel(now: now.addingTimeInterval(0.5))
    try require(card.fire(now: now.addingTimeInterval(2.1)) == nil && card.sendNow(now: now.addingTimeInterval(2.1)) == nil,
                "a cancelled card sends nothing")

    let judge = StopJudge()
    var sent: [String] = []
    let gate = AddresseeGate(judge: { line, _ in await judge.verdict(line) }, isSecret: { _ in false },
                             send: { _, text in sent.append(text) })
    gate.policy = .send
    let judged = gate.hear("이 문장은 판단 중이에요")
    try await stopSettle("judge asked") { judge.waiting.count == 1 }
    gate.dropJudging()
    judge.answer(.toDarvis)
    try await stopSettle("late verdict ignored") { judge.waiting.isEmpty }
    for _ in 0..<20 { await Task.yield() }
    try require(sent.isEmpty, "a verdict that lands after the stop sends nothing (\(sent))")
    guard let line = gate.lines.first(where: { $0.id == judged }), case .ignored(let reason) = line.state,
          reason == AddresseeReason.stopped else { throw CheckError.failed("the stopped line shows as not sent") }
    gate.hear("다음 말")
    try await stopSettle("next judged") { judge.waiting.count == 1 }
    judge.answer(.toDarvis)
    try await stopSettle("next sent") { sent == ["다음 말"] }
    gate.sendLine(judged)
    try require(sent == ["다음 말", "이 문장은 판단 중이에요"], "보내기 still sends the stopped line by hand")

    do {
        let client = StopClient()
        let output = StopSpeechOutput()
        let model = DarvisViewModel(client: client, speech: StopSpeechInput(), speechOutput: output)
        model.isConnected = true
        model.beginCall()
        let id = try unwrapOrFail(model.launchCallJob("서울 날씨 알아봐"), "the job starts")
        try await stopSettle("submit in flight") { client.pending != nil }
        try require(model.callJobs.job(id)?.taskID == nil, "the job is not bound while its submit is on the way")
        model.stopCallJobs()
        try require(model.callJobs.job(id)?.state == .cancelled, "⌃⌥S cancels a job whose request is still on its way")
        let record = client.land()
        try await stopSettle("landed record cancelled") { client.cancelled.contains(record.id) }
        try require(model.callJobs.job(id)?.taskID == nil, "the landed record is never bound to the stopped job")
        client.finish(record.id, result: "서울은 맑고 18도예요.")
        model.refresh()
        try await stopSettle("refreshed") { model.tasks.contains { $0.id == record.id && $0.status == .completed } }
        for _ in 0..<20 { await Task.yield() }
        try require(output.spoken.isEmpty && model.callJobs.job(id)?.state == .cancelled,
                    "the stopped job's answer is never read (\(output.spoken))")

        let first = try unwrapOrFail(model.launchCallJob("부산 날씨 알아봐"), "first job")
        let second = try unwrapOrFail(model.launchCallJob("대구 날씨 알아봐"), "second job")
        try require(model.callJobs.job(second)?.state == .queued, "a second research job waits")
        try await stopSettle("first in flight") { client.pending != nil }
        model.stopCallJobs()
        _ = client.land()
        for _ in 0..<20 { await Task.yield() }
        try require(model.callJobs.job(first)?.state == .cancelled && model.callJobs.job(second)?.state == .cancelled
                    && client.pending == nil && client.submits == 2,
                    "⌃⌥S stops queued work as well; nothing new is submitted (\(client.submits) submits)")
    }

    do {
        let client = StopClient()
        let output = StopSpeechOutput()
        let model = DarvisViewModel(client: client, speech: StopSpeechInput(), speechOutput: output)
        model.isConnected = true
        model.beginCall()
        model.sendRoutedCallLine("크롬에서 날씨 열어 줘")
        try await stopSettle("routed submit in flight") { client.pending != nil }
        try require(model.isBusy && model.tasks.isEmpty, "the routed line is on its way with no record yet")
        model.stopShortcut()
        let record = client.land()
        try await stopSettle("landed routed record cancelled") { client.cancelled.contains(record.id) }
        try require(!model.isBusy, "the stopped send lets go of the composer")
        client.finish(record.id, result: "날씨 페이지를 열었어요.")
        model.refresh()
        try await stopSettle("refreshed routed") { model.tasks.contains { $0.id == record.id && $0.status.isTerminal } }
        for _ in 0..<20 { await Task.yield() }
        try require(output.spoken.isEmpty, "the stopped routed line's answer is never read (\(output.spoken))")
        model.sendRoutedCallLine("크롬에서 뉴스 열어 줘")
        try await stopSettle("second routed in flight") { client.pending != nil }
        model.stopShortcut()
        let early = try unwrapOrFail(client.pending?.record, "the second record")
        model.refresh()
        try await stopSettle("listed early, cancelled") { client.cancelled.contains(early.id) }
        client.land()
        try await stopSettle("second lands") { !model.isBusy }
        client.immediate = true
        model.sendRoutedCallLine("크롬에서 메일 열어 줘")
        try await stopSettle("third routed") { client.records.count == 3 && !model.isBusy }
        try require(!client.cancelled.contains(client.records[2].id), "a line after the stop goes as usual")
    }

    for words in [true, false] {
        let client = StopClient()
        client.immediate = true
        let output = StopSpeechOutput()
        let model = DarvisViewModel(client: client, speech: StopSpeechInput(), speechOutput: output)
        model.isConnected = true
        model.beginCall()
        model.sendRoutedCallLine("안녕 오늘 기분 어때")
        try await stopSettle("routed line submitted") { client.records.count == 1 }
        let record = client.records[0]
        client.stream(record.id, result: "첫 문장이에요.")
        model.refresh()
        try await stopSettle("first sentence read") { output.spoken.contains("첫 문장이에요.") }
        try require(model.isSpeaking, "Darvis is reading")
        let hold = try unwrapOrFail(model.bargeIn(), "the cut answer is held")
        try require(!model.isSpeaking, "a voice over Darvis stops it at once")
        client.stream(record.id, result: "첫 문장이에요. 두 번째 문장이에요.")
        model.refresh()
        try await stopSettle("streamed again") { model.tasks.first { $0.id == record.id }?.result?.contains("두 번째") == true }
        for _ in 0..<20 { await Task.yield() }
        try require(output.spoken == ["첫 문장이에요."], "nothing of the cut answer is read while the voice is unsettled (\(output.spoken))")
        model.settleBargeIn(hold, words: words)
        client.finish(record.id, result: "첫 문장이에요. 두 번째 문장이에요. 마지막이에요.")
        model.refresh()
        try await stopSettle("finished") { model.tasks.first { $0.id == record.id }?.status == .completed }
        for _ in 0..<20 { await Task.yield() }
        if words {
            try require(output.spoken == ["첫 문장이에요."], "after real words nothing more of the cut answer is read (\(output.spoken))")
        } else {
            try await stopSettle("echo: the answer goes on") { output.spoken.joined(separator: " ").contains("마지막이에요.") }
            try require(output.spoken.filter { $0.contains("첫 문장") }.count == 1,
                        "echo: the answer goes on from the next sentence without repeating (\(output.spoken))")
        }
    }

    do {
        let listener = HandsFreeListener(transcriber: { StopTranscriber() }, inputAvailable: { true }, permission: { true },
                                         speechPermission: { .authorized })
        listener.engineEnabled = false
        listener.open()
        var holds = [holdID(0), holdID(1)]
        var settled: [(UUID, Bool)] = []
        listener.onBargeIn = { holds.isEmpty ? nil : holds.removeFirst() }
        listener.onBargeInSettled = { settled.append(($0, $1)) }
        listener.audioStarted(at: HandsFreeClock.now(), bargeIn: true)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("call-stop-\(UUID())/a.wav")
        listener.deliver("이전 말이에요", segment: .init(url: file, spoken: []))
        listener.deliver("음", segment: .init(url: file, spoken: []))
        try require(settled.isEmpty, "a segment that was not the barge-in settles nothing")
        listener.deliver("서울 날씨 알려줘", segment: .init(url: file, spoken: [], bargeIn: holdID(0)))
        listener.deliver("첫 문장이에요", segment: .init(url: file, spoken: ["첫 문장이에요."], bargeIn: holdID(1)))
        try require(settled.count == 2 && settled[0] == (holdID(0), true) && settled[1] == (holdID(1), false),
                    "real words settle their barge-in as words; Darvis's own sentence settles it as not (\(settled))")
        listener.close()
    }

    do {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("call-stop-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ownerID: String = try {
            let seed = CallJobRegistry()
            try seed.configurePersistence(directory: directory)
            let owner = seed.add(text: "크롬 열어줘")
            _ = seed.handoff(for: owner.id)
            seed.bind(id: owner.id, taskID: UUID(), requestID: UUID())
            return owner.id
        }()
        let model = DarvisViewModel(client: StopClient(), speech: StopSpeechInput(), speechOutput: StopSpeechOutput())
        try model.callJobs.configurePersistence(directory: directory)
        try require(model.callJobs.job(ownerID)?.interrupted == true, "the restored screen job is interrupted")
        model.stopCallJobs()
        try require(model.callJobs.job(ownerID)?.state == .cancelled && model.callJobs.job(ownerID)?.interrupted == false,
                    "⌃⌥S stops interrupted work and frees its reservation")
    }

    for approval in [false, true] {
        let client = StopClient()
        client.immediate = true
        let model = DarvisViewModel(client: client, speech: StopSpeechInput(), speechOutput: StopSpeechOutput())
        model.isConnected = true
        model.beginCall()
        let id = try unwrapOrFail(model.launchCallJob("서울 날씨 알아봐"), "the job starts")
        try await stopSettle("bound") { model.callJobs.job(id)?.taskID != nil }
        let bound = model.callJobs.job(id)!
        if approval {
            client.setStatus(bound.taskID!, .awaitingApproval)
            model.refresh()
            try await stopSettle("waits for approval") { model.callJobs.job(id)?.state == .needsApproval }
        }
        model.noteCallSteer(id, "아니 그거 말고 부산 날씨")
        for _ in 0..<40 { await Task.yield() }
        let after = model.callJobs.job(id)!
        try require(client.submits == 1 && client.followUps == 0 && after.taskID == bound.taskID
                    && after.openingID == bound.openingID && client.cancelled.isEmpty,
                    "a correction does not leave the \(approval ? "waiting" : "running") host task behind")
        try require(model.callNotice == DarvisViewModel.correctionWaitLine(id), "the call says the correction waits")
    }
    print("call stop: card, judging line, in-flight job, queued job, interrupted job, barge-in words/echo, held correction")
}

private func holdID(_ index: Int) -> UUID {
    UUID(uuidString: index == 0 ? "00000000-0000-0000-0000-0000000000a0" : "00000000-0000-0000-0000-0000000000a1")!
}

private final class StopTranscriber: HandsFreeTranscribing {
    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {}
    func cancel() {}
}

@MainActor
private func stopSettle(_ label: String, _ ready: () -> Bool) async throws {
    for _ in 0..<300 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw CheckError.failed("call stop did not settle: \(label)")
}

@MainActor
private final class StopJudge {
    var waiting: [CheckedContinuation<AddresseeVerdict, Never>] = []
    nonisolated func verdict(_ line: String) async -> AddresseeVerdict {
        await withCheckedContinuation { continuation in
            Task { @MainActor in self.waiting.append(continuation) }
        }
    }
    func answer(_ verdict: AddresseeVerdict) {
        guard !waiting.isEmpty else { return }
        waiting.removeFirst().resume(returning: verdict)
    }
}

@MainActor
private final class StopClient: DarvisClient {
    var immediate = false
    var pending: (continuation: CheckedContinuation<TaskRecord, Error>, record: TaskRecord)?
    var records: [TaskRecord] = []
    var cancelled: [UUID] = []
    var submits = 0
    var followUps = 0

    func listTasks() async throws -> [TaskRecord] { records }
    func submit(_ request: TaskRequest) async throws -> TaskRecord {
        submits += 1
        let record = TaskRecord(requestID: request.requestID, kind: .conversation, title: request.prompt, prompt: request.prompt,
                                target: "Darvis", status: .running)
        records.append(record)
        if immediate { return record }
        return try await withCheckedThrowingContinuation { pending = ($0, record) }
    }
    func followUp(_ id: UUID, text: String, requestID: UUID) async throws -> TaskRecord {
        followUps += 1
        let record = TaskRecord(requestID: requestID, kind: .conversation, title: text, prompt: text, target: "Darvis", status: .running)
        records.append(record)
        return record
    }
    func cancel(_ id: UUID) async throws -> TaskRecord {
        cancelled.append(id)
        setStatus(id, .cancelled)
        return records.first { $0.id == id }
            ?? TaskRecord(id: id, kind: .conversation, title: "", prompt: "", target: "Darvis", status: .cancelled)
    }

    @discardableResult
    func land() -> TaskRecord {
        guard let pending else { return TaskRecord(kind: .conversation, title: "", prompt: "", target: "Darvis", status: .running) }
        self.pending = nil
        pending.continuation.resume(returning: pending.record)
        return pending.record
    }
    func setStatus(_ id: UUID, _ status: TaskStatus) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].status = status
        records[index].updatedAt = Date()
    }
    func stream(_ id: UUID, result: String) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].result = result
        records[index].updatedAt = Date()
    }
    func finish(_ id: UUID, result: String) {
        stream(id, result: result)
        setStatus(id, .completed)
    }
}

@MainActor
private final class StopSpeechOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    var spoken: [String] = []
    func speak(_ text: String) -> Bool { spoken.append(text); onSpeakingChange?(true); return true }
    func enqueue(_ text: String) -> Bool { spoken.append(text); onSpeakingChange?(true); return true }
    func stop() { onSpeakingChange?(false) }
}

@MainActor
private final class StopSpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    func start() async throws { isCapturing = true }
    func stop() { isCapturing = false }
    func cancel() { isCapturing = false }
}

@MainActor
func bargeFuzzCheck(count: Int?, only seed: UInt64?) async throws {
    setbuf(stdout, nil)
    defer { TimingFaults.shared.configure(seed: nil) }
    let seeds: [UInt64] = seed.map { [$0] } ?? Array(1...UInt64(max(1, count ?? 100)))
    var failures: [String] = []
    var outcomes: [String: Int] = [:]
    for seed in seeds {
        TimingFaults.shared.configure(seed: seed)
        do {
            let outcome = try await bargeRace(seed: seed, verbose: seeds.count == 1)
            outcomes[outcome, default: 0] += 1
        } catch {
            failures.append("seed \(seed): \(error)  (rerun: darvis-selftest --barge-fuzz-seed \(seed))")
            print("FAIL seed \(seed): \(error)")
        }
        TimingFaults.shared.configure(seed: nil)
    }
    print("barge fuzz: \(seeds.count) seeds; " + outcomes.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    try require(failures.isEmpty, "every seed keeps the barge-in rules (\(failures.count) failures)")
    if seeds.count >= 20 {
        try require(outcomes.keys.contains("held, words") && outcomes.keys.contains("held, no words"),
                    "both settle outcomes were raced across seeds")
    }
    print("DARVIS_BARGE_FUZZ_OK")
}

@MainActor
private func bargeRace(seed: UInt64, verbose: Bool) async throws -> String {
    var draws = 0
    func draw(_ bound: UInt64) -> UInt64 { draws += 1; return TimingFaults.mix(seed &* 31 &+ UInt64(draws)) % bound }
    let words = draw(2) == 0
    let pinned = draw(3) != 0
    let client = StopClient()
    client.immediate = true
    let output = FuzzSpeechOutput(seed: seed, pinFirst: pinned)
    let model = DarvisViewModel(client: client, speech: StopSpeechInput(), speechOutput: output)
    model.isConnected = true
    model.beginCall()
    model.sendRoutedCallLine("안녕 오늘 기분 어때")
    try await stopSettle("routed line submitted") { client.records.count == 1 }
    let record = client.records[0]
    client.stream(record.id, result: "첫 문장이에요.")
    model.refresh()
    try await stopSettle("first sentence read") { output.spoken.contains("첫 문장이에요.") }

    var hold: UUID?
    var spokenAtBarge = 0, spokenAtSettle = 0
    var stillPlaying = false
    var log: [String] = []
    let barge = Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(Int(draw(12))))
        hold = model.bargeIn()
        spokenAtBarge = output.spoken.count
        stillPlaying = hold != nil && output.isPlaying
        log.append("barge \(hold == nil ? "(nothing playing)" : "held")")
    }
    let stream = Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(Int(draw(30))))
        client.stream(record.id, result: "첫 문장이에요. 두 번째 문장이에요.")
        model.refresh()
        log.append("stream")
    }
    let settle = Task { @MainActor in
        await barge.value
        try? await Task.sleep(for: .milliseconds(Int(draw(40))))
        spokenAtSettle = output.spoken.count
        if let hold { model.settleBargeIn(hold, words: words) }
        log.append("settle \(words ? "words" : "no words")")
    }
    let finish = Task { @MainActor in
        await stream.value
        try? await Task.sleep(for: .milliseconds(Int(draw(40))))
        client.finish(record.id, result: "첫 문장이에요. 두 번째 문장이에요. 마지막이에요.")
        model.refresh()
        log.append("finish")
    }
    _ = await (barge.value, stream.value, settle.value, finish.value)
    try await stopSettle("completed") { model.tasks.first { $0.id == record.id }?.status == .completed }
    var quiet = 0, last = -1
    for _ in 0..<200 where quiet < 8 {
        model.refresh()
        try await Task.sleep(for: .milliseconds(15))
        if !model.isSpeaking && !output.isPlaying && output.spoken.count == last { quiet += 1 } else { quiet = 0 }
        last = output.spoken.count
    }
    guard quiet >= 8 else { throw CheckError.failed("never went quiet (speaking \(model.isSpeaking), playing \(output.isPlaying); \(log))") }
    let spoken = output.spoken
    if verbose { print("  events: \(log.joined(separator: " → "))\n  spoken: \(spoken)") }

    let sentences = ["첫 문장이에요.", "두 번째 문장이에요.", "마지막이에요."]
    let all = spoken.joined(separator: " ")
    for sentence in sentences where all.components(separatedBy: sentence).count > 2 {
        throw CheckError.failed("\"\(sentence)\" was read twice (\(spoken); \(log))")
    }
    func readWhole() -> Bool {
        let positions = sentences.compactMap { all.range(of: $0)?.lowerBound }
        guard positions.count == sentences.count, positions == positions.sorted() else { return false }
        return all.replacingOccurrences(of: " ", with: "") == sentences.joined().replacingOccurrences(of: " ", with: "")
    }
    if pinned, hold == nil { throw CheckError.failed("the pinned first sentence was not playing at the barge-in (\(log))") }
    guard hold != nil else {
        guard readWhole() else { throw CheckError.failed("unheld answer not read whole (\(spoken); \(log))") }
        return "not held"
    }
    guard !stillPlaying else { throw CheckError.failed("the barge-in did not stop what was playing (\(log))") }
    guard spokenAtSettle == spokenAtBarge else {
        throw CheckError.failed("read while the hold was open (\(Array(spoken.dropFirst(spokenAtBarge))); \(log))")
    }
    if words {
        guard spoken.count == spokenAtBarge else {
            throw CheckError.failed("read after real words ended the answer (\(Array(spoken.dropFirst(spokenAtBarge))); \(log))")
        }
        return "held, words"
    }
    guard readWhole() else { throw CheckError.failed("after echo the answer was not read on whole and in order (\(spoken); \(log))") }
    return "held, no words"
}

@MainActor
private final class FuzzSpeechOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    var spoken: [String] = []
    private var playing = 0
    private var epoch = 0
    private var draws = 0
    private let seed: UInt64
    private var pinFirst: Bool
    var isPlaying: Bool { playing > 0 }
    init(seed: UInt64, pinFirst: Bool = false) { self.seed = seed; self.pinFirst = pinFirst }
    func speak(_ text: String) -> Bool { play(text) }
    func enqueue(_ text: String) -> Bool { play(text) }
    func stop() {
        epoch += 1
        let was = playing > 0
        playing = 0
        if was { onSpeakingChange?(false) }
    }
    private func play(_ text: String) -> Bool {
        spoken.append(text)
        playing += 1
        if playing == 1 { onSpeakingChange?(true) }
        if pinFirst { pinFirst = false; return true }
        draws += 1
        let length = 5 + Int(TimingFaults.mix(seed ^ 0x5350_4545_4348 &+ UInt64(draws)) % 36)
        let mine = epoch
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(length * playingWeight))
            guard let self, self.epoch == mine, self.playing > 0 else { return }
            self.playing -= 1
            if self.playing == 0 { self.onSpeakingChange?(false) }
        }
        return true
    }
    private var playingWeight: Int { max(1, playing) }
}
