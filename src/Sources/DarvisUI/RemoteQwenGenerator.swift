import Foundation
import DarvisCore

@MainActor
package final class RemoteQwenGenerator: QwenSpeechGenerating {
    package var client: () -> RemoteClient? = { nil }
    private var task: Task<Void, Never>?
    private var request: UUID?
    private var unavailableUntil = Date.distantPast
    private let now: () -> Date

    package init(now: @escaping () -> Date = Date.init) { self.now = now }

    package var isAvailable: Bool { client() != nil && now() >= unavailableUntil }

    package func generate(_ text: String, onChunk: @escaping (Data) -> Void,
                          completion: @escaping (Result<Void, Error>) -> Void) {
        cancel()
        guard let remote = client() else { completion(.failure(QwenSpeechFailure.resources)); return }
        let id = UUID()
        request = id
        task = Task { @MainActor [weak self] in
            var offset = 0
            do {
                try await remote.speechStart(text, requestID: id)
                let deadline = Deadline(seconds: 45)
                while true {
                    try Task.checkCancellation()
                    guard !deadline.expired else { throw QwenSpeechFailure.generation }
                    let part = try await remote.speechRead(id, offset: offset)
                    guard let self, self.request == id else { return }
                    if !part.pcm.isEmpty { offset += part.pcm.count; onChunk(part.pcm) }
                    if part.done { break }
                }
                guard let self, self.request == id else { return }
                self.task = nil; self.request = nil
                completion(offset > 0 ? .success(()) : .failure(QwenSpeechFailure.generation))
            } catch {
                guard let self, self.request == id, !Task.isCancelled else { return }
                if offset == 0 { self.unavailableUntil = self.now().addingTimeInterval(120) }
                self.task = nil; self.request = nil
                completion(.failure(error))
            }
        }
    }

    package func cancel() {
        guard let id = request else { return }
        request = nil
        task?.cancel(); task = nil
        if let remote = client() { Task { try? await remote.speechCancel(id) } }
    }
}
