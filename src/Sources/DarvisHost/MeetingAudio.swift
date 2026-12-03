import Foundation
import DarvisCore

public enum MeetingStart {
    public static let maxSeconds: Double = 7_200

    public static func create(store: ThoughtStore, consent: Bool, engine: String, startedAt: Date = Date()) throws -> ThoughtRecord {
        guard consent else { throw MeetingStartError.noConsent }
        return try store.create(startedAt: startedAt, kind: ThoughtKind.meeting, engine: engine)
    }
}

public enum MeetingStartError: LocalizedError, Equatable {
    case noConsent
    public var errorDescription: String? { "회의 녹음 확인 필요" }
}

public enum MeetingSource: String, CaseIterable, Sendable {
    case mic, system
}

#if os(macOS)
import AVFoundation
import CoreMedia
import ScreenCaptureKit

public final class MeetingMixer: @unchecked Sendable {
    public typealias Clock = @Sendable () -> TimeInterval
    public static let stallSeconds: Double = 0.5
    public static let monotonic: Clock = { ProcessInfo.processInfo.systemUptime }

    private struct Lane {
        var converter: AVAudioConverter?
        var input: AVAudioFormat?
        var queue: [Float] = []
        var last: TimeInterval?
    }

    private let writer: ThoughtSegmentWriter
    private let clock: Clock
    private let start: TimeInterval
    private let lock = NSLock()
    private let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: ThoughtSegmentWriter.sampleRate, channels: 1,
                                       interleaved: false)!
    private var lanes: [MeetingSource: Lane] = [.mic: Lane(), .system: Lane()]
    private var mixed = 0
    private var closed = false

    public init(writer: ThoughtSegmentWriter, clock: @escaping Clock = MeetingMixer.monotonic) {
        self.writer = writer
        self.clock = clock
        start = clock()
    }

    public static func mix(_ first: Float, _ second: Float) -> Float { max(-1, min(1, first + second)) }

    public func append(_ buffer: AVAudioPCMBuffer, from source: MeetingSource) {
        lock.withLock {
            guard !closed, buffer.frameLength > 0, let samples = convert(buffer, lane: source) else { return }
            let now = clock()
            lanes[source]?.queue += samples
            lanes[source]?.last = now
            pump(now: now)
        }
    }

    public func tick() { lock.withLock { if !closed { pump(now: clock()) } } }

    public func finish() -> (segments: [String], seconds: Double, error: Error?) {
        lock.withLock {
            guard !closed else { return }
            for source in MeetingSource.allCases {
                let held = drain(source)
                lanes[source]?.queue += held
            }
            emit(MeetingSource.allCases.map { lanes[$0]?.queue.count ?? 0 }.max() ?? 0)
            closed = true
        }
        return writer.finish()
    }

    private func pump(now: TimeInterval) {
        let rate = ThoughtSegmentWriter.sampleRate
        let live = MeetingSource.allCases.filter { now - (lanes[$0]?.last ?? start) <= Self.stallSeconds }
        let target: Int
        if live.isEmpty {
            target = Int(((now - start - Self.stallSeconds) * rate).rounded(.down))
        } else {
            target = live.map { mixed + (lanes[$0]?.queue.count ?? 0) }.min() ?? mixed
        }
        if target > mixed { emit(target - mixed) }
    }

    private func emit(_ count: Int) {
        var left = count
        while left > 0 {
            let part = min(left, Self.slice)
            emitSlice(part)
            left -= part
        }
    }

    static let slice = 1_024

    private func emitSlice(_ count: Int) {
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(count)),
              let out = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        for index in 0..<count { out[index] = 0 }
        for source in MeetingSource.allCases {
            guard let queue = lanes[source]?.queue, !queue.isEmpty else { continue }
            let taken = min(count, queue.count)
            queue.withUnsafeBufferPointer { samples in
                for index in 0..<taken { out[index] = Self.mix(out[index], samples[index]) }
            }
            lanes[source]?.queue.removeFirst(taken)
        }
        mixed += count
        writer.append(buffer)
    }

    private func convert(_ buffer: AVAudioPCMBuffer, lane source: MeetingSource) -> [Float]? {
        if lanes[source]?.converter == nil || lanes[source]?.input != buffer.format {
            let converter = AVAudioConverter(from: buffer.format, to: output)
            converter?.downmix = true
            lanes[source]?.converter = converter
            lanes[source]?.input = buffer.format
        }
        guard let converter = lanes[source]?.converter else { return nil }
        let ratio = output.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in
            if given { state.pointee = .noDataNow; return nil }
            given = true
            state.pointee = .haveData
            return buffer
        }
        guard status != .error, let data = out.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
    }

    private func drain(_ source: MeetingSource) -> [Float] {
        guard let converter = lanes[source]?.converter,
              let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 4_096) else { return [] }
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in state.pointee = .endOfStream; return nil }
        guard status != .error, let data = out.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
    }
}

public final class SystemAudioSource: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    public var onStop: (@Sendable (Error) -> Void)?

    private let queue = DispatchQueue(label: "app.darvis.meeting-audio")
    private let lock = NSLock()
    private var stream: SCStream?

    public static var permitted: Bool { CGPreflightScreenCaptureAccess() }

    public func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
            throw MeetingAudioError.noDisplay
        }
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        lock.withLock { self.stream = stream }
    }

    public func stop() async {
        guard let stream = lock.withLock({ () -> SCStream? in defer { self.stream = nil }; return self.stream }) else { return }
        try? await stream.stopCapture()
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, let buffer = Self.pcm(sampleBuffer) else { return }
        onBuffer?(buffer)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let current = lock.withLock { () -> Bool in
            guard self.stream === stream else { return false }
            self.stream = nil
            return true
        }
        if current { onStop?(error) }
    }

    static func pcm(_ sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = sampleBuffer.formatDescription,
              var stream = description.audioStreamBasicDescription,
              let format = AVAudioFormat(streamDescription: &stream) else { return nil }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                                  into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}

public enum MeetingAudioError: LocalizedError {
    case noDisplay
    public var errorDescription: String? { "녹음할 화면 없음" }
}
#endif
