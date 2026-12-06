import Foundation
import Speech
import AVFoundation
import DarvisCore

@MainActor
package protocol SpeechInput: AnyObject {
    var onText: ((String) -> Void)? { get set }
    var onFinish: ((String, String?) -> Void)? { get set }
    var isCapturing: Bool { get }
    func start() async throws
    func stop()
    func cancel()
    func startEarly()
    func discardEarlyStart()
    func captureSummary() -> String?
    func lockOnDevice(_ locked: Bool)
}

package extension SpeechInput {
    func startEarly() {}
    func discardEarlyStart() {}
    func captureSummary() -> String? { nil }
    func lockOnDevice(_ locked: Bool) {}
}

@MainActor
final class LocalSpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    private(set) var isCapturing = false
    private let engine = AVAudioEngine()
    private var task: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognizer: SFSpeechRecognizer?
    private var hasTap = false
    private var generation = 0
    private var text = ""
    private var finishTimer: Task<Void, Never>?
    #if os(iOS)
    private var ownsRecordingSession = false
    #endif

    func start() async throws {
        cancel()
        let current = generation
        let speechAllowed = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard current == generation else { throw CancellationError() }
        guard speechAllowed else { throw SpeechFailure.permission }
        let micAllowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard micAllowed else { throw SpeechFailure.permission }
        guard current == generation else { throw CancellationError() }
        #if os(iOS)
        let localeID = PhonePrefs.speechLocale()
        #else
        let localeID = SpeechLanguages.locale()
        #endif
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeID)),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { throw SpeechFailure.unavailable }
        self.recognizer = recognizer
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.record, mode: .measurement, options: [.duckOthers])
        do {
            try AVAudioSession.sharedInstance().setActive(true, options: [])
            ownsRecordingSession = true
        }
        catch { cancel(); throw error }
        #endif
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        self.request = request
        text = ""
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let hardware = input.inputFormat(forBus: 0)
        guard AVCaptureDevice.default(for: .audio) != nil, format.sampleRate > 0, format.channelCount > 0,
              hardware.sampleRate > 0, hardware.channelCount > 0 else { cancel(); throw SpeechFailure.microphone }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer); MicLevel.shared.feed(buffer) }
        hasTap = true
        engine.prepare()
        do { try engine.start() } catch { cancel(); throw error }
        isCapturing = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, current == self.generation else { return }
                if let result {
                    let recognizedText = result.bestTranscription.formattedString
                    if !recognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.text = recognizedText
                        self.onText?(recognizedText)
                    }
                    if result.isFinal { self.finish(generation: current, error: nil); return }
                }
                if let error { self.finish(generation: current, error: error.localizedDescription) }
            }
        }
    }

    func stop() {
        guard isCapturing else { return }
        stopAudio()
        request?.endAudio()
        let current = generation
        finishTimer?.cancel()
        finishTimer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            self?.finish(generation: current, error: nil)
        }
    }

    func cancel() {
        generation += 1
        finishTimer?.cancel()
        finishTimer = nil
        stopAudio()
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        recognizer = nil
    }

    private func stopAudio() {
        MicLevel.shared.reset()
        if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
        engine.stop()
        isCapturing = false
        #if os(iOS)
        if ownsRecordingSession {
            ownsRecordingSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

    private func finish(generation current: Int, error: String?) {
        guard current == generation else { return }
        let finalText = text
        cancel()
        onFinish?(finalText, error)
    }
}

private enum SpeechFailure: LocalizedError {
    case permission, unavailable, microphone
    var errorDescription: String? {
        switch self {
        case .permission: return "마이크·음성 인식 권한 필요 · 시스템 설정"
        case .unavailable: return "한국어 오프라인 음성 인식 없음 · 글로 입력"
        case .microphone: return "사용 가능한 마이크 없음 · 입력 장치 확인"
        }
    }
}
