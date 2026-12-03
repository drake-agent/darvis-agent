#if os(macOS)
import Foundation
import DarvisCore

@MainActor
package enum RemoteSegmentTranscriber {
    package static func transcribe(_ segment: URL) async throws -> ThoughtPieceText {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-thought-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("input.caf")
        try FileManager.default.copyItem(at: segment, to: copy)
        let transcriber = RemoteWhisperTranscriber()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ThoughtPieceText, Error>) in
                transcriber.transcribe(copy, words: true) { continuation.resume(with: $0) }
            }
        } onCancel: {
            Task { @MainActor in transcriber.cancel() }
        }
    }
}

#endif
