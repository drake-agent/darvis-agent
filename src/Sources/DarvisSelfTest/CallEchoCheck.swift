import AVFoundation
import CoreAudio
import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callEchoUnitCheck() throws {
    func check(_ ok: Bool, _ label: String) throws { if !ok { throw CheckError.failed("call echo: \(label)") } }

    try check(!HandsFreeListener.usesAppleVoiceProcessing, "Apple voice processing must stay off")

    let reference = EchoReference(seconds: 2)
    reference.enabled = true
    let t0 = 1000.0
    var ramp = (0..<1600).map { Float($0) / 16000 }
    ramp.withUnsafeBufferPointer { reference.write($0, at: t0) }
    var out = [Float](repeating: -1, count: 160)
    out.withUnsafeMutableBufferPointer { _ = reference.read(into: $0.baseAddress!, count: 160, at: t0 + 0.05) }
    try check(abs(out[0] - ramp[800]) < 1e-6 && abs(out[159] - ramp[959]) < 1e-6, "aligned read at +50 ms")
    let tone = [Float](repeating: 0.5, count: 160)
    tone.withUnsafeBufferPointer { reference.write($0, at: t0 + 0.3) }
    out.withUnsafeMutableBufferPointer { _ = reference.read(into: $0.baseAddress!, count: 160, at: t0 + 0.2) }
    try check(out.allSatisfy { $0 == 0 }, "gap reads as silence")
    out.withUnsafeMutableBufferPointer { _ = reference.read(into: $0.baseAddress!, count: 160, at: t0 + 0.3) }
    try check(out.allSatisfy { $0 == 0.5 }, "second write")
    tone.withUnsafeBufferPointer { reference.write($0, at: t0 + 0.3) }
    out.withUnsafeMutableBufferPointer { _ = reference.read(into: $0.baseAddress!, count: 160, at: t0 + 0.3) }
    try check(out.allSatisfy { $0 == 1.0 }, "overlapping writes add")
    out.withUnsafeMutableBufferPointer { _ = reference.read(into: $0.baseAddress!, count: 160, at: t0 - 1) }
    try check(out.allSatisfy { $0 == 0 }, "before the first write is silence")
    try check(reference.active(at: t0 + 0.5), "active just after sound")
    try check(!reference.active(at: t0 + 5), "inactive long after sound")
    reference.enabled = false
    ramp.withUnsafeBufferPointer { reference.write($0, at: t0 + 10) }
    out.withUnsafeMutableBufferPointer { _ = reference.read(into: $0.baseAddress!, count: 160, at: t0 + 10) }
    try check(out.allSatisfy { $0 == 0 }, "disabled reference stays empty")
    ramp = []

    let pipeline = CallEchoPipeline(reference: EchoReference(seconds: 1))
    let chunk = [Float](repeating: 0.01, count: 250)
    chunk.withUnsafeBufferPointer { pipeline.append($0, host: 50) }
    try check(pipeline.drain()?.frameLength == 160, "one frame from 250 samples")
    chunk.withUnsafeBufferPointer { pipeline.append($0, host: 50 + 250 / 16000.0) }
    try check(pipeline.drain()?.frameLength == 320, "remainder joins the next buffer (90 + 250 → 2 frames)")
    chunk.withUnsafeBufferPointer { pipeline.append($0, host: 60) }
    try check(pipeline.drain()?.frameLength == 160, "a clock jump starts the timeline again")
    let passthrough = CallEchoPipeline(reference: EchoReference(seconds: 1))
    let noise = (0..<320).map { _ in Float.random(in: -0.1...0.1) }
    noise.withUnsafeBufferPointer { passthrough.append($0, host: 70) }
    if let frames = passthrough.drain(), let channel = frames.floatChannelData?[0] {
        try check((0..<320).allSatisfy { channel[$0] == noise[$0] }, "no reference sound: passthrough")
    } else { throw CheckError.failed("call echo: passthrough produced nothing") }
    try check(passthrough.cancelledFrames == 0, "canceller idle without reference")

    try check(EchoOutputRoute.decide(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: 0x6973_706B) == .speakers, "built-in speakers")
    try check(EchoOutputRoute.decide(transport: kAudioDeviceTransportTypeBuiltIn, dataSource: 0x6864_706E) == .headphones, "headphone jack")
    try check(EchoOutputRoute.decide(transport: kAudioDeviceTransportTypeBluetooth, dataSource: nil) == .headphones, "Bluetooth / AirPods")
    try check(EchoOutputRoute.decide(transport: kAudioDeviceTransportTypeBluetoothLE, dataSource: nil) == .headphones, "Bluetooth LE")
    try check(EchoOutputRoute.decide(transport: kAudioDeviceTransportTypeUSB, dataSource: nil) == .speakers, "USB speakers")
    try check(EchoOutputRoute.decide(transport: kAudioDeviceTransportTypeHDMI, dataSource: nil) == .speakers, "HDMI")
    try check(EchoOutputRoute.decide(transport: kAudioDeviceTransportTypeAirPlay, dataSource: nil) == .speakers, "AirPlay")
    print("CALL_ECHO_UNIT_OK")
}

@MainActor
func callEchoCheck() async throws {
    try callEchoUnitCheck()
    if let index = CommandLine.arguments.firstIndex(of: "--suppress"), CommandLine.arguments.count > index + 2,
       let a = Int(CommandLine.arguments[index + 1]), let b = Int(CommandLine.arguments[index + 2]) {
        CallEcho.echoSuppress = a; CallEcho.echoSuppressActive = b
    }
    if let index = CommandLine.arguments.firstIndex(of: "--converge"), CommandLine.arguments.count > index + 1,
       let frames = Int(CommandLine.arguments[index + 1]) {
        CallEcho.convergedVoiceFrames = frames
    }
    let sentence = "지금 장바구니에 두 개 담겨 있네요. 샌디스크가 만 구천 원 싸요. 다른 것도 비교해 드릴까요?"
    guard let pcm = await CallSpeechRenderer().render(sentence) else { throw CheckError.failed("call echo: render") }
    let source = pcm.withUnsafeBytes { bytes in (0..<(pcm.count / 2)).map { Float(Int16(littleEndian: bytes.load(fromByteOffset: $0 * 2, as: Int16.self))) / 32768 } }
    let far = (0..<Int(Double(source.count) / 1.5)).map { index -> Float in
        let position = Double(index) * 1.5, base = Int(position), fraction = Float(position - Double(base))
        return base + 1 < source.count ? source[base] * (1 - fraction) + source[base + 1] * fraction : source[base]
    }
    guard let nearPCM = await CallSpeechRenderer().render("잠깐만 그거 말고") else { throw CheckError.failed("call echo: near render") }
    let nearSource = nearPCM.withUnsafeBytes { bytes in (0..<(nearPCM.count / 2)).map { Float(Int16(littleEndian: bytes.load(fromByteOffset: $0 * 2, as: Int16.self))) / 32768 } }
    let near = stride(from: 0.0, to: Double(nearSource.count) - 1, by: 1.5).map { nearSource[Int($0)] }

    for delayMs in [20.0, 60.0, 150.0] {
        for warm in [false, true] {
            for doubleTalk in [false, true] {
                let result = simulate(far: far, near: doubleTalk ? near : [], delay: delayMs / 1000, warmup: warm ? far : [])
                print(String(format: "CALL_ECHO delay=%3.0fms warm=%@ doubleTalk=%@ ERLE=%.1fdB (2nd half %.1fdB) residual=%.1fdBFS raw=%.1fdBFS "
                             + "nearKept=%@ bargeIn=%d vadStarts speaking raw/clean=%d/%d quiet raw/clean=%d/%d",
                             delayMs, warm ? "yes" : "no ", doubleTalk ? "yes" : "no ", result.erle, result.erleSettled, result.residual, result.raw,
                             result.nearKept.map { String(format: "%.1fdB", $0) } ?? "-", result.bargeInStarts,
                             result.rawStartsSpeaking, result.cleanStartsSpeaking, result.rawStartsQuiet, result.cleanStartsQuiet))
                fflush(stdout)
                let label = "\(delayMs) ms\(warm ? " (warm)" : "")"
                if doubleTalk, result.bargeInStarts < 1 { throw CheckError.failed("call echo: a voice over Darvis was not heard at \(label)") }
                if !doubleTalk {
                    if result.erleSettled < 15 { throw CheckError.failed("call echo: ERLE \(result.erleSettled) dB at \(label)") }
                    if result.cleanStartsSpeaking > 0 { throw CheckError.failed("call echo: cleaned echo still starts the VAD at \(label)") }
                }
            }
        }
    }
    print("CALL_ECHO_OK")
}

private struct EchoSimulation {
    var erle: Double, erleSettled: Double, residual: Double, raw: Double
    var nearKept: Double?
    var rawStartsSpeaking: Int, cleanStartsSpeaking: Int, rawStartsQuiet: Int, cleanStartsQuiet: Int
    var bargeInStarts: Int
}

private func simulate(far: [Float], near: [Float], delay: Double, warmup: [Float] = []) -> EchoSimulation {
    let rate = 16_000
    let played = warmup + far
    let reference = EchoReference(seconds: 30)
    reference.enabled = true
    let pipeline = CallEchoPipeline(reference: reference)
    let start = 2000.0
    let lead = Int(1.0 * Double(rate))
    let scored = lead + warmup.count
    let total = lead + played.count + rate
    played.withUnsafeBufferPointer { reference.write($0, at: start + 1.0) }
    let d = Int(delay * Double(rate))
    let taps: [(Int, Float)] = [(0, 0.35), (Int(0.011 * Double(rate)), 0.12), (Int(0.027 * Double(rate)), -0.07), (Int(0.061 * Double(rate)), 0.04)]
    var generator = SystemRandomNumberGenerator()
    var echo = [Float](repeating: 0, count: total)
    for (offset, gain) in taps {
        for index in played.indices where lead + index + d + offset < total { echo[lead + index + d + offset] += played[index] * gain }
    }
    var nearTrack = [Float](repeating: 0, count: total)
    let nearAt = scored + far.count / 2
    for index in near.indices where nearAt + index < total { nearTrack[nearAt + index] = near[index] * 0.5 }
    let noise = Float(pow(10, -62.0 / 20) * 1.7)
    let mic = (0..<total).map { echo[$0] + nearTrack[$0] + Float.random(in: -noise...noise, using: &generator) }
    var cleaned: [Float] = []
    let chunk = 441
    var index = 0
    while index < total {
        let count = min(chunk, total - index)
        mic[index..<index + count].withUnsafeBufferPointer { pipeline.append($0, host: start + Double(index) / Double(rate)) }
        if let out = pipeline.drain() {
            cleaned.append(contentsOf: UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
        }
        index += count
    }
    func energy(_ samples: ArraySlice<Float>) -> Double { samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, samples.count)) }
    func db(_ value: Double) -> Double { 10 * log10(max(value, 1e-12)) }
    let span = scored..<min(lead + played.count, cleaned.count)
    let settled = (scored + max(rate, far.count / 2))..<min(lead + played.count, cleaned.count)
    let nearSpan = nearAt..<(nearAt + near.count)
    func farOnly(_ range: Range<Int>, _ samples: [Float]) -> [Float] { range.filter { !nearSpan.contains($0) }.map { samples[$0] } }
    let rawE = energy(farOnly(span, mic)[...]), cleanE = energy(farOnly(span, cleaned)[...])
    let rawS = energy(farOnly(settled, mic)[...]), cleanS = energy(farOnly(settled, cleaned)[...])
    var nearKept: Double?
    if !near.isEmpty {
        let burst = nearSpan.clamped(to: 0..<cleaned.count)
        nearKept = db(energy(cleaned[burst])) - db(energy(nearTrack[burst]))
    }
    func starts(_ samples: [Float], speaking: Bool) -> Int {
        var detector = VoiceActivityDetector(config: .call)
        var count = 0
        let counted = warmup.isEmpty ? 0 : scored
        for frame in stride(from: 0, to: min(samples.count, lead + played.count) - 160, by: 160) {
            let slice = samples[frame..<frame + 160]
            let level = VoiceActivityDetector.decibels(rms: (slice.reduce(0.0) { $0 + Double($1 * $1) } / 160).squareRoot())
            let floor = detector.floor
            if case .started = detector.feed(level: level, duration: 0.01, speaking: speaking && frame >= lead), frame >= counted {
                count += 1
                if ProcessInfo.processInfo.environment["DARVIS_ECHO_TRACE"] != nil {
                    print(String(format: "  start at %.2fs (speaking=%@) level=%.1fdBFS floor=%.1fdBFS", Double(frame - scored) / 16000,
                                 speaking ? "y" : "n", level, floor))
                }
            }
        }
        return count
    }
    let farOnlyMic = (0..<mic.count).map { nearSpan.contains($0) ? Float(0) : mic[$0] }
    let farOnlyClean = (0..<cleaned.count).map { nearSpan.contains($0) ? Float(0) : cleaned[$0] }
    return EchoSimulation(erle: db(rawE) - db(cleanE), erleSettled: db(rawS) - db(cleanS), residual: db(cleanS), raw: db(rawS), nearKept: nearKept,
                          rawStartsSpeaking: starts(farOnlyMic, speaking: true), cleanStartsSpeaking: starts(farOnlyClean, speaking: true),
                          rawStartsQuiet: starts(farOnlyMic, speaking: false), cleanStartsQuiet: starts(farOnlyClean, speaking: false),
                          bargeInStarts: near.isEmpty ? 0 : starts(cleaned, speaking: true))
}
