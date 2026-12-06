import AVFoundation
import Foundation
import DarvisCore
import OSLog
import Security

package enum CloudVoiceProvider: String, CaseIterable, Identifiable, Sendable {
    case elevenLabs = "elevenlabs", typecast, openAI = "openai", xAI = "xai"

    package var id: String { rawValue }
    package var title: String {
        switch self { case .elevenLabs: "ElevenLabs"; case .typecast: "Typecast"; case .openAI: "OpenAI"; case .xAI: "xAI" }
    }
    package var keyPage: URL {
        switch self {
        case .elevenLabs: URL(string: "https://elevenlabs.io/app/settings/api-keys")!
        case .typecast: URL(string: "https://typecast.ai/developers/api/api-key")!
        case .openAI: URL(string: "https://platform.openai.com/api-keys")!
        case .xAI: URL(string: "https://console.x.ai")!
        }
    }
    package var defaultVoice: String {
        switch self {
        case .elevenLabs: "21m00Tcm4TlvDq8ikWAM"
        case .typecast: "tc_672c5f5ce59fac2a48faeaee"
        case .openAI: "coral"
        case .xAI: "eve"
        }
    }
    package static let openAIVoices = ["alloy", "ash", "ballad", "coral", "echo", "fable", "nova", "onyx", "sage", "shimmer", "verse"]
    package static let xAIVoices = ["eve", "ara", "rex", "sal", "leo"]
    package var fixedVoices: [String]? {
        switch self { case .openAI: Self.openAIVoices; case .xAI: Self.xAIVoices; case .elevenLabs, .typecast: nil }
    }
}

package enum CloudVoice {
    package static let voiceID = "cloud"
    package static let providerKey = "darvis.cloudVoice.provider"
    package static func voiceKey(_ provider: CloudVoiceProvider) -> String { "darvis.cloudVoice.\(provider.rawValue).voice" }
    package static func savedKey(_ provider: CloudVoiceProvider) -> String { ProviderKeys.savedKey(provider.rawValue) }

    package static func current(_ defaults: UserDefaults = .standard) -> CloudVoiceProvider? {
        guard let provider = CloudVoiceProvider(rawValue: defaults.string(forKey: providerKey) ?? ""),
              defaults.bool(forKey: savedKey(provider)) else { return nil }
        return provider
    }

    package static func voice(_ provider: CloudVoiceProvider, defaults: UserDefaults = .standard) -> String {
        let saved = defaults.string(forKey: voiceKey(provider))?.trimmingCharacters(in: .whitespaces) ?? ""
        return saved.isEmpty ? provider.defaultVoice : saved
    }

    package static let maxCharacters = 500

    package static func holdsSecret(_ text: String) -> Bool { SpokenReply.holdsSecret(text) }

    package static func speaks(_ text: String, defaults: UserDefaults = .standard) -> Bool {
        text.count <= maxCharacters && !holdsSecret(text)
            && defaults.string(forKey: ReplyVoices.key(SpokenReply.voiceLanguage(for: text))) == voiceID && current(defaults) != nil
    }
}

package enum CloudVoiceKeychain {
    package static func providerItems(switch toggle: InteractionSwitch? = InteractionSwitch.system, calls: KeychainCalls = .system) -> GenericPasswords {
        GenericPasswords(service: ProviderKeys.service, writes: .mayAsk, switch: toggle, calls: calls)
    }

    package static func save(_ key: String, for provider: CloudVoiceProvider, defaults: UserDefaults = .standard,
                             items: GenericPasswords = providerItems()) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let data = key.data(using: .utf8) else { throw CloudVoiceFailure.noKey }
        let status = items.save(data, account: provider.rawValue)
        guard status == errSecSuccess else { throw CloudVoiceFailure.keychain(status) }
        defaults.set(true, forKey: CloudVoice.savedKey(provider))
    }

    package static func read(_ provider: CloudVoiceProvider, items: GenericPasswords = providerItems()) -> String? {
        let read = items.read(provider.rawValue)
        if read.outcome == .unavailable { KeychainAccess.noteUnavailable("cloud-voice.\(provider.rawValue)", status: read.status) }
        guard read.outcome == .found, let data = read.data, let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    package static func delete(_ provider: CloudVoiceProvider, defaults: UserDefaults = .standard, items: GenericPasswords = providerItems()) throws {
        let status = items.delete(provider.rawValue)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CloudVoiceFailure.keychain(status) }
        defaults.removeObject(forKey: CloudVoice.savedKey(provider))
    }
}

package enum CloudVoiceFailure: Error, LocalizedError {
    case noKey, keychain(OSStatus), http(Int, String), format, tooLong, secret

    package var errorDescription: String? {
        switch self {
        case .noKey: "API 키가 없어요."
        case .secret: "인증키로 보이는 문장은 Mac 목소리로 읽어요."
        case .keychain(let status): "키체인을 바꾸지 못했어요(\(status))."
        case .http(401, _), .http(403, _): "키가 맞지 않거나 권한이 없어요."
        case .http(let code, let body): "서비스가 거절했어요(\(code)). \(body.prefix(120))"
        case .format: "받은 소리 형식을 읽지 못했어요."
        case .tooLong: "답 소리가 너무 길어요."
        }
    }
}

package enum CloudVoiceAPI {
    package static func speechRequest(_ provider: CloudVoiceProvider, key: String, voice: String, text: String) -> URLRequest {
        var request: URLRequest
        var body: [String: Any]
        switch provider {
        case .elevenLabs:
            let id = voice.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? voice
            request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(id)/stream?output_format=pcm_24000")!)
            request.setValue(key, forHTTPHeaderField: "xi-api-key")
            body = ["text": text, "model_id": "eleven_multilingual_v2"]
        case .typecast:
            request = URLRequest(url: URL(string: "https://api.typecast.ai/v1/text-to-speech")!)
            request.setValue(key, forHTTPHeaderField: "X-API-KEY")
            body = ["text": text, "voice_id": voice, "model": "ssfm-v30", "output": ["audio_format": "wav"]]
        case .openAI:
            request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/speech")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body = ["model": "gpt-4o-mini-tts", "voice": voice, "input": text, "response_format": "pcm"]
        case .xAI:
            request = URLRequest(url: URL(string: "https://api.x.ai/v1/tts")!)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let language = SpokenReply.voiceLanguage(for: text).split(separator: "-").first.map(String.init) ?? "auto"
            body = ["text": text, "voice_id": voice, "language": language,
                    "output_format": ["codec": "pcm", "sample_rate": 24000]]
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    package static func streamsPCM(_ provider: CloudVoiceProvider) -> Bool { provider != .typecast }

    package static func voices(_ provider: CloudVoiceProvider, key: String) async throws -> [(id: String, name: String)] {
        if let fixed = provider.fixedVoices { return fixed.map { ($0, $0) } }
        var request: URLRequest
        if provider == .elevenLabs {
            request = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/voices")!)
            request.setValue(key, forHTTPHeaderField: "xi-api-key")
        } else {
            request = URLRequest(url: URL(string: "https://api.typecast.ai/v3/voices?model=ssfm-v30")!)
            request.setValue(key, forHTTPHeaderField: "X-API-KEY")
        }
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw CloudVoiceFailure.http(code, String(decoding: data.prefix(300), as: UTF8.self)) }
        let json = try JSONSerialization.jsonObject(with: data)
        let list: [[String: Any]]
        if let object = json as? [String: Any], let voices = object["voices"] as? [[String: Any]] { list = voices }
        else if let array = json as? [[String: Any]] { list = array }
        else { throw CloudVoiceFailure.format }
        return list.compactMap { voice in
            guard let id = voice["voice_id"] as? String else { return nil }
            let name: String
            if let plain = voice["name"] as? String ?? voice["voice_name"] as? String { name = plain }
            else if let localized = voice["voice_name"] as? [String: String] { name = localized["kor"] ?? localized["eng"] ?? id }
            else { name = id }
            return (id, name)
        }
    }

    package static func pcm24k(fromWAV data: Data) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-cloud-\(UUID().uuidString).wav")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        guard let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw CloudVoiceFailure.format
        }
        try file.read(into: source)
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: file.processingFormat, to: target) else { throw CloudVoiceFailure.format }
        let ratio = 24000 / file.processingFormat.sampleRate
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(Double(source.frameLength) * ratio) + 1024) else {
            throw CloudVoiceFailure.format
        }
        var given = false
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            if given { status.pointee = .endOfStream; return nil }
            given = true
            status.pointee = .haveData
            return source
        }
        guard failure == nil, let samples = output.int16ChannelData?[0], output.frameLength > 0 else { throw CloudVoiceFailure.format }
        return Data(bytes: samples, count: Int(output.frameLength) * 2)
    }
}

@MainActor
package final class CloudVoiceGenerator: QwenSpeechGenerating {
    private var task: Task<Void, Never>?
    private var request = UUID()
    private let defaults: UserDefaults
    private let logger = Logger(subsystem: "app.darvis", category: "CloudVoice")

    package init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    package func generate(_ text: String, onChunk: @escaping (Data) -> Void,
                          completion: @escaping (Result<Void, Error>) -> Void) {
        cancel()
        let id = UUID()
        request = id
        guard !CloudVoice.holdsSecret(text) else { completion(.failure(CloudVoiceFailure.secret)); return }
        guard let provider = CloudVoice.current(defaults), let key = CloudVoiceKeychain.read(provider) else {
            completion(.failure(CloudVoiceFailure.noKey)); return
        }
        let urlRequest = CloudVoiceAPI.speechRequest(provider, key: key, voice: CloudVoice.voice(provider, defaults: defaults), text: text)
        let deliver: @MainActor @Sendable (Data) -> Void = { [weak self] part in
            guard let self, self.request == id else { return }
            onChunk(part)
        }
        let finish: @MainActor @Sendable (Result<Void, Error>) -> Void = { [weak self] result in
            guard let self, self.request == id else { return }
            self.task = nil
            completion(result)
        }
        task = Task.detached { [logger] in
            let result: Result<Void, Error>
            do {
                let total = try await CloudVoiceGenerator.fetch(urlRequest, provider: provider, deliver: deliver)
                guard total > 0 else { throw CloudVoiceFailure.format }
                result = .success(())
            } catch {
                if !Task.isCancelled { logger.error("cloud voice failed: \(error.localizedDescription, privacy: .public)") }
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            await finish(result)
        }
    }

    private nonisolated static func fetch(_ request: URLRequest, provider: CloudVoiceProvider,
                                          deliver: @MainActor @Sendable (Data) -> Void) async throws -> Int {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 {
            var body = Data()
            for try await byte in bytes { body.append(byte); if body.count > 600 { break } }
            throw CloudVoiceFailure.http(code, String(decoding: body, as: UTF8.self))
        }
        guard CloudVoiceAPI.streamsPCM(provider) else {
            var file = Data()
            for try await byte in bytes { file.append(byte); if file.count > 12_000_000 { throw CloudVoiceFailure.tooLong } }
            let pcm = try CloudVoiceAPI.pcm24k(fromWAV: file)
            var offset = 0
            while offset < pcm.count {
                let end = min(offset + 9600, pcm.count)
                await deliver(pcm.subdata(in: offset..<end))
                offset = end
            }
            return pcm.count
        }
        var total = 0
        var buffer = Data()
        buffer.reserveCapacity(4800)
        for try await byte in bytes {
            buffer.append(byte)
            guard buffer.count >= 4800 else { continue }
            total += buffer.count
            await deliver(buffer)
            buffer.removeAll(keepingCapacity: true)
            if total > 5_760_000 { throw CloudVoiceFailure.tooLong }
        }
        let even = buffer.count - buffer.count % 2
        if even > 0 { total += even; await deliver(buffer.prefix(even)) }
        return total
    }

    package func cancel() {
        request = UUID()
        task?.cancel()
        task = nil
    }
}

#if os(macOS)
@MainActor
package final class ReplyVoiceRouter: QwenSpeechGenerating {
    private let qwen: any QwenSpeechGenerating
    private let cloud: any QwenSpeechGenerating
    private let defaults: UserDefaults

    package init(qwen: any QwenSpeechGenerating, cloud: any QwenSpeechGenerating, defaults: UserDefaults = .standard) {
        self.qwen = qwen
        self.cloud = cloud
        self.defaults = defaults
    }

    package static func handles(_ text: String, defaults: UserDefaults = .standard) -> Bool {
        if CloudVoice.speaks(text, defaults: defaults) { return true }
        let language = SpokenReply.voiceLanguage(for: text)
        let picked = defaults.string(forKey: ReplyVoices.key(language)) ?? ""
        if CortexConfig.isEnabled(defaults), !DarvisProfile.isGuest {
            return picked.isEmpty || picked == QwenSpeechOutput.voiceID
        }
        return !DarvisProfile.isGuest && language == "ko-KR" && picked == QwenSpeechOutput.voiceID
    }

    package func generate(_ text: String, onChunk: @escaping (Data) -> Void,
                          completion: @escaping (Result<Void, Error>) -> Void) {
        if CloudVoice.speaks(text, defaults: defaults) {
            qwen.cancel()
            cloud.generate(text, onChunk: onChunk, completion: completion)
        } else {
            cloud.cancel()
            qwen.generate(text, onChunk: onChunk, completion: completion)
        }
    }

    package func cancel() {
        cloud.cancel()
        qwen.cancel()
    }
}
#endif
