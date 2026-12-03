import AVFoundation
import DarvisUI
import Foundation

@MainActor
func handsFreeCaptureFailureCheck() async throws {
    var failures: [String] = []
    for (name, failAt) in [("open", nil), ("write after start", 2)] as [(String, Int?)] {
        let segments = FailingSegments(openFails: failAt == nil, failAt: failAt)
        let source = try HandsFreeFileSource(buffer: captureFailureTone())
        let recognizer = CountingTranscriber()
        let listener = HandsFreeListener(transcriber: { recognizer }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
        listener.fileSource = source
        listener.detectorConfig = .call
        listener.segmentOpener = segments.open
        var failed = 0, stale = 0
        listener.onTrace = { event, _ in
            if event == "capture failed" { failed += 1 }
            if event == "stale event" { stale += 1 }
        }
        listener.open()
        let begun = Date()
        while listener.running, Date().timeIntervalSince(begun) < 8 { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(300))
        let left = segments.urls.filter { FileManager.default.fileExists(atPath: $0.deletingLastPathComponent().path) }
        if !(failed == 1 && stale == 0 && listener.stateLine == "녹음 실패" && !listener.running && recognizer.calls == 0 && left.isEmpty
             && !segments.urls.isEmpty) {
            failures.append("\(name): failed \(failed), stale \(stale), line \(String(describing: listener.stateLine)), running \(listener.running), "
                            + "recognised \(recognizer.calls), opened \(segments.urls.count), folders left \(left.count)")
        }
        listener.close()
        source.finish()
    }

    let shared = EchoReference.shared.enabled
    EchoReference.shared.enabled = false
    defer { EchoReference.shared.enabled = shared }
    let whole = FailingSegments(openFails: false, failAt: nil)
    let counted = feedCaptureFailureTone(opener: whole.open)
    let writes = whole.writes
    for event in counted { if case .segment(let url, _) = event { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
    let last = FailingSegments(openFails: false, failAt: writes - 1)
    let events = feedCaptureFailureTone(opener: last.open)
    let failedCount = events.filter { if case .failed = $0 { return true } else { return false } }.count
    let segmentCount = events.filter { if case .segment = $0 { return true } else { return false } }.count
    let listener = HandsFreeListener(transcriber: { CountingTranscriber() }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
    listener.engineEnabled = false
    listener.open()
    for event in events { listener.receive(event, run: listener.engineRun) }
    let leftLast = last.urls.filter { FileManager.default.fileExists(atPath: $0.deletingLastPathComponent().path) }
    if !(writes > 2 && counted.contains { if case .segment = $0 { return true } else { return false } }
         && failedCount == 1 && segmentCount == 0 && leftLast.isEmpty && listener.stateLine == "녹음 실패") {
        failures.append("last write: writes \(writes), failed \(failedCount), segments \(segmentCount), folders left \(leftLast.count), "
                        + "line \(String(describing: listener.stateLine))")
    }
    listener.close()

    let held = HeldAnswers()
    let waiting = HandsFreeListener(transcriber: { held }, inputAvailable: { true }, permission: { true }, speechPermission: { .authorized })
    waiting.engineEnabled = false
    waiting.open()
    for _ in 0..<2 { waiting.enqueue(.init(url: try heldSegmentFile(), spoken: [])) }
    waiting.receive(.failed("disk full"), run: waiting.engineRun)
    held.answer(.failure(URLError(.notConnectedToInternet)))
    let afterFailure = waiting.stateLine
    held.answer(.success("안녕"))
    if !(afterFailure == "녹음 실패" && waiting.stateLine == "녹음 실패") {
        failures.append("queued answers after 녹음 실패: a failure -> \(String(describing: afterFailure)), then words -> \(String(describing: waiting.stateLine))")
    }
    waiting.close()
    try require(failures.isEmpty, "a segment file that cannot be made or written shows 녹음 실패: " + failures.joined(separator: "; "))
    print("PASS: capture open and write failures each send one .failed, leave no file and show 녹음 실패, engine stopped (13e)")
}

private func captureFailureTone() throws -> AVAudioPCMBuffer {
    let rate = 16_000.0, frames = Int(2.3 * rate)
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { throw CheckError.failed("tone buffer") }
    buffer.frameLength = AVAudioFrameCount(frames)
    for frame in 0..<frames {
        let time = Double(frame) / rate
        buffer.floatChannelData![0][frame] = time >= 0.3 && time < 1.3 ? Float(0.15 * sin(2 * Double.pi * 440 * time)) : 0
    }
    return buffer
}

private func feedCaptureFailureTone(opener: @escaping HandsFreeSegmentOpener) -> [HandsFreeCaptureEvent] {
    final class Seen: @unchecked Sendable { var events: [HandsFreeCaptureEvent] = [] }
    let seen = Seen()
    let capture = HandsFreeCapture(config: .call, opener: opener)
    capture.onEvent = { seen.events.append($0) }
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    var host = 9_000.0, phase: Float = 0
    for index in 0..<200 {
        let loud = index >= 40 && index < 90
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        input.frameLength = 1024
        for frame in 0..<1024 {
            phase += 2 * .pi * 300 / 48_000
            input.floatChannelData![0][frame] = loud ? 0.2 * sin(phase) : 0.0003 * sin(phase)
        }
        capture.receive(input, at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: host)))
        host += 1024 / 48_000
    }
    capture.stop()
    return seen.events
}

private final class FailingSegments: @unchecked Sendable {
    final class File: HandsFreeSegmentFile {
        let owner: FailingSegments
        init(owner: FailingSegments) { self.owner = owner }
        func write(from buffer: AVAudioPCMBuffer) throws { try owner.write() }
    }
    private let lock = NSLock()
    private let openFails: Bool
    private let failAt: Int?
    private var made: [URL] = []
    private var count = 0
    init(openFails: Bool, failAt: Int?) { self.openFails = openFails; self.failAt = failAt }
    var urls: [URL] { lock.withLock { made } }
    var writes: Int { lock.withLock { count } }
    var open: HandsFreeSegmentOpener {
        { [self] url, _ in
            try lock.withLock {
                made.append(url)
                if openFails { throw CocoaError(.fileWriteOutOfSpace) }
            }
            return File(owner: self)
        }
    }
    fileprivate func write() throws {
        try lock.withLock {
            defer { count += 1 }
            if count == failAt { throw CocoaError(.fileWriteOutOfSpace) }
        }
    }
}

@MainActor
private final class HeldAnswers: HandsFreeTranscribing {
    private var completion: ((Result<String, Error>) -> Void)?
    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) { self.completion = completion }
    func cancel() {}
    func answer(_ result: Result<String, Error>) { let done = completion; completion = nil; done?(result) }
}

private func heldSegmentFile() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-call-check-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("segment.caf")
    try Data([0]).write(to: url)
    return url
}

@MainActor
private final class CountingTranscriber: HandsFreeTranscribing {
    private(set) var calls = 0
    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {
        calls += 1
        completion(.success("들렸어요"))
    }
    func cancel() {}
}
