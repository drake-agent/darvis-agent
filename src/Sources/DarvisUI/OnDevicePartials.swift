#if os(macOS)
import Foundation
import Speech
import AVFoundation
import DarvisCore

final class OnDevicePartials: @unchecked Sendable {
    private let recognizer: SFSpeechRecognizer
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?

    @MainActor init?(onText: @escaping @MainActor (String) -> Void) {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: SpeechLanguages.locale())),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { return nil }
        self.recognizer = recognizer
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        task = recognizer.recognitionTask(with: request) { result, _ in
            guard let text = result?.bestTranscription.formattedString,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            Task { @MainActor in onText(text) }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }

    @MainActor func end() {
        request.endAudio()
        task?.cancel()
        task = nil
    }
}
#endif
