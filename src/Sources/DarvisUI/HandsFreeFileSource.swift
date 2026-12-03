#if os(macOS) || os(iOS)
import AVFoundation
import Foundation

package final class HandsFreeFileSource: @unchecked Sendable {
    package static let maxBytes: Int64 = 50 * 1024 * 1024
    package static let sampleRate = 48_000.0
    package static let leadIn = 1.5
    static let chunk = 1024

    package enum Failure: LocalizedError {
        case notRegularFile, tooLarge(Int64), unreadable(String), empty
        package var errorDescription: String? {
            switch self {
            case .notRegularFile: return "the input must be a regular file (no folder, no symbolic link)"
            case .tooLarge(let bytes): return "the input is \(bytes) bytes; at most \(HandsFreeFileSource.maxBytes)"
            case .unreadable(let why): return "the input could not be decoded: \(why)"
            case .empty: return "the input has no audio"
            }
        }
    }

    package let format: AVAudioFormat
    private let samples: [Float]
    private let leadFrames: Int
    package var duration: Double { Double(samples.count) / Self.sampleRate }

    private let queue = DispatchQueue(label: "app.darvis.handsfree-file", qos: .userInteractive)
    private let lock = NSLock()
    private var sink: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    private var timer: DispatchSourceTimer?
    private var origin: Double?
    private var sent = 0
    private var noise: UInt32 = 0x2545_F491

    package convenience init(url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw Failure.notRegularFile }
        let bytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard bytes <= Self.maxBytes else { throw Failure.tooLarge(bytes) }
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw Failure.unreadable(error.localizedDescription) }
        let input = file.processingFormat
        guard file.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(file.length)) else { throw Failure.empty }
        do { try file.read(into: buffer) } catch { throw Failure.unreadable(error.localizedDescription) }
        try self.init(buffer: buffer)
    }

    package convenience init(buffer: AVAudioPCMBuffer) throws {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { throw Failure.empty }
        let frames = Int(buffer.frameLength), count = Int(buffer.format.channelCount), stride = buffer.stride
        guard let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength), let target = mono.floatChannelData?[0] else {
            throw Failure.unreadable("mono buffer")
        }
        mono.frameLength = buffer.frameLength
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<count {
                sum += buffer.format.isInterleaved ? channels[0][frame * stride + channel] : channels[channel][frame]
            }
            target[frame] = sum / Float(count)
        }
        try self.init(samples: Self.resample(mono))
    }

    package init(samples: [Float]) throws {
        guard !samples.isEmpty else { throw Failure.empty }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 1, interleaved: false) else {
            throw Failure.unreadable("format")
        }
        self.format = format
        self.samples = samples
        leadFrames = Int(Self.leadIn * Self.sampleRate)
    }

    private static func resample(_ mono: AVAudioPCMBuffer) throws -> [Float] {
        if mono.format.sampleRate == sampleRate {
            return Array(UnsafeBufferPointer(start: mono.floatChannelData![0], count: Int(mono.frameLength)))
        }
        guard let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: mono.format, to: output) else { throw Failure.unreadable("converter") }
        let capacity = AVAudioFrameCount(Double(mono.frameLength) * sampleRate / mono.format.sampleRate) + 4096
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { throw Failure.unreadable("output buffer") }
        var given = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, outStatus in
            if given { outStatus.pointee = .endOfStream; return nil }
            given = true
            outStatus.pointee = .haveData
            return mono
        }
        guard status != .error, converted.frameLength > 0 else { throw Failure.unreadable(error?.localizedDescription ?? "conversion") }
        return Array(UnsafeBufferPointer(start: converted.floatChannelData![0], count: Int(converted.frameLength)))
    }

    package var isAttached: Bool { lock.withLock { sink != nil } }

    package var fileSpan: (start: Double, end: Double)? {
        lock.withLock { origin.map { ($0 + Self.leadIn, $0 + Self.leadIn + duration) } }
    }

    package var finishedFile: Bool { lock.withLock { sent >= leadFrames + samples.count } }

    func attach(_ receive: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) {
        lock.withLock {
            sink = receive
            if origin == nil { origin = HandsFreeClock.now() }
        }
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    package func detach() { lock.withLock { sink = nil } }

    package func finish() {
        timer?.cancel(); timer = nil
        lock.withLock { sink = nil }
    }

    private enum Step { case done, lost, deliver(AVAudioPCMBuffer, AVAudioTime, (AVAudioPCMBuffer, AVAudioTime) -> Void) }

    private func tick() {
        let now = HandsFreeClock.now()
        while true {
            let step: Step = lock.withLock {
                guard let origin else { return .done }
                guard sent + Self.chunk <= Int((now - origin) * Self.sampleRate) else { return .done }
                let start = sent
                sent += Self.chunk
                guard let sink, let buffer = makeBuffer(from: start) else { return .lost }
                let host = AVAudioTime.hostTime(forSeconds: origin + Double(start) / Self.sampleRate)
                return .deliver(buffer, AVAudioTime(hostTime: host), sink)
            }
            switch step {
            case .done: return
            case .lost: continue
            case .deliver(let buffer, let time, let sink): sink(buffer, time)
            }
        }
    }

    private func makeBuffer(from start: Int) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Self.chunk)),
              let target = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(Self.chunk)
        for index in 0..<Self.chunk {
            noise = noise &* 1_664_525 &+ 1_013_904_223
            let room = (Float(noise >> 8) / Float(1 << 24) - 0.5) * 0.0011
            let position = start + index - leadFrames
            target[index] = room + (position >= 0 && position < samples.count ? samples[position] : 0)
        }
        return buffer
    }
}
#endif
