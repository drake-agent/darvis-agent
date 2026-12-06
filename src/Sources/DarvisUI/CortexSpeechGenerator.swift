#if os(macOS)
import Foundation
import DarvisCore
import OSLog

@MainActor
package final class CortexSpeechGenerator: QwenSpeechGenerating {
    private var activeTask: URLSessionDataTask?
    private var activeDelegate: StreamDelegate?
    private var request = UUID()
    private var unavailableUntil = Deadline(after: .zero)
    private let defaults: UserDefaults
    private let logger = Logger(subsystem: "app.darvis", category: "CortexVoice")

    package static let chunkBytes = 2_400

    private lazy var sessionDelegate = SessionMultiplexer()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 60
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: sessionDelegate, delegateQueue: nil)
    }()

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    package var isAvailable: Bool {
        CortexConfig.baseURL(defaults: defaults) != nil && unavailableUntil.expired
    }

    package var voiceKey: String {
        "cortex:\(CortexConfig.ttsVoice(defaults))"
    }

    package var isGenerating: Bool { activeTask != nil }

    package func fetchBackgroundPCM(_ text: String) async -> Data? {
        guard isAvailable, !isGenerating, let base = CortexConfig.baseURL(defaults: defaults),
              !text.isEmpty, text.count <= 200 else { return nil }
        var urlRequest = URLRequest(url: base.appendingPathComponent("v1/tts/stream"))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 8
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONSerialization.data(withJSONObject: [
            "text": text,
            "voice": CortexConfig.ttsVoice(defaults),
            "background": true
        ]) else { return nil }
        urlRequest.httpBody = body
        do {
            let (data, response) = try await URLSession.shared.data(for: urlRequest)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let even = data.count - (data.count % 2)
            guard even > 0, even <= InstantVoiceCache.maxClipBytes else { return nil }
            return even == data.count ? data : data.prefix(even)
        } catch {
            return nil
        }
    }

    package func generate(_ text: String, onChunk: @escaping (Data) -> Void,
                          completion: @escaping (Result<Void, Error>) -> Void) {
        cancel()
        let id = UUID()
        request = id
        guard isAvailable, let base = CortexConfig.baseURL(defaults: defaults),
              !text.isEmpty, text.count <= 2_000 else {
            completion(.failure(QwenSpeechFailure.resources))
            return
        }
        var urlRequest = URLRequest(url: base.appendingPathComponent("v1/tts/stream"))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("keep-alive", forHTTPHeaderField: "Connection")
        guard let body = try? JSONSerialization.data(withJSONObject: [
            "text": text,
            "voice": CortexConfig.ttsVoice(defaults)
        ]) else {
            completion(.failure(QwenSpeechFailure.resources))
            return
        }
        urlRequest.httpBody = body

        let delegate = StreamDelegate(
            chunkBytes: Self.chunkBytes,
            onChunk: { [weak self] part in
                Task { @MainActor [weak self] in
                    guard let self, self.request == id else { return }
                    onChunk(part)
                }
            },
            onComplete: { [weak self, logger] result, gotAudio in
                Task { @MainActor [weak self] in
                    guard let self, self.request == id else { return }
                    self.activeTask = nil
                    self.activeDelegate = nil
                    if case .failure(let error) = result {
                        logger.error("cortex TTS failed: \(error.localizedDescription, privacy: .public)")
                        if !gotAudio { self.unavailableUntil = Deadline(seconds: 20) }
                    }
                    completion(result)
                }
            }
        )
        let task = session.dataTask(with: urlRequest)
        activeTask = task
        activeDelegate = delegate
        sessionDelegate.register(delegate, for: task.taskIdentifier)
        task.resume()
    }

    package func cancel() {
        request = UUID()
        if let task = activeTask {
            sessionDelegate.unregister(task.taskIdentifier)
            task.cancel()
        }
        activeTask = nil
        activeDelegate = nil
    }
}

private final class StreamDelegate: @unchecked Sendable {
    private let chunkBytes: Int
    private let onChunk: @Sendable (Data) -> Void
    private let onComplete: @Sendable (Result<Void, Error>, Bool) -> Void
    private var statusCode = 0
    private var total = 0
    private var buffer = Data()
    private var finished = false

    init(chunkBytes: Int, onChunk: @escaping @Sendable (Data) -> Void,
         onComplete: @escaping @Sendable (Result<Void, Error>, Bool) -> Void) {
        self.chunkBytes = chunkBytes
        self.onChunk = onChunk
        self.onComplete = onComplete
        self.buffer.reserveCapacity(chunkBytes * 2)
    }

    func didReceive(response: URLResponse) -> URLSession.ResponseDisposition {
        statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200 else {
            finish(.failure(QwenSpeechFailure.generation))
            return .cancel
        }
        return .allow
    }

    func didReceive(data: Data) {
        guard !finished, !data.isEmpty else { return }
        buffer.append(data)
        while buffer.count >= chunkBytes {
            let slice = Data(buffer.prefix(chunkBytes))
            buffer.removeFirst(chunkBytes)
            total += slice.count
            if total > 5_760_000 {
                finish(.failure(QwenSpeechFailure.generation))
                return
            }
            onChunk(slice)
        }
    }

    func didComplete(error: Error?) {
        guard !finished else { return }
        if let error {
            finish(.failure(error))
            return
        }
        let even = buffer.count - (buffer.count % 2)
        if even > 0 {
            let tail = Data(buffer.prefix(even))
            buffer.removeAll(keepingCapacity: false)
            total += tail.count
            onChunk(tail)
        }
        if total > 0 {
            finish(.success(()))
        } else {
            finish(.failure(QwenSpeechFailure.generation))
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        guard !finished else { return }
        finished = true
        onComplete(result, total > 0)
    }
}

private final class SessionMultiplexer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [Int: StreamDelegate] = [:]

    func register(_ handler: StreamDelegate, for taskID: Int) {
        lock.withLock { handlers[taskID] = handler }
    }

    func unregister(_ taskID: Int) {
        _ = lock.withLock { handlers.removeValue(forKey: taskID) }
    }

    private func handler(for task: URLSessionTask) -> StreamDelegate? {
        lock.withLock { handlers[task.taskIdentifier] }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let disposition = handler(for: dataTask)?.didReceive(response: response) ?? .cancel
        completionHandler(disposition)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handler(for: dataTask)?.didReceive(data: data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let h = lock.withLock { handlers.removeValue(forKey: task.taskIdentifier) }
        h?.didComplete(error: error)
    }
}

@MainActor
package final class FallbackSpeechGenerator: QwenSpeechGenerating {
    private let primary: any QwenSpeechGenerating
    private let fallback: any QwenSpeechGenerating
    private let primaryAvailable: () -> Bool
    private var activeID = UUID()

    package init(primary: any QwenSpeechGenerating, fallback: any QwenSpeechGenerating,
                 primaryAvailable: @escaping () -> Bool) {
        self.primary = primary
        self.fallback = fallback
        self.primaryAvailable = primaryAvailable
    }

    package func generate(_ text: String, onChunk: @escaping (Data) -> Void,
                          completion: @escaping (Result<Void, Error>) -> Void) {
        cancel()
        let id = UUID()
        activeID = id
        guard primaryAvailable() else {
            fallback.generate(text, onChunk: onChunk, completion: completion)
            return
        }
        var receivedAudio = false
        primary.generate(text, onChunk: { [weak self] chunk in
            guard let self, self.activeID == id else { return }
            receivedAudio = true
            onChunk(chunk)
        }, completion: { [weak self] result in
            guard let self, self.activeID == id else { return }
            switch result {
            case .success:
                completion(.success(()))
            case .failure(let error):
                if receivedAudio {
                    completion(.failure(error))
                } else {
                    self.fallback.generate(text, onChunk: onChunk, completion: completion)
                }
            }
        })
    }

    package func cancel() {
        activeID = UUID()
        primary.cancel()
        fallback.cancel()
    }

    package func release() {
        activeID = UUID()
        primary.release()
        fallback.release()
    }
}
#endif
