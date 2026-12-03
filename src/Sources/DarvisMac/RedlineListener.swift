import AVFoundation
import Speech
import DarvisCore

@MainActor
final class RedlineListener {
    var onChange: ((RedlineTranscript) -> Void)?
    private(set) var transcript = RedlineTranscript()
    private let engine = AVAudioEngine()
    private let box = RequestBox()
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    private var running = false
    private var pieceStarted = Date()
    private var quickFailures = 0

    private final class RequestBox: @unchecked Sendable {
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?
        func set(_ request: SFSpeechAudioBufferRecognitionRequest?) { lock.withLock { self.request = request } }
        func append(_ buffer: AVAudioPCMBuffer) { lock.withLock { request }?.append(buffer) }
        func end() { lock.withLock { request }?.endAudio() }
    }

    static func permission() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }

    func start() throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: SpeechLanguages.locale())), recognizer.isAvailable else {
            throw DarvisError.transport("음성 인식 사용 불가")
        }
        guard recognizer.supportsOnDeviceRecognition else { throw DarvisError.transport("이 언어는 Mac 안 음성 인식 미지원") }
        self.recognizer = recognizer
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw DarvisError.transport("마이크 입력 없음") }
        let box = self.box
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in box.append(buffer) }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); throw error }
        running = true
        newPiece()
    }

    private func newPiece() {
        guard running, let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = true
        box.set(request)
        generation += 1
        pieceStarted = Date()
        let current = generation
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(current, text: text, isFinal: isFinal, failed: failed) } }
        }
    }

    private func handle(_ piece: Int, text: String?, isFinal: Bool, failed: Bool) {
        guard piece == generation else { return }
        if let text { transcript.partial(text) }
        if isFinal || failed {
            transcript.commit(isFinal ? text : nil)
            task = nil
            quickFailures = failed && Date().timeIntervalSince(pieceStarted) < 1 ? quickFailures + 1 : 0
            if running {
                if quickFailures >= 5 {
                    Task { [weak self] in try? await Task.sleep(for: .seconds(2)); self?.newPiece() }
                } else {
                    newPiece()
                }
            }
        }
        onChange?(transcript)
    }

    func stop() async -> RedlineTranscript {
        guard running else { return transcript }
        running = false
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        box.end()
        box.set(nil)
        let waiting = generation
        for _ in 0..<15 where task != nil && waiting == generation {
            try? await Task.sleep(for: .milliseconds(100))
        }
        transcript.commit()
        shutdown()
        return transcript
    }

    func cancel() {
        running = false
        shutdown()
    }

    private func shutdown() {
        generation += 1
        task?.cancel(); task = nil
        box.set(nil)
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
    }
}
