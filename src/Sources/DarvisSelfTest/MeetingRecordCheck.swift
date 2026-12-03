#if os(macOS)
import AVFoundation
import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor func meetingRecordCheck() async throws {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-meeting-check-\(UUID())", isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: scratch)
        HostThoughts.bind(base: nil)
        DarvisProfile.setGuestForTesting(nil)
    }
    DarvisProfile.setGuestForTesting(false)
    let store = ThoughtStore(root: scratch.appendingPathComponent("thoughts", isDirectory: true))
    try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)

    do {
        let folder = scratch.appendingPathComponent("mix-both", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let samples = try mixTones(folder: folder, micSeconds: 5, systemSeconds: 5, systemStart: 0)
        try require(abs(Double(samples.count) / 16_000 - 5) <= 0.1, "1. both sources: 5.0 s ± 0.1 s of 16 kHz mono (\(Double(samples.count) / 16_000) s)")
        let first = Array(samples.prefix(16_000 * 4))
        let tone440 = goertzel(first, 440), tone660 = goertzel(first, 660), off = goertzel(first, 1_000)
        try require(tone440 > off * 20 && tone660 > off * 20, "1. both tones are in the first piece (440: \(tone440), 660: \(tone660), 1 kHz: \(off))")
    }

    do {
        let folder = scratch.appendingPathComponent("mix-one-stops", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let samples = try mixTones(folder: folder, micSeconds: 5, systemSeconds: 2, systemStart: 0)
        try require(abs(Double(samples.count) / 16_000 - 5) <= 0.1, "2. one source stops: still 5.0 s ± 0.1 s (\(Double(samples.count) / 16_000) s)")
        var quiet = 0
        for window in stride(from: 1_600, to: samples.count - 1_600, by: 1_600) {
            let slice = samples[window..<(window + 1_600)]
            let rms = (slice.reduce(0) { $0 + $1 * $1 } / Float(slice.count)).squareRoot()
            if rms < 0.02 { quiet += 1 }
        }
        try require(quiet == 0, "2. no gap: every 100 ms window carries the mic (\(quiet) quiet windows)")
        let tail = Array(samples[Int(2.2 * 16_000)..<min(samples.count, Int(4.9 * 16_000))])
        let tail440 = goertzel(tail, 440), tail660 = goertzel(tail, 660)
        try require(tail660 < tail440 * 0.01, "2. the last 3 s carry only 440 Hz (440: \(tail440), 660: \(tail660))")
    }

    do {
        try require(MeetingMixer.mix(1, 1) == 1 && MeetingMixer.mix(-1, -1) == -1 && MeetingMixer.mix(0.25, 0.5) == 0.75,
                    "3. the sum is clamped to ±1.0")
        let folder = scratch.appendingPathComponent("mix-clamp", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clock = MeetingTestClock()
        let writer = ThoughtSegmentWriter(directory: folder, segmentSeconds: 30, maxSeconds: 60)
        let mixer = MeetingMixer(writer: writer, clock: clock.now)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        for _ in 0..<20 {
            for source in MeetingSource.allCases { mixer.append(constant(format, value: 1.0, frames: 4_800), from: source) }
            clock.advance(0.1)
        }
        _ = mixer.finish()
        let samples = try readSamples(folder)
        let middle = samples[1_600..<(samples.count - 1_600)]
        try require((middle.min() ?? -1) > 0.9 && (samples.max() ?? 2) <= 1.0,
                    "3. full scale + full scale stays at +1.0, never wraps (min \(middle.min() ?? 0), max \(samples.max() ?? 0))")
    }

    do {
        var meeting = try MeetingStart.create(store: store, consent: true, engine: ThoughtEngine.mac)
        try require(meeting.isMeeting && meeting.engine == ThoughtEngine.mac && meeting.status == .recording, "4. a meeting record starts recording, kind meeting")
        meeting.duration = 12
        try store.save(meeting)
        let loaded = try unwrapOrFail(store.load(meeting.id), "4. the meeting reloads")
        try require(loaded.isMeeting && loaded.duration == 12, "4. a saved meeting loads with isMeeting")
        try require(store.all().contains { $0.id == meeting.id && $0.isMeeting }, "4. the meeting is in all()")
        let recovered = store.recoverInterrupted()
        try require(recovered.contains { $0.id == meeting.id && $0.status == .interrupted && $0.isMeeting && $0.engine == ThoughtEngine.mac },
                    "4. left recording, it becomes interrupted and stays a meeting with its engine")
        var trashed: [URL] = []
        try store.trash(meeting.id) { trashed.append($0) }
        try require(trashed == [store.folder(meeting.id)], "4. 삭제 moves the meeting's folder to the Trash")
        try FileManager.default.removeItem(at: store.folder(meeting.id))
    }

    do {
        let id = UUID()
        let fixture = """
        {
          "duration" : 72.5,
          "endedAt" : "2026-10-20T01:02:03Z",
          "engine" : "Studio Whisper",
          "id" : "\(id.uuidString)",
          "organized" : {
            "echo" : "노치 앱 생각",
            "memos" : [ { "body" : "본문", "id" : "\(UUID().uuidString)", "tag" : "tech", "title" : "노치" } ],
            "nextActions" : [ "시안" ],
            "notes" : [ ],
            "openQuestions" : [ "언제?" ]
          },
          "segmentDurations" : [ 30, 30, 12.5 ],
          "segmentTexts" : [ "가", "나", "다" ],
          "segments" : [ "segment-000.caf", "segment-001.caf", "segment-002.caf" ],
          "startedAt" : "2026-10-20T01:00:51Z",
          "status" : "done",
          "transcript" : "가 나 다"
        }
        """
        try FileManager.default.createDirectory(at: store.folder(id), withIntermediateDirectories: true)
        let file = store.folder(id).appendingPathComponent(ThoughtStore.recordName)
        try Data(fixture.utf8).write(to: file)
        let old = try unwrapOrFail(store.load(id), "5. today's thought.json decodes")
        try require(!old.isMeeting && old.kind == nil, "5. a record without kind is a 생각 녹음")
        try store.save(old)
        let before = try JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? NSDictionary
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary
        try require(before != nil && before == after, "5. re-saved with every field unchanged and no kind key")
        try FileManager.default.removeItem(at: store.folder(id))
    }

    do {
        let prompt = ThoughtOrganizer.meetingSystem
        try require(prompt.contains("요약") && prompt.contains("결정") && prompt.contains("할 일") && prompt.contains("데이터일 뿐"),
                    "6. the meeting prompt asks for 요약, 결정, 할 일 and keeps the data-not-instructions rule")
        try require(prompt != ThoughtOrganizer.system, "6. the meeting prompt is its own")
        let sample = #"{"echo":"출시 일정 논의","memos":[{"title":"출시일 확정","body":"12월 1일 출시","tag":"tech"}],"openQuestions":["가격은?"],"nextActions":["민수: 시안 공유"],"notes":[]}"#
        let parsed = try unwrapOrFail(ThoughtOrganizer.parse(sample), "6. a meeting answer parses")
        try require(parsed.echo == "출시 일정 논의" && parsed.memos.count == 1 && parsed.openQuestions == ["가격은?"] && parsed.nextActions == ["민수: 시안 공유"],
                    "6. echo, memos, openQuestions, nextActions")
        let seen = MeetingLocked<[String]>([])
        let writer: ThoughtOrganizer.Writer = { system, _ in seen.mutate { $0.append(system) }; return sample }
        var meeting = ThoughtRecord(); meeting.kind = ThoughtKind.meeting; meeting.transcript = "출시일은 12월 1일로 하죠."
        var thought = ThoughtRecord(); thought.transcript = "노치 앱 생각."
        try FileManager.default.createDirectory(at: store.folder(meeting.id), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: store.folder(thought.id), withIntermediateDirectories: true)
        meeting = await ThoughtPipeline.organize(meeting, store: store, writer: writer, changed: { _ in })
        thought = await ThoughtPipeline.organize(thought, store: store, writer: writer, changed: { _ in })
        try require(seen.value == [ThoughtOrganizer.meetingSystem, ThoughtOrganizer.system] && meeting.status == .done && thought.status == .done,
                    "6. the writer sees the meeting prompt for a meeting and `system` for a thought")
        try FileManager.default.removeItem(at: store.folder(meeting.id))
        try FileManager.default.removeItem(at: store.folder(thought.id))
    }

    do {
        let before = try FileManager.default.contentsOfDirectory(atPath: store.root.path).sorted()
        var refused = false
        do { _ = try MeetingStart.create(store: store, consent: false, engine: ThoughtEngine.whisper) } catch MeetingStartError.noConsent { refused = true }
        let after = try FileManager.default.contentsOfDirectory(atPath: store.root.path).sorted()
        try require(refused && before == after, "7. without consent the start is refused and no record folder is made")
    }

    do {
        let macCalls = MeetingLocked(0), studioCalls = MeetingLocked(0)
        let engines: [String: ThoughtPipeline.Transcribe] = [
            ThoughtEngine.mac: { _ in macCalls.mutate { $0 += 1 }; return ThoughtPieceText(text: "맥에서 받아씀") },
            ThoughtEngine.whisper: { _ in studioCalls.mutate { $0 += 1 }; return ThoughtPieceText(text: "원격 컴퓨터에서 받아씀") }
        ]
        let writer: ThoughtOrganizer.Writer = { _, _ in #"{"echo":"요약","memos":[],"openQuestions":[],"nextActions":[],"notes":[]}"# }
        var pinned = try MeetingStart.create(store: store, consent: true, engine: ThoughtEngine.mac)
        try writeMeetingTone(store.folder(pinned.id).appendingPathComponent("segment-000.caf"))
        pinned.status = .transcribing
        try store.save(pinned)
        pinned = await ThoughtPipeline.run(pinned, store: store, current: ThoughtEngine.whisper, engines: engines,
                                           isSilent: { _ in false }, writer: writer, changed: { _ in })
        try require(macCalls.value == 1 && studioCalls.value == 0 && pinned.engine == ThoughtEngine.mac && pinned.status == .done,
                    "8. a meeting pinned to 이 Mac is written down on this Mac while the setting says Studio (mac \(macCalls.value), studio \(studioCalls.value))")
        var gone = try MeetingStart.create(store: store, consent: true, engine: ThoughtEngine.whisper)
        try writeMeetingTone(store.folder(gone.id).appendingPathComponent("segment-000.caf"))
        gone.status = .transcribing
        try store.save(gone)
        gone = await ThoughtPipeline.run(gone, store: store, current: ThoughtEngine.mac, engines: [ThoughtEngine.mac: engines[ThoughtEngine.mac]!],
                                         isSilent: { _ in false }, writer: writer, changed: { _ in })
        try require(gone.status == .transcribeFailed && gone.error?.contains(ThoughtEngine.title(ThoughtEngine.whisper)) == true && macCalls.value == 1 && studioCalls.value == 0,
                    "8. an unavailable pinned engine: transcribeFailed naming it, nothing sent to the other engine (\(gone.error ?? "-"))")
        var thought = try store.create()
        try writeMeetingTone(store.folder(thought.id).appendingPathComponent("segment-000.caf"))
        thought.engine = ThoughtEngine.mac
        thought.status = .transcribing
        try store.save(thought)
        thought = await ThoughtPipeline.run(thought, store: store, current: ThoughtEngine.whisper, engines: engines,
                                            isSilent: { _ in false }, writer: writer, changed: { _ in })
        try require(studioCalls.value == 1 && thought.engine == ThoughtEngine.whisper, "8. 생각 녹음 keeps today's rule: the current setting")
        for id in [pinned.id, gone.id, thought.id] { try FileManager.default.removeItem(at: store.folder(id)) }
    }

    do {
        let base = scratch.appendingPathComponent("Darvis", isDirectory: true)
        let phoneStore = ThoughtStore(base: base)
        try FileManager.default.createDirectory(at: phoneStore.root, withIntermediateDirectories: true)
        var thought = try phoneStore.create(startedAt: Date().addingTimeInterval(-60))
        thought.status = .done; thought.transcript = "생각"
        try phoneStore.save(thought)
        var meeting = try MeetingStart.create(store: phoneStore, consent: true, engine: ThoughtEngine.whisper)
        meeting.status = .done; meeting.transcript = "회의"
        try phoneStore.save(meeting)
        HostThoughts.bind(base: base)
        let host = HostClient(store: try TaskStore(directory: scratch.appendingPathComponent("tasks", isDirectory: true)), codexExecutable: nil, allowedProjects: [], approvalDirectory: scratch.appendingPathComponent("tasks", isDirectory: true))
        let listReply = try JSONDecoder().decode(HostReply.self, from: try await HostRPC.handle(try JSONEncoder().encode(HostCall.thoughtList(offset: 0)), client: host))
        guard case .thoughts(let page, _) = listReply else { throw CheckError.failed("9. the list answers with thoughts (\(listReply))") }
        try require(page.map(\.id) == [thought.id], "9. the phone list holds only the thought")
        let readReply = try JSONDecoder().decode(HostReply.self, from: try await HostRPC.handle(
            try JSONEncoder().encode(HostCall.thoughtRead(id: meeting.id, name: ThoughtStore.recordName, offset: 0)), client: host))
        guard case .failure = readReply else { throw CheckError.failed("9. a read of the meeting is refused (\(readReply))") }
        print("PASS: 9. a read of the meeting's id is refused")
    }
    do {
        try require(MicrophoneArbiter.isRecording(["meeting"]) && MicrophoneArbiter.isRecording(["thought"]) && !MicrophoneArbiter.isRecording(["talk"]),
                    "10. the hands-free listener pauses for a meeting claim as for a thought")
        try require(!Set(["meeting"]).isDisjoint(with: XAIRealtimeSession.competingOwners), "10. the realtime call stops uploading while a meeting holds the mic")
    }
    print("DARVIS_MEETING_RECORD_OK")
}

@MainActor func meetingLiveTranscribeCheck() async throws {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-meeting-live-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let micClip = scratch.appendingPathComponent("mic.aiff"), systemClip = scratch.appendingPathComponent("system.aiff")
    try runTool("/usr/bin/say", ["-v", "Yuna", "-o", micClip.path, "회의 녹음 시험 사과"])
    try runTool("/usr/bin/say", ["-v", "Yuna", "-o", systemClip.path, "시스템 소리 시험 바나나"])
    let store = ThoughtStore(root: scratch.appendingPathComponent("thoughts", isDirectory: true))
    try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
    var record = try MeetingStart.create(store: store, consent: true, engine: ThoughtEngine.whisper)
    let writer = ThoughtSegmentWriter(directory: store.folder(record.id), segmentSeconds: 30, maxSeconds: 7_200)
    let clock = MeetingTestClock()
    let mixer = MeetingMixer(writer: writer, clock: clock.now)
    let mic = try slices(micClip), system = try slices(systemClip)
    let silence = AVAudioPCMBuffer(pcmFormat: mic.first!.format, frameCapacity: mic.first!.frameCapacity)!
    silence.frameLength = mic.first!.frameLength
    let total = max(mic.count, system.count + 10) + 10
    for step in 0..<total {
        mixer.append(step < mic.count ? mic[step] : silence, from: .mic)
        if step >= 10, step - 10 < system.count { mixer.append(system[step - 10], from: .system) }
        clock.advance(0.1)
        mixer.tick()
    }
    let result = mixer.finish()
    record.segments = result.segments
    record.segmentTexts = result.segments.map { _ in nil }
    record.duration = result.seconds
    record.status = .transcribing
    try store.save(record)
    record = await ThoughtPipeline.run(record, store: store, current: ThoughtEngine.mac,
                                       engines: [ThoughtEngine.whisper: { url in try await RemoteSegmentTranscriber.transcribe(url) }],
                                       isSilent: { ThoughtAudio.isSilent($0) }, writer: { _, _ in #"{"echo":"-"}"# }, changed: { _ in })
    let transcript = record.transcript ?? ""
    print("MEETING-LIVE-TRANSCRIBE seconds: \(String(format: "%.2f", result.seconds)), pieces: \(result.segments.count), engine: \(record.engine ?? "-")")
    print("MEETING-LIVE-TRANSCRIBE transcript: \(transcript)")
    try require(record.engine == ThoughtEngine.whisper, "the pinned Studio Whisper wrote it down (\(record.error ?? record.status.rawValue))")
    try require(transcript.contains("사과"), "the mic phrase is heard (사과)")
    try require(transcript.contains("바나나"), "the system phrase is heard (바나나)")
    print("DARVIS_MEETING_LIVE_TRANSCRIBE_OK")
}

private final class MeetingTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval = 0
    var now: @Sendable () -> TimeInterval { { [self] in lock.withLock { value } } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

private final class MeetingLocked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}

private func mixTones(folder: URL, micSeconds: Double, systemSeconds: Double, systemStart: Double) throws -> [Float] {
    let clock = MeetingTestClock()
    let writer = ThoughtSegmentWriter(directory: folder, segmentSeconds: 30, maxSeconds: 60)
    let mixer = MeetingMixer(writer: writer, clock: clock.now)
    let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    let mono = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let steps = Int((max(micSeconds, systemStart + systemSeconds) * 10).rounded())
    for step in 0..<steps {
        let time = Double(step) / 10
        if time < micSeconds { mixer.append(tone(stereo, pitch: 440, from: time), from: .mic) }
        if time >= systemStart, time < systemStart + systemSeconds { mixer.append(tone(mono, pitch: 660, from: time - systemStart), from: .system) }
        clock.advance(0.1)
        mixer.tick()
    }
    let result = mixer.finish()
    try require(result.error == nil, "the mix wrote without error")
    return try readSamples(folder)
}

private func tone(_ format: AVAudioFormat, pitch: Double, from start: Double) -> AVAudioPCMBuffer {
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
    buffer.frameLength = 4_800
    for channel in 0..<Int(format.channelCount) {
        for frame in 0..<4_800 {
            buffer.floatChannelData![channel][frame] = Float(0.3 * sin(2 * .pi * pitch * (start + Double(frame) / 48_000)))
        }
    }
    return buffer
}

private func constant(_ format: AVAudioFormat, value: Float, frames: Int) -> AVAudioPCMBuffer {
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for channel in 0..<Int(format.channelCount) { for frame in 0..<frames { buffer.floatChannelData![channel][frame] = value } }
    return buffer
}

private func readSamples(_ folder: URL) throws -> [Float] {
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("segment-") }.sorted()
    var samples: [Float] = []
    for name in names {
        let file = try AVAudioFile(forReading: folder.appendingPathComponent(name))
        try require(file.fileFormat.sampleRate == 16_000 && file.fileFormat.channelCount == 1, "\(name) is 16 kHz mono")
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        samples += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
    }
    return samples
}

private func goertzel(_ samples: [Float], _ frequency: Double, rate: Double = 16_000) -> Double {
    let coefficient = 2 * cos(2 * .pi * frequency / rate)
    var previous = 0.0, earlier = 0.0
    for sample in samples {
        let current = Double(sample) + coefficient * previous - earlier
        earlier = previous; previous = current
    }
    return (previous * previous + earlier * earlier - coefficient * previous * earlier) / Double(max(1, samples.count))
}

private func writeMeetingTone(_ url: URL) throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
    buffer.frameLength = 16_000
    for frame in 0..<16_000 { buffer.int16ChannelData![0][frame] = Int16(8_000 * sin(2 * .pi * 330 * Double(frame) / 16_000)) }
    try file.write(from: buffer)
}

private func slices(_ url: URL) throws -> [AVAudioPCMBuffer] {
    let file = try AVAudioFile(forReading: url)
    let size = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
    var result: [AVAudioPCMBuffer] = []
    while file.framePosition < file.length {
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: size)!
        try file.read(into: buffer, frameCount: size)
        guard buffer.frameLength > 0 else { break }
        result.append(buffer)
    }
    return result
}

private func runTool(_ tool: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CheckError.failed("\(tool) exited \(process.terminationStatus)") }
}

#endif
