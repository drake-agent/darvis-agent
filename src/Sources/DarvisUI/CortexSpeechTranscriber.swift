#if os(macOS)
import AVFoundation
import Foundation
import DarvisCore

@MainActor
package final class CortexSpeechTranscriber: HandsFreeTranscribing {
    private let fallback: any HandsFreeTranscribing
    private let defaults: UserDefaults
    private var task: Task<Void, Never>?
    private var generation = 0
    private var unavailableUntil = Deadline(after: .zero)
    private let session: URLSession

    package init(fallback: (any HandsFreeTranscribing)? = nil,
                 defaults: UserDefaults = .standard) {
        self.fallback = fallback ?? RemoteWhisperTranscriber()
        self.defaults = defaults
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 15
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    package func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {
        cancel()
        let current = generation
        guard unavailableUntil.expired,
              let base = CortexConfig.baseURL(defaults: defaults) else {
            fallback.transcribe(audio, completion: completion)
            return
        }
        let session = self.session
        task = Task.detached { [weak self] in
            do {
                let pcm = try Self.pcm16kMono(from: audio)
                guard !pcm.isEmpty else { throw WhisperFailure.recording }
                var req = URLRequest(url: base.appendingPathComponent("v1/stt"))
                req.httpMethod = "POST"
                req.setValue("audio/pcm", forHTTPHeaderField: "Content-Type")
                req.setValue("16000", forHTTPHeaderField: "X-Sample-Rate")
                req.setValue("keep-alive", forHTTPHeaderField: "Connection")
                req.httpBody = pcm
                let (data, response) = try await session.data(for: req)
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let text = obj["text"] as? String else {
                    throw WhisperFailure.connection
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                await MainActor.run { [weak self] in
                    guard let self, current == self.generation else { return }
                    self.task = nil
                    completion(.success(trimmed))
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, current == self.generation else { return }
                    self.task = nil
                    self.unavailableUntil = Deadline(seconds: 20)
                    self.fallback.transcribe(audio, completion: completion)
                }
            }
        }
    }

    package func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        fallback.cancel()
    }

    package nonisolated static func pcm16kMono(from url: URL) throws -> Data {
        let sourceFile = try AVAudioFile(forReading: url)
        let srcFormat = sourceFile.processingFormat
        guard let dstFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: srcFormat, to: dstFormat) else {
            throw WhisperFailure.recording
        }
        let ratio = 16_000.0 / max(1.0, srcFormat.sampleRate)
        let inputCapacity: AVAudioFrameCount = 8_192
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: inputCapacity) else {
            throw WhisperFailure.recording
        }
        var output = Data()
        output.reserveCapacity(Int(Double(sourceFile.length) * ratio) * 2 + 4_096)

        while true {
            var readError: Error?
            var reachedEOF = false
            let outFrames = AVAudioFrameCount(ceil(Double(inputCapacity) * ratio)) + 64
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: outFrames) else { break }

            let status = converter.convert(to: outBuffer, error: nil) { _, outStatus in
                if sourceFile.framePosition >= sourceFile.length {
                    reachedEOF = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try sourceFile.read(into: inputBuffer)
                    if inputBuffer.frameLength == 0 {
                        reachedEOF = true
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return inputBuffer
                } catch {
                    readError = error
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }
            if let readError { throw readError }
            if outBuffer.frameLength > 0, let ptr = outBuffer.int16ChannelData?[0] {
                output.append(UnsafeBufferPointer(start: ptr, count: Int(outBuffer.frameLength)))
            }
            if status == .endOfStream || status == .error || reachedEOF { break }
            if output.count > 16_000_000 { break }
        }
        return output
    }
}

@MainActor
package final class CortexPartialPrefiller {
    private var nextAllowed = Deadline(after: .zero)
    private var lastText = ""
    private let defaults: UserDefaults
    private let session: URLSession

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 0.8
        config.httpMaximumConnectionsPerHost = 2
        self.session = URLSession(configuration: config)
    }

    package func consider(_ partial: String) {
        let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, trimmed != lastText,
              nextAllowed.expired,
              let base = CortexConfig.baseURL(defaults: defaults),
              !SecretText.containsCredentials(trimmed) else { return }
        nextAllowed = Deadline(after: .milliseconds(250))
        lastText = trimmed
        var req = URLRequest(url: base.appendingPathComponent("v1/prefill"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONSerialization.data(withJSONObject: ["partial": trimmed]) else { return }
        req.httpBody = body
        let session = self.session
        Task.detached { _ = try? await session.data(for: req) }
    }

    package func reset() {
        lastText = ""
        nextAllowed = Deadline(after: .zero)
    }
}
#endif
