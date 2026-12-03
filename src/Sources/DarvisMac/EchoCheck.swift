import AVFoundation
import DarvisCore
import DarvisUI
import Foundation

@MainActor
func runEchoCheck() async throws {
    if let index = CommandLine.arguments.firstIndex(of: "--echo-check"), CommandLine.arguments.count > index + 1,
       let lead = Double(CommandLine.arguments[index + 1]) {
        CallEcho.lead = lead / 1000
    }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
        print("DARVIS_ECHO_CHECK_NOT_MEASURED: microphone status \(AVCaptureDevice.authorizationStatus(for: .audio).rawValue)")
        return
    }
    let route = EchoOutputRoute.current()
    EchoReference.shared.enabled = true
    CallVoiceRouting.active = true
    defer { EchoReference.shared.enabled = false; CallVoiceRouting.active = false }

    let recorder = EchoCheckRecorder()
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else { print("DARVIS_ECHO_CHECK_NOT_MEASURED: no input format"); return }
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, when in
        let host = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : HandsFreeClock.now()
        recorder.add(buffer, host: host)
    }
    try engine.start()
    try await Task.sleep(for: .seconds(1.5))
    recorder.mark("room")

    let sentence = "지금 장바구니에 두 개 담겨 있네요. 샌디스크가 만 구천 원 싸요. 다른 것도 비교해 드릴까요?" // copy:fixture
    let renderer = CallSpeechRenderer()
    guard let pcm = await renderer.render(sentence) else { print("DARVIS_ECHO_CHECK_FAILED: render"); return }
    let player = VoiceAudioPlayer(startFrames: 0)
    recorder.mark("play")
    try player.enqueue(pcm)
    let seconds = Double(pcm.count / 2) / 24_000
    await withCheckedContinuation { continuation in player.finish { continuation.resume() } }
    try await Task.sleep(for: .seconds(0.6))
    recorder.mark("end")
    input.removeTap(onBus: 0)
    engine.stop()
    player.stop()

    let report = recorder.report()
    print(String(format: "DARVIS_ECHO_CHECK route=%@ lead=%.0fms sentence=%.1fs delay=%@ corr=%.2f", route.rawValue, CallEcho.lead * 1000, seconds,
                 report.delay.map { String(format: "%.0fms", $0 * 1000) } ?? "none", report.correlation))
    print(String(format: "DARVIS_ECHO_CHECK raw=%.1fdBFS cleaned=%.1fdBFS room=%.1fdBFS ERLE=%.1fdB (after 1 s: %.1fdB) cancelledFrames=%d",
                 report.rawLevel, report.cleanLevel, report.roomLevel, report.erle, report.erleConverged, report.cancelledFrames))
    print("DARVIS_ECHO_CHECK vad speaking: raw starts=\(report.rawStartsSpeaking) cleaned starts=\(report.cleanStartsSpeaking); "
          + "silent-margin: raw starts=\(report.rawStartsQuiet) cleaned starts=\(report.cleanStartsQuiet)")
}

final class EchoCheckRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private let pipeline = CallEchoPipeline()
    private var converter: AVAudioConverter?
    private var source: AVAudioFormat?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: CallEcho.rate, channels: 1, interleaved: false)!
    private var raw: [Float] = []
    private var rawStart = 0.0
    private var cleaned: [Float] = []
    private var marks: [String: Int] = [:]

    func add(_ buffer: AVAudioPCMBuffer, host: Double) {
        lock.withLock {
            if let out = EchoReferenceFeeder.convert(buffer, converter: &converter, source: &source, target: target) {
                if raw.isEmpty { rawStart = host }
                raw.append(contentsOf: UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
            }
            if let clean = pipeline.process(buffer, host: host) {
                cleaned.append(contentsOf: UnsafeBufferPointer(start: clean.floatChannelData![0], count: Int(clean.frameLength)))
            }
        }
    }

    func mark(_ name: String) { lock.withLock { marks[name] = raw.count } }

    struct Report {
        var delay: Double?
        var correlation: Double
        var rawLevel: Double, cleanLevel: Double, roomLevel: Double
        var erle: Double, erleConverged: Double
        var cancelledFrames: Int
        var rawStartsSpeaking: Int, cleanStartsSpeaking: Int, rawStartsQuiet: Int, cleanStartsQuiet: Int
    }

    func report() -> Report {
        lock.withLock {
            let play = marks["play"] ?? 0, end = min(marks["end"] ?? raw.count, raw.count, cleaned.count), room = marks["room"] ?? 0
            var reference = [Float](repeating: 0, count: raw.count)
            reference.withUnsafeMutableBufferPointer { EchoReference.shared.read(into: $0.baseAddress!, count: raw.count, at: rawStart) }
            let (delay, correlation) = Self.delay(mic: Array(raw[play..<end]), reference: Array(reference[play..<end]))
            func level(_ samples: ArraySlice<Float>) -> Double {
                guard !samples.isEmpty else { return -120 }
                let energy = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count)
                return 10 * log10(max(energy, 1e-12))
            }
            let rawLevel = level(raw[play..<end]), cleanLevel = level(cleaned[play..<end])
            let settled = min(end, play + Int(CallEcho.rate))
            let erleConverged = level(raw[settled..<end]) - level(cleaned[settled..<end])
            func starts(_ samples: ArraySlice<Float>, speaking: Bool) -> Int {
                var detector = VoiceActivityDetector(config: .call)
                for index in stride(from: max(0, room - Int(CallEcho.rate)), to: room, by: CallEcho.frame) {
                    _ = detector.feed(level: Self.decibels(raw[index..<min(index + CallEcho.frame, room)]), duration: 0.01, speaking: false)
                }
                var count = 0
                for index in stride(from: samples.startIndex, to: samples.endIndex - CallEcho.frame, by: CallEcho.frame) {
                    if case .started = detector.feed(level: Self.decibels(samples[index..<index + CallEcho.frame]), duration: 0.01, speaking: speaking) { count += 1 }
                }
                return count
            }
            return Report(delay: delay, correlation: correlation, rawLevel: rawLevel, cleanLevel: cleanLevel,
                          roomLevel: level(raw[max(0, room - Int(CallEcho.rate))..<room]),
                          erle: rawLevel - cleanLevel, erleConverged: erleConverged, cancelledFrames: pipeline.cancelledFrames,
                          rawStartsSpeaking: starts(raw[play..<end], speaking: true), cleanStartsSpeaking: starts(cleaned[play..<end], speaking: true),
                          rawStartsQuiet: starts(raw[play..<end], speaking: false), cleanStartsQuiet: starts(cleaned[play..<end], speaking: false))
        }
    }

    static func decibels(_ samples: ArraySlice<Float>) -> Double {
        guard !samples.isEmpty else { return -120 }
        let mean = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count)
        return VoiceActivityDetector.decibels(rms: mean.squareRoot())
    }

    static func delay(mic: [Float], reference: [Float]) -> (Double?, Double) {
        let count = min(mic.count, reference.count)
        guard count > 4000 else { return (nil, 0) }
        var best = (lag: 0, value: 0.0)
        let refEnergy = reference.prefix(count).reduce(0.0) { $0 + Double($1 * $1) }
        guard refEnergy > 0 else { return (nil, 0) }
        for lag in stride(from: -1600, through: 6400, by: 16) {
            var sum = 0.0, micEnergy = 0.0
            var index = max(0, -lag)
            while index < count && index + lag < count {
                let m = Double(mic[index + lag]), r = Double(reference[index])
                sum += m * r; micEnergy += m * m
                index += 1
            }
            let value = micEnergy > 0 ? sum / (micEnergy * refEnergy).squareRoot() : 0
            if abs(value) > abs(best.value) { best = (lag, value) }
        }
        return (Double(best.lag) / CallEcho.rate, best.value)
    }
}
