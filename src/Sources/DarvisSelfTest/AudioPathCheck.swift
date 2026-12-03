import AVFoundation
import Foundation
import DarvisCore
import DarvisUI

func audioPathCheck() throws {
    var random = SystemRandomNumberGenerator()
    for round in 0..<40 {
        let seconds = [0.05, 0.25, 1.0][round % 3]
        let reference = EchoReference(seconds: seconds)
        var old = OldEchoReference(seconds: seconds)
        reference.enabled = true
        var host = 100 + Double(round)
        for step in 0..<300 {
            let count = Int.random(in: 1...(step % 17 == 0 ? Int(seconds * CallEcho.rate * 1.5) : 400), using: &random)
            let samples = (0..<count).map { _ in Float.random(in: -0.01...0.01, using: &random) * (Bool.random(using: &random) ? 1 : 0.01) }
            switch Int.random(in: 0..<10, using: &random) {
            case 0: host += Double(Int.random(in: 1...8_000, using: &random)) / CallEcho.rate
            case 1: host -= Double(Int.random(in: 1...400, using: &random)) / CallEcho.rate
            case 2: host += seconds * 2
            default: break
            }
            samples.withUnsafeBufferPointer { reference.write($0, at: host); old.write(Array($0), at: host) }
            host += Double(count) / CallEcho.rate * (Bool.random(using: &random) ? 1 : 0.5)
            let at = host - Double(Int.random(in: -200...2_000, using: &random)) / CallEcho.rate
            let wanted = Int.random(in: 1...500, using: &random)
            var fresh = [Float](repeating: .nan, count: wanted)
            let freshActive = fresh.withUnsafeMutableBufferPointer { reference.read(into: $0.baseAddress!, count: wanted, at: at) }
            let (expected, expectedActive) = old.read(count: wanted, at: at)
            guard fresh == expected, freshActive == expectedActive, reference.active(at: at) == expectedActive else {
                throw CheckError.failed("audio-path: echo reference round \(round) step \(step) differs from the per-sample ring")
            }
        }
    }
    try require(true, "audio-path: echo reference runs match the per-sample ring over 40 × 300 random writes and reads")

    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    let twin = CallEchoPipeline(reference: EchoReference(seconds: 1))
    let shared = EchoReference.shared.enabled
    EchoReference.shared.enabled = false
    defer { EchoReference.shared.enabled = shared }
    let capture = HandsFreeCapture(config: .call)
    final class Seen: @unchecked Sendable { var segment: URL?; var startedAt: Int?; var index = 0 }
    let seen = Seen()
    capture.onEvent = { event in
        switch event {
        case .started: if seen.startedAt == nil { seen.startedAt = seen.index }
        case .segment(let url, _): seen.segment = url
        default: break
        }
    }
    var kept: [[Float]] = [], keptFrames = 0, expected: [Float]?
    var host = 5_000.0
    var phase: Float = 0
    for buffer in 0..<300 {
        let loud = buffer >= 120 && buffer < 170
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        input.frameLength = 1024
        for frame in 0..<1024 {
            phase += 2 * .pi * 300 / 48_000
            input.floatChannelData![0][frame] = loud ? 0.2 * sin(phase) : 0.0003 * sin(phase) + Float(frame) * 1e-8
        }
        let time = AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: host))
        let cleaned = twin.process(input, host: host)
        seen.index = buffer
        capture.receive(input, at: time)
        if let cleaned, let channel = cleaned.floatChannelData?[0] {
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(cleaned.frameLength)))
            if seen.startedAt == buffer, expected == nil {
                expected = kept.flatMap { $0 } + samples
            } else if seen.startedAt == nil {
                kept.append(samples); keptFrames += samples.count
                while keptFrames > Int(CallEcho.rate * 0.4), let first = kept.first { keptFrames -= first.count; kept.removeFirst() }
            }
        }
        host += 1024 / 48_000
    }
    capture.stop()
    guard let segment = seen.segment, let expected else { throw CheckError.failed("audio-path: the tone made no segment") }
    defer { try? FileManager.default.removeItem(at: segment.deletingLastPathComponent()) }
    let file = try AVAudioFile(forReading: segment)
    let read = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: read)
    let head = Array(UnsafeBufferPointer(start: read.floatChannelData![0], count: min(Int(read.frameLength), expected.count)))
    try require(expected.count > Int(CallEcho.rate * 0.3) && head == expected,
                "audio-path: the segment starts with the old pre-roll's buffers sample for sample (\(expected.count) samples)")
}

private struct OldEchoReference {
    var ring: [Float]
    let capacity: Int
    var end: Int64 = 0
    var lastSound: Int64 = 0

    init(seconds: Double) {
        capacity = Int(seconds * CallEcho.rate)
        ring = [Float](repeating: 0, count: capacity)
    }

    mutating func clear() {
        for index in ring.indices { ring[index] = 0 }
        end = 0; lastSound = 0
    }

    mutating func write(_ samples: [Float], at host: Double) {
        guard !samples.isEmpty else { return }
        let start = EchoReference.index(host)
        if end == 0 || start - end > Int64(capacity) || start < end - Int64(capacity) { clear(); end = start }
        if start > end {
            var index = end
            while index < start { ring[Int(index % Int64(capacity))] = 0; index += 1 }
            end = start
        }
        var sound = false
        for (offset, sample) in samples.enumerated() {
            let absolute = start + Int64(offset)
            let slot = Int(absolute % Int64(capacity))
            if absolute < end { ring[slot] += sample } else { ring[slot] = sample }
            if abs(sample) > 0.0005 { sound = true }
        }
        end = max(end, start + Int64(samples.count))
        if sound { lastSound = max(lastSound, start + Int64(samples.count)) }
    }

    func read(count: Int, at host: Double) -> ([Float], Bool) {
        let start = EchoReference.index(host)
        let oldest = end - Int64(capacity)
        let out = (0..<count).map { offset -> Float in
            let absolute = start + Int64(offset)
            return absolute < end && absolute >= oldest && absolute >= 0 ? ring[Int(absolute % Int64(capacity))] : 0
        }
        return (out, lastSound > 0 && lastSound + Int64(CallEcho.activeWindow * CallEcho.rate) + Int64(CallEcho.tail) >= start)
    }
}
