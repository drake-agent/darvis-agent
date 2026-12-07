import Foundation
import Speech
import DarvisCore

@MainActor
enum MacSegmentRecognizer {
    static func transcribe(_ segment: URL, timeoutSeconds: Double = 90, requestPermission: Bool = true) async throws -> ThoughtPieceText {
        if requestPermission, SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            _ = await withCheckedContinuation { continuation in SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) } }
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw DarvisError.unsupported("시스템 설정에서 Darvis의 음성 인식을 허용해 주세요.")
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: SpeechLanguages.locale())), recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw DarvisError.unsupported(DarvisProfile.hearsOnThisMacOnly
                ? "이 Mac의 음성 인식을 쓸 수 없어요. 시스템 설정 → 키보드 → 받아쓰기에서 한국어를 켜 주세요."
                : "이 Mac의 음성 인식을 쓸 수 없어요. 설정 → 모델에서 \(ModelPreferences.Speech.remote.title)로 바꿔 보세요.")
        }
        let request = SFSpeechURLRecognitionRequest(url: segment)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let once = OnceClaim()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ThoughtPieceText, Error>) in
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    if once.claim() { continuation.resume(returning: piece(result.bestTranscription)) }
                } else if let error {
                    if once.claim() { continuation.resume(throwing: error) }
                }
            }
            Task {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                if once.claim() { task.cancel(); continuation.resume(throwing: DarvisError.transport("이 Mac의 받아쓰기가 너무 오래 걸렸어요.")) }
            }
        }
    }

    nonisolated static func piece(_ transcription: SFTranscription) -> ThoughtPieceText {
        let words = transcription.segments.map {
            ThoughtWord(text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration)
        }
        return ThoughtPieceText(text: transcription.formattedString, words: words.isEmpty ? nil : words)
    }
}
