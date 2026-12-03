#if os(macOS)
import Foundation
import AVFoundation

public final class ThoughtSegmentWriter: @unchecked Sendable {
    public static let sampleRate: Double = 16_000
    public let directory: URL
    public let segmentSeconds: Double
    public let maxSeconds: Double
    public var onSegment: (@Sendable (_ finished: [String], _ seconds: Double) -> Void)?
    public var onLimit: (@Sendable () -> Void)?
    public var onFailure: (@Sendable (Error) -> Void)?

    private let lock = NSLock()
    private let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: ThoughtSegmentWriter.sampleRate, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private var file: AVAudioFile?
    private var names: [String] = []
    private var finished: [String] = []
    private var segmentFrames = 0
    private var totalFrames = 0
    private var limitReached = false
    private var closed = false
    private var failure: Error?

    public init(directory: URL, segmentSeconds: Double = 30, maxSeconds: Double = 3600) {
        self.directory = directory
        self.segmentSeconds = segmentSeconds
        self.maxSeconds = maxSeconds
    }

    public var seconds: Double { lock.withLock { Double(totalFrames) / Self.sampleRate } }

    public func append(_ buffer: AVAudioPCMBuffer) {
        var notifySegment: ([String], Double)?
        var notifyLimit = false
        var notifyFailure: Error?
        lock.lock()
        defer {
            lock.unlock()
            if let notifySegment { onSegment?(notifySegment.0, notifySegment.1) }
            if notifyLimit { onLimit?() }
            if let notifyFailure { onFailure?(notifyFailure) }
        }
        guard !closed, !limitReached, failure == nil, buffer.frameLength > 0 else { return }
        do {
            guard let converted = try convert(buffer) else { return }
            let room = Int(maxSeconds * Self.sampleRate) - totalFrames
            if Int(converted.frameLength) > room { converted.frameLength = AVAudioFrameCount(max(0, room)) }
            if file == nil { try openNext() }
            try file?.write(from: converted)
            segmentFrames += Int(converted.frameLength)
            totalFrames += Int(converted.frameLength)
            if Double(totalFrames) >= maxSeconds * Self.sampleRate {
                limitReached = true
                closeCurrent()
                notifySegment = (finished, Double(totalFrames) / Self.sampleRate)
                notifyLimit = true
            } else if Double(segmentFrames) >= segmentSeconds * Self.sampleRate {
                closeCurrent()
                notifySegment = (finished, Double(totalFrames) / Self.sampleRate)
            }
        } catch {
            failure = error
            closeCurrent()
            notifySegment = (finished, Double(totalFrames) / Self.sampleRate)
            notifyFailure = error
        }
    }

    public func finish() -> (segments: [String], seconds: Double, error: Error?) {
        lock.withLock {
            drain()
            closeCurrent()
            closed = true
            return (finished, Double(totalFrames) / Self.sampleRate, failure)
        }
    }

    private func drain() {
        guard let converter, file != nil, !limitReached, failure == nil,
              let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 4_096) else { return }
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in state.pointee = .endOfStream; return nil }
        guard status != .error, out.frameLength > 0, let file else { return }
        do { try file.write(from: out) } catch { failure = error; return }
        segmentFrames += Int(out.frameLength)
        totalFrames += Int(out.frameLength)
    }

    private func openNext() throws {
        let name = String(format: "segment-%03d.caf", names.count)
        names.append(name)
        segmentFrames = 0
        file = try AVAudioFile(forWriting: directory.appendingPathComponent(name), settings: output.settings,
                               commonFormat: .pcmFormatInt16, interleaved: true)
    }

    private func closeCurrent() {
        guard file != nil, let name = names.last else { return }
        file = nil
        if !finished.contains(name) { finished.append(name) }
    }

    private func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer? {
        if converter == nil || converterInput != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: output)
            converter?.downmix = true
            converterInput = buffer.format
        }
        guard let converter else { throw ThoughtAudioError.format }
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { throw ThoughtAudioError.format }
        var given = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in
            if given { state.pointee = .noDataNow; return nil }
            given = true
            state.pointee = .haveData
            return buffer
        }
        if status == .error { throw error ?? ThoughtAudioError.format }
        return out.frameLength > 0 ? out : nil
    }
}

public enum ThoughtAudioError: LocalizedError {
    case format
    public var errorDescription: String? { "녹음 형식을 바꾸지 못했어요." }
}

public enum ThoughtAudio {
    public static func duration(_ url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        return Double(file.length) / file.fileFormat.sampleRate
    }

    public static func isSilent(_ url: URL, threshold: Float = 0.003) -> Bool {
        guard let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384) else { return false }
        while (try? file.read(into: buffer)) != nil, buffer.frameLength > 0 {
            guard let channels = buffer.floatChannelData else { return false }
            for channel in 0..<Int(buffer.format.channelCount) {
                for index in 0..<Int(buffer.frameLength) where abs(channels[channel][index]) > threshold { return false }
            }
        }
        return true
    }
}
#endif
