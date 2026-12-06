#if os(macOS)
import AVFoundation
import Foundation
import OSLog
import DarvisCore

@MainActor
package enum CallVoiceRouting {
    package static var active = false
}

@MainActor
package final class CallSpeechRenderer {
    private let synthesizer = AVSpeechSynthesizer()
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    private let log = Logger(subsystem: "app.darvis", category: "VoiceReply")
    private var current: Task<(status: Int32, output: String), Never>?
    static let systemRenderLimit: TimeInterval = 30

    package init() {}

    package func cancel() {
        current?.cancel()
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    package func render(_ text: String, useSystemVoice: Bool? = nil) async -> Data? {
        let language = SpokenReply.voiceLanguage(for: text)
        let sentences = SpokenReply.paced(text)
        guard !sentences.isEmpty else { return Data() }
        if useSystemVoice ?? ReplyVoices.usesSystemVoice(language) {
            return await renderSystemVoice(sentences.joined(separator: " "))
        }
        var pcm = Data()
        for sentence in sentences {
            let runs = SpokenReply.languageRuns(sentence)
            for (index, run) in runs.enumerated() {
                guard let voice = ReplyVoices.voice(for: run.language) else { return nil }
                let utterance = AVSpeechUtterance(string: run.text)
                utterance.voice = voice
                utterance.rate = SpokenReply.rate
                guard let audio = await renderUtterance(utterance) else { return nil }
                pcm.append(audio)
                if index == runs.count - 1 { pcm.append(Data(count: Int(SpokenReply.sentencePause * 24_000) * 2)) }
            }
        }
        return pcm
    }

    private func renderUtterance(_ utterance: AVSpeechUtterance) async -> Data? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            var data = Data()
            var converter: AVAudioConverter?
            var source: AVAudioFormat?
            var converted: AVAudioPCMBuffer?
            var finished = false
            synthesizer.write(utterance) { [target] buffer in
                guard !finished else { return }
                guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                    finished = true
                    continuation.resume(returning: data)
                    return
                }
                if let out = EchoReferenceFeeder.convert(pcm, converter: &converter, source: &source, target: target, reusing: &converted) {
                    data.append(Self.int16(out))
                }
            }
        }
    }

    private func renderSystemVoice(_ text: String) async -> Data? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-say-" + UUID().uuidString)
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])) != nil
        else { return nil }
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("line.wav")
        var command = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/say"),
                                           arguments: ["-r", String(SpokenReply.systemWordsPerMinute), "-o", url.path, "--file-format=WAVE",
                                                       "--data-format=LEI16@24000", "-f", "-"],
                                           environment: ProcessInfo.processInfo.environment, input: Data(text.utf8))
        command.discardsStderr = true
        let run = Task.detached { await ChildProcess.spawn(command, timeout: Self.systemRenderLimit) }
        current = run
        let status = await run.value.status
        if current == run { current = nil }
        guard status == 0, let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil else {
            log.error("voiceReply call render=failed voice=system")
            return nil
        }
        var converter: AVAudioConverter?
        var source: AVAudioFormat?
        guard let out = EchoReferenceFeeder.convert(buffer, converter: &converter, source: &source, target: target) else { return nil }
        return Self.int16(out)
    }

    static func int16(_ buffer: AVAudioPCMBuffer) -> Data {
        guard let samples = buffer.floatChannelData?[0] else { return Data() }
        var data = Data(count: Int(buffer.frameLength) * 2)
        data.withUnsafeMutableBytes { bytes in
            for index in 0..<Int(buffer.frameLength) {
                let value = Int16(max(-32768, min(32767, (samples[index] * 32768).rounded())))
                bytes.storeBytes(of: value.littleEndian, toByteOffset: index * 2, as: Int16.self)
            }
        }
        return data
    }
}
#endif
