#if os(macOS)
import Foundation
import AVFoundation
import DarvisCore

package enum HandsFreeEchoProbe {
    package struct Result: Sendable {
        package let voiceProcessing: Bool
        package let speechFraction: Double
        package let meanLevel: Double
        package let buffers: Int
    }

    package static func blocked() -> String? {
        guard AVCaptureDevice.default(for: .audio) != nil else { return "no input device" }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard status == .authorized else { return "microphone permission status \(status.rawValue) for this process (not authorized; not requested)" }
        return nil
    }

    package static func measure(voiceProcessing: Bool, seconds: Double, sentence: String) async throws -> Result {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        var processing = false
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            processing = input.isVoiceProcessingEnabled
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, input.inputFormat(forBus: 0).sampleRate > 0 else { throw HandsFreeFailure.microphone }
        let box = ProbeBox()
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            let count = Int(buffer.frameLength)
            var sum: Float = 0
            for index in 0..<count { sum += samples[index] * samples[index] }
            box.add(level: VoiceActivityDetector.decibels(rms: Double((sum / Float(count)).squareRoot())),
                    duration: Double(count) / buffer.format.sampleRate)
        }
        engine.prepare()
        try engine.start()
        try await Task.sleep(for: .seconds(1))
        box.startCounting()
        let say = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/say"), arguments: [sentence],
                                       environment: ProcessInfo.processInfo.environment, input: Data())
        let playing = Task.detached { await ChildProcess.spawn(say, timeout: seconds) }
        do { try await Task.sleep(for: .seconds(seconds)) } catch { playing.cancel(); _ = await playing.value; throw error }
        playing.cancel()
        _ = await playing.value
        input.removeTap(onBus: 0)
        engine.stop()
        if processing { try? input.setVoiceProcessingEnabled(false) }
        let stats = box.stats()
        return Result(voiceProcessing: processing, speechFraction: stats.fraction, meanLevel: stats.mean, buffers: stats.count)
    }

    private final class ProbeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var detector = VoiceActivityDetector(config: .call)
        private var counting = false
        private var voiced = 0.0, total = 0.0, levels = 0.0, count = 0
        func startCounting() { lock.withLock { counting = true } }
        func add(level: Double, duration: Double) {
            lock.withLock {
                _ = detector.feed(level: level, duration: duration, speaking: false)
                guard counting else { return }
                total += duration; levels += level; count += 1
                if detector.inSpeech { voiced += duration }
            }
        }
        func stats() -> (fraction: Double, mean: Double, count: Int) {
            lock.withLock { (total > 0 ? voiced / total : 0, count > 0 ? levels / Double(count) : -120, count) }
        }
    }
}
#endif
