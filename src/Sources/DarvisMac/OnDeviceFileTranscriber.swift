import Foundation
import Speech
import DarvisCore
import DarvisUI

@MainActor
final class OnDeviceFileTranscriber: HandsFreeTranscribing {
    private var task: SFSpeechRecognitionTask?
    private var generation = 0

    init() {}

    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {
        cancel()
        let current = generation
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: SpeechLanguages.locale())),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            completion(.failure(HandsFreeFailure.recognizer)); return
        }
        let request = SFSpeechURLRecognitionRequest(url: audio)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, current == self.generation else { return }
                if let result, result.isFinal { self.task = nil; completion(.success(result.bestTranscription.formattedString)); return }
                if let error { self.task = nil; completion(.failure(error)) }
            }
        }
    }

    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
    }
}
