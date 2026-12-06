#if os(macOS)
import AVFoundation
import Foundation
import os

final class XAIRealtimeMic: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let source: HandsFreeFileSource?
    struct Chunk: Sendable { let pcm: Data; let epoch: Int }
    private let output: (Chunk) -> Void
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private var pending = Data()
    private var hasTap = false
    private var _muted = false
    private var _epoch = 0
    var muted: Bool {
        get { lock.withLock { _muted } }
        set { lock.withLock { if newValue, !_muted { _epoch += 1 }; _muted = newValue; if newValue { pending.removeAll() } } }
    }
    var epoch: Int { lock.withLock { _epoch } }
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(XAIRealtimeAPI.sampleRate), channels: 1, interleaved: true)!
    private static let chunkBytes = XAIRealtimeAPI.sampleRate / 10 * 2

    init(source: HandsFreeFileSource?, output: @escaping (Chunk) -> Void) {
        self.source = source
        self.output = output
    }

    func start() throws {
        if let source {
            source.attach { [weak self] buffer, _ in self?.receive(buffer) }
            return
        }
        guard AVCaptureDevice.default(for: .audio) != nil else { throw HandsFreeFailure.microphone }
        let input = engine.inputNode
        try? input.setVoiceProcessingEnabled(true)
        let format = input.outputFormat(forBus: 0)
        let hardware = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, hardware.sampleRate > 0, hardware.channelCount > 0 else {
            try? input.setVoiceProcessingEnabled(false)
            throw HandsFreeFailure.microphone
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in self?.receive(buffer) }
        hasTap = true
        engine.prepare()
        do { try engine.start() } catch { stop(); throw error }
    }

    var engineObject: AVAudioEngine? { source == nil ? engine : nil }
    var isRunning: Bool { source.map { $0.isAttached } ?? engine.isRunning }

    func stop() {
        if let source { source.detach() }
        if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
        engine.stop()
        if source == nil, engine.inputNode.isVoiceProcessingEnabled { try? engine.inputNode.setVoiceProcessingEnabled(false) }
        lock.withLock { pending.removeAll() }
    }

    private func receive(_ raw: AVAudioPCMBuffer) {
        guard let mono = HandsFreeAudio.mono(raw) else { return }
        MicLevel.shared.feed(mono)
        let (chunks, epoch): ([Data], Int) = lock.withLock {
            if converterInput != mono.format {
                converter = AVAudioConverter(from: mono.format, to: target)
                converterInput = mono.format
            }
            guard !_muted, let converter else { return ([], _epoch) }
            let capacity = AVAudioFrameCount(Double(mono.frameLength) * target.sampleRate / mono.format.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return ([], _epoch) }
            var given = false
            var error: NSError?
            _ = converter.convert(to: out, error: &error) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true
                status.pointee = .haveData
                return mono
            }
            guard out.frameLength > 0, let samples = out.int16ChannelData?[0] else { return ([], _epoch) }
            pending.append(Data(bytes: samples, count: Int(out.frameLength) * 2))
            var ready: [Data] = []
            while pending.count >= Self.chunkBytes {
                ready.append(pending.prefix(Self.chunkBytes))
                pending.removeFirst(Self.chunkBytes)
            }
            return (ready, _epoch)
        }
        for chunk in chunks { output(Chunk(pcm: Data(chunk), epoch: epoch)) }
    }
}

package enum XAIRealtimeSockets {
    package static var alive: Int { counter.withLock { $0 } }
    static let counter = OSAllocatedUnfairLock(initialState: 0)
}

final class URLSessionRealtimeSocket: NSObject, XAIRealtimeSocket, URLSessionWebSocketDelegate, @unchecked Sendable {
    override init() { XAIRealtimeSockets.counter.withLock { $0 += 1 }; super.init() }
    deinit { XAIRealtimeSockets.counter.withLock { $0 -= 1 } }
    private let lock = NSLock()
    private var session: URLSession!
    private var task: URLSessionWebSocketTask!
    private var opened: CheckedContinuation<Void, Error>?

    static func open(_ request: URLRequest) async throws -> any XAIRealtimeSocket {
        let socket = URLSessionRealtimeSocket()
        socket.session = URLSession(configuration: .ephemeral, delegate: socket, delegateQueue: nil)
        socket.task = socket.session.webSocketTask(with: request)
        socket.task.maximumMessageSize = 16 * 1_024 * 1_024
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    socket.lock.withLock { socket.opened = continuation }
                    socket.task.resume()
                }
            } onCancel: { socket.close() }
        } catch {
            socket.close()
            throw error
        }
        return socket
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        resumeOpen(.success(()))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        if let status, status != 101 { resumeOpen(.failure(XAIRealtimeFailure.http(status))) }
        else { resumeOpen(.failure(error ?? URLError(.networkConnectionLost))) }
    }

    private func resumeOpen(_ result: Result<Void, Error>) {
        let continuation: CheckedContinuation<Void, Error>? = lock.withLock { let c = opened; opened = nil; return c }
        continuation?.resume(with: result)
    }

    func send(_ text: String) async throws { try await task.send(.string(text)) }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    func close() {
        task?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
        resumeOpen(.failure(CancellationError()))
    }
}
#endif
