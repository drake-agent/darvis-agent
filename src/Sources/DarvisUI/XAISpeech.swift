#if os(macOS)
import Foundation
import DarvisCore

package enum XAIKey {
    package static let environmentName = "XAI_API_KEY"

    package static func keychain() -> String? { clean(CloudVoiceKeychain.read(.xAI)) }

    package static func environment() -> String? { clean(ProcessInfo.processInfo.environment[environmentName]) }

    package static func isSaved(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: CloudVoice.savedKey(.xAI)) }

    private static func clean(_ key: String?) -> String? {
        let key = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return key.isEmpty ? nil : key
    }

    package static func redact(_ text: String, key: String? = nil) -> String {
        var text = text
        if let key, key.count >= 4 { text = text.replacingOccurrences(of: key, with: "***") }
        return SecretText.scrub(text)
    }

    package static func logLine(_ request: URLRequest) -> String {
        let headers = (request.allHTTPHeaderFields ?? [:]).keys.sorted().map { name -> String in
            name.caseInsensitiveCompare("Authorization") == .orderedSame ? "Authorization: Bearer ***" : "\(name): \(request.value(forHTTPHeaderField: name) ?? "")"
        }
        let line = "\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "-") [\(headers.joined(separator: "; "))] body \(request.httpBody?.count ?? 0) B"
        return redact(line)
    }

    package static func errorBody(_ data: Data, key: String?) -> String {
        let text = redact(String(decoding: data.prefix(4_096), as: UTF8.self), key: key)
            .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return String(text.prefix(120))
    }
}

package enum XAISpeechAPI {
    package static let endpoint = URL(string: "https://api.x.ai/v1/stt")!
    package static let containers: Set<String> = ["wav", "mp3", "ogg", "opus", "flac", "aac", "mp4", "m4a", "mkv"]
    static let maxBytes = 64 * 1_024 * 1_024

    package static func language(for codes: [String]) -> String? {
        guard codes.count == 1, let code = codes[0].split(separator: "-").first.map({ $0.lowercased() }), !code.isEmpty else { return nil }
        return code
    }

    package static func transcriptionRequest(fileURL: URL, key: String, language: String?) throws -> URLRequest {
        let audio = try Data(contentsOf: fileURL)
        guard !audio.isEmpty, audio.count <= maxBytes else { throw CloudVoiceFailure.tooLong }
        let boundary = "darvis-" + UUID().uuidString
        var body = Data()
        func line(_ text: String) { body.append(Data((text + "\r\n").utf8)) }
        if let language {
            line("--" + boundary)
            line("Content-Disposition: form-data; name=\"language\"")
            line("")
            line(language)
        }
        let ext = fileURL.pathExtension.lowercased()
        let name = fileURL.lastPathComponent.replacingOccurrences(of: "\"", with: "")
        line("--" + boundary)
        line("Content-Disposition: form-data; name=\"file\"; filename=\"\(name)\"")
        line("Content-Type: \(mime(ext))")
        line("")
        body.append(audio)
        line("")
        line("--" + boundary + "--")

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    package static func transcript(from data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = object["text"] as? String, text.utf8.count <= 12_000 else { throw CloudVoiceFailure.format }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func mime(_ ext: String) -> String {
        switch ext {
        case "wav": "audio/wav"
        case "mp3": "audio/mpeg"
        case "m4a", "mp4", "aac": "audio/mp4"
        case "flac": "audio/flac"
        case "ogg", "opus": "audio/ogg"
        default: "application/octet-stream"
        }
    }
}

@MainActor
package final class XAISpeechTranscriber: HandsFreeTranscribing {
    package typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let key: () -> String?
    private let languages: () -> [String]
    private let send: Send
    private var generation = 0
    private var task: Task<Void, Never>?

    package nonisolated static let urlSession: Send = { request in try await URLSession.shared.data(for: request) }

    package init(key: @escaping () -> String?, languages: @escaping () -> [String] = { SpeechLanguages.current() },
                 send: @escaping Send = XAISpeechTranscriber.urlSession) {
        self.key = key
        self.languages = languages
        self.send = send
    }

    package func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {
        cancel()
        let current = generation
        guard let key = key()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            completion(.failure(CloudVoiceFailure.noKey)); return
        }
        let language = XAISpeechAPI.language(for: languages())
        let send = self.send
        task = Task { [weak self] in
            let result = await Self.run(audio, key: key, language: language, send: send)
            guard let self, current == self.generation else { return }
            self.task = nil
            completion(result)
        }
    }

    package func cancel() {
        generation += 1
        task?.cancel()
        task = nil
    }

    nonisolated static func run(_ audio: URL, key: String, language: String?, send: Send) async -> Result<String, Error> {
        var scratch: URL?
        defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
        do {
            var upload = audio
            if !XAISpeechAPI.containers.contains(audio.pathExtension.lowercased()) {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-xai-stt-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                scratch = folder
                upload = try await convert(audio, into: folder)
            }
            let request = try XAISpeechAPI.transcriptionRequest(fileURL: upload, key: key, language: language)
            let (data, response) = try await send(request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { throw CloudVoiceFailure.http(code, XAIKey.errorBody(data, key: key)) }
            return .success(try XAISpeechAPI.transcript(from: data))
        } catch {
            return .failure(error)
        }
    }

    package nonisolated static func convert(_ audio: URL, into folder: URL, afconvert: URL = URL(fileURLWithPath: "/usr/bin/afconvert"),
                                    timeout: TimeInterval = 30) async throws -> URL {
        let output = folder.appendingPathComponent("upload.wav")
        let command = ChildProcess.Command(executable: afconvert, arguments: ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", audio.path, output.path],
                                           environment: ProcessInfo.processInfo.environment, input: Data())
        let (status, _) = await ChildProcess.executeLocal(command, timeout: timeout)
        guard status == 0 else { throw CloudVoiceFailure.format }
        return output
    }
}

@MainActor
package final class FallbackTranscriber: HandsFreeTranscribing {
    package nonisolated static var noKeyNote: String { "xAI 키 없음 · \(ModelPreferences.Speech.remote.title)로 들음" }
    package nonisolated static var badKeyNote: String { "xAI 키 틀림 · \(ModelPreferences.Speech.remote.title)로 들음" }

    package var onNote: (String) -> Void
    private let key: () -> String?
    private let xai: any HandsFreeTranscribing
    private let whisper: any HandsFreeTranscribing
    private var noted: Set<String> = []
    private var generation = 0

    package init(key: @escaping () -> String?, xai: any HandsFreeTranscribing, whisper: any HandsFreeTranscribing,
                 onNote: @escaping (String) -> Void = { _ in }) {
        self.key = key
        self.xai = xai
        self.whisper = whisper
        self.onNote = onNote
    }

    package static func app() -> FallbackTranscriber {
        FallbackTranscriber(key: XAIKey.keychain, xai: XAISpeechTranscriber(key: XAIKey.keychain), whisper: RemoteWhisperTranscriber())
    }

    package func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {
        cancel()
        let current = generation
        guard let key = key(), !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fallBack(audio, note: Self.noKeyNote, generation: current, completion: completion); return
        }
        xai.transcribe(audio) { [weak self] result in
            guard let self, current == self.generation else { return }
            if case .failure(let error) = result, let note = Self.note(for: error) {
                self.fallBack(audio, note: note, generation: current, completion: completion); return
            }
            completion(result)
        }
    }

    package func cancel() {
        generation += 1
        xai.cancel()
        whisper.cancel()
    }

    nonisolated static func note(for error: Error) -> String? {
        switch error as? CloudVoiceFailure {
        case .noKey: noKeyNote
        case .http(401, _), .http(403, _): badKeyNote
        default: nil
        }
    }

    private func fallBack(_ audio: URL, note: String, generation current: Int, completion: @escaping (Result<String, Error>) -> Void) {
        whisper.transcribe(audio) { [weak self] result in
            guard let self, current == self.generation else { return }
            if case .success = result, self.noted.insert(note).inserted { self.onNote(note) }
            completion(result)
        }
    }
}
#endif
