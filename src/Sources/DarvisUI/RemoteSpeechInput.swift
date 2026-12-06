#if os(macOS)
import Foundation
import AVFoundation

@MainActor
final class RemoteSpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    private(set) var isCapturing = false
    private let engine = AVAudioEngine()
    private let transcriber: any HandsFreeTranscribing
    private var capture: WhisperCapture?
    private var directory: URL?
    private var hasTap = false
    private var generation = 0
    private var limit: Task<Void, Never>?
    private var partials: OnDevicePartials?
    private let prefiller = CortexPartialPrefiller()

    private var early = false
    private var earlyExpiry: Task<Void, Never>?
    private var requestedAt: TimeInterval?
    private var summary: String?

    init(transcriber: (any HandsFreeTranscribing)? = nil) {
        self.transcriber = transcriber ?? CortexSpeechTranscriber()
        prewarm()
    }

    private func prewarm() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, let device = AVCaptureDevice.default(for: .audio) else { return }
        let bluetooth = [0x626C7565, 0x626C6561].contains(device.transportType)
        guard !bluetooth else { return }
        let input = engine.inputNode
        guard input.inputFormat(forBus: 0).sampleRate > 0 else { return }
        engine.prepare()
    }

    func startEarly() {
        guard !isCapturing, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        cancel()
        let current = generation
        requestedAt = ProcessInfo.processInfo.systemUptime
        do { try beginCapture(current) } catch { cancel(); return }
        early = true
        earlyExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            guard let self, self.early, current == self.generation else { return }
            self.cancel()
        }
    }

    func discardEarlyStart() {
        guard early else { return }
        cancel()
    }

    func start() async throws {
        if early, isCapturing {
            early = false
            earlyExpiry?.cancel(); earlyExpiry = nil
            return
        }
        cancel()
        let current = generation
        requestedAt = ProcessInfo.processInfo.systemUptime
        if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard current == generation else { throw CancellationError() }
            guard allowed else { throw WhisperFailure.permission }
        }
        do { try beginCapture(current) } catch { cancel(); throw error }
    }

    private func beginCapture(_ current: Int) throws {
        guard AVCaptureDevice.default(for: .audio) != nil else { throw WhisperFailure.microphone }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let hardware = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              hardware.sampleRate > 0, hardware.channelCount > 0 else { throw WhisperFailure.microphone }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-voice-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        self.directory = directory
        let capture = try WhisperCapture(url: directory.appendingPathComponent("input.caf"), format: format)
        self.capture = capture
        prefiller.reset()
        let partials = OnDevicePartials { [weak self] text in
            guard let self, current == self.generation, self.isCapturing else { return }
            self.prefiller.consider(text)
            self.onText?(text)
        }
        self.partials = partials
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            capture.append(buffer); partials?.append(buffer); MicLevel.shared.feed(buffer)
        }
        hasTap = true
        engine.prepare()
        try engine.start()
        isCapturing = true
        summary = nil
        limit = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            guard let self, current == self.generation else { return }
            self.finish("", error: WhisperFailure.tooLong.localizedDescription)
        }
    }

    func captureSummary() -> String? { summary }

    func stop() {
        guard isCapturing, let capture else { return }
        stopAudio()
        let result = capture.close()
        if let requestedAt {
            let first = capture.firstBufferAt.map { String(format: "%.0f ms", ($0 - requestedAt) * 1000) } ?? "none"
            summary = String(format: "key-down → first audio %@, recorded %.2f s", first, capture.seconds)
        }
        guard !result.failed else { finish("", error: WhisperFailure.recording.localizedDescription); return }
        guard result.hasSpeech else { finish("", error: nil); return }
        let current = generation
        transcriber.transcribe(capture.url) { [weak self] result in
            guard let self, current == self.generation else { return }
            switch result {
            case .success(let text): self.finish(text, error: nil)
            case .failure(let error): self.finish("", error: error.localizedDescription)
            }
        }
    }

    func cancel() {
        generation += 1
        early = false
        earlyExpiry?.cancel(); earlyExpiry = nil
        stopAudio()
        transcriber.cancel()
        _ = capture?.close()
        capture = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    private func stopAudio() {
        MicLevel.shared.reset()
        limit?.cancel()
        limit = nil
        partials?.end()
        partials = nil
        let wasRunning = hasTap || isCapturing
        if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
        engine.stop()
        isCapturing = false
        if wasRunning { prewarm() }
    }

    private func finish(_ text: String, error: String?) {
        cancel()
        onFinish?(text, error)
    }
}

private final class WhisperCapture: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var frames = 0
    private var audibleFrames = 0
    private(set) var firstBufferAt: TimeInterval?
    private var failed = false
    private let sampleRate: Double
    private let maximumFrames: Int

    init(url: URL, format: AVAudioFormat) throws {
        self.url = url
        sampleRate = format.sampleRate
        maximumFrames = min(Int(format.sampleRate * 120), 60 * 1_024 * 1_024 / (4 * Int(format.channelCount)))
        file = try AVAudioFile(forWriting: url, settings: format.settings,
                               commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let file, !failed else { return }
        if firstBufferAt == nil { firstBufferAt = ProcessInfo.processInfo.systemUptime }
        guard frames + Int(buffer.frameLength) <= maximumFrames else { failed = true; return }
        do { try file.write(from: buffer) } catch { failed = true; return }
        frames += Int(buffer.frameLength)
        if let channels = buffer.floatChannelData {
            var peak: Float = 0
            for channel in 0..<Int(buffer.format.channelCount) {
                for index in 0..<Int(buffer.frameLength) {
                    peak = max(peak, abs(channels[channel][index * buffer.stride]))
                }
            }
            if peak > 0.003 { audibleFrames += Int(buffer.frameLength) }
        }
    }

    var seconds: Double { lock.withLock { Double(frames) / sampleRate } }

    func close() -> (failed: Bool, hasSpeech: Bool) {
        lock.lock()
        defer { lock.unlock() }
        file = nil
        return (failed, Double(audibleFrames) / sampleRate >= 0.12)
    }
}
#endif
