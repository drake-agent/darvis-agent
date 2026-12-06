import AVFoundation
import Foundation
import DarvisCore
import OSLog

@MainActor
package protocol QwenSpeechGenerating: AnyObject {
    func generate(_ text: String, onChunk: @escaping (Data) -> Void,
                  completion: @escaping (Result<Void, Error>) -> Void)
    func cancel()
    func release()
}

package extension QwenSpeechGenerating {
    func release() { cancel() }
}

@MainActor
package protocol VoiceAudioPlaying: AnyObject {
    func enqueue(_ pcm: Data) throws
    func enqueue(_ pcm: Data, onStart: (() -> Void)?) throws
    func finish(completion: @escaping () -> Void)
    func stop()
    func idle()
    func resume()
    func setMuted(_ muted: Bool)
    func setDucked(_ ducked: Bool)
}

package extension VoiceAudioPlaying {
    func enqueue(_ pcm: Data, onStart: (() -> Void)?) throws { try enqueue(pcm); onStart?() }
    func idle() {}
    func resume() {}
    func setMuted(_ muted: Bool) {}
    func setDucked(_ ducked: Bool) {}
}

@MainActor
package final class QwenSpeechOutput: SpeechOutput {
    package var onSpeakingChange: ((Bool) -> Void)?
    package var onLineStart: ((SpokenLine) -> Void)?
    package var onSupportsMuteChange: ((Bool) -> Void)?
    package var reportsLineStarts: Bool { true }
    package static let voiceID = "qwen-clear-midhigh"
    private let native: any SpeechOutput
    private let generator: any QwenSpeechGenerating
    private let player: any VoiceAudioPlaying
    private let baseUsesQwen: (String) -> Bool
    private let allowsMixedLanguage: () -> Bool
    private let joinsQueued: Bool
    private var queue: [SpokenLine] = []
    private var active: UUID?
    private var activeText: String?
    private var nativeActive = false
    private var nativeLines: [UUID: [SpokenLine]] = [:]
    private var publishedMute = true
    private var hasAudio = false
    private var streamClosed = false
    private var draining = false
    private var nativeAnswer: UUID?
    private var qwenAnswer: UUID?
    private let firstChunkLimit: Duration?
    private let sleep: @MainActor (Duration) async -> Void
    package static let slowestCharactersPerSecond = 1.5
    package static let phoneFirstChunkLimit: Duration = .milliseconds(1200)
    package static let macFirstChunkLimit: Duration = .milliseconds(2500)
    private let logger = Logger(subsystem: "app.darvis", category: "QwenVoice")

    #if os(macOS)
    convenience init() {
        let cortex = CortexSpeechGenerator()
        let rawLocal = FallbackSpeechGenerator(primary: cortex, fallback: MachineQwenGenerator(),
                                               primaryAvailable: { cortex.isAvailable })
        let localVoice = CachingSpeechGenerator(
            inner: rawLocal,
            cache: .shared,
            voiceKey: { cortex.isAvailable ? cortex.voiceKey : "qwen" }
        )
        if CortexConfig.isEnabled() {
            localVoice.prewarm(
                texts: Acknowledgement.prewarmCues,
                isBusy: { cortex.isGenerating },
                fetcher: { text in await cortex.fetchBackgroundPCM(text) }
            )
        }
        let startFrames = CortexConfig.isEnabled() ? 2_400 : 15_360
        self.init(native: LocalSpeechOutput(), generator: ReplyVoiceRouter(qwen: localVoice, cloud: CloudVoiceGenerator()),
                  player: VoiceAudioPlayer(startFrames: startFrames),
                  joinsQueued: true,
                  firstChunkLimit: Self.macFirstChunkLimit,
                  allowsMixedLanguage: { CortexConfig.isEnabled() }) { ReplyVoiceRouter.handles($0) }
    }
    #endif

    package convenience init(native: any SpeechOutput, generator: any QwenSpeechGenerating,
                             player: any VoiceAudioPlaying, joinsQueued: Bool = false, firstChunkLimit: Duration? = nil,
                             allowsMixedLanguage: Bool = false,
                             sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                             usesQwen: @escaping (String) -> Bool) {
        self.init(native: native, generator: generator, player: player, joinsQueued: joinsQueued,
                  firstChunkLimit: firstChunkLimit, allowsMixedLanguage: { allowsMixedLanguage },
                  sleep: sleep, usesQwen: usesQwen)
    }

    package init(native: any SpeechOutput, generator: any QwenSpeechGenerating,
                 player: any VoiceAudioPlaying, joinsQueued: Bool = false, firstChunkLimit: Duration? = nil,
                 allowsMixedLanguage: @escaping () -> Bool,
                 sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                 usesQwen: @escaping (String) -> Bool) {
        self.joinsQueued = joinsQueued
        self.firstChunkLimit = firstChunkLimit ?? (joinsQueued ? Self.phoneFirstChunkLimit : nil)
        self.sleep = sleep
        self.native = native
        self.generator = generator
        self.player = player
        self.baseUsesQwen = usesQwen
        self.allowsMixedLanguage = allowsMixedLanguage
        native.onSpeakingChange = { [weak self] speaking in
            guard let self, !speaking, self.nativeActive, let id = self.active else { return }
            self.finished(id)
        }
        native.onLineStart = { [weak self] line in
            guard let self, let lines = self.nativeLines.removeValue(forKey: line.id) else { return }
            lines.forEach { self.onLineStart?($0) }
        }
        native.onSupportsMuteChange = { [weak self] _ in self?.publishMute() }
    }

    private func shouldUseQwen(for line: SpokenLine) -> Bool {
        guard line.answer != nativeAnswer, line.text.count <= 2000, baseUsesQwen(line.text) else { return false }
        if allowsMixedLanguage() || CloudVoice.speaks(line.text) { return true }
        if line.answer == qwenAnswer { return true }
        return !SpokenReply.isMixedLanguage(line.text)
    }

    package func speak(_ text: String) -> Bool { speak(line: SpokenLine(text)) }

    package func enqueue(_ text: String) -> Bool { enqueue(line: SpokenLine(text)) }

    package func speak(line: SpokenLine) -> Bool {
        stop()
        return enqueue(line: line)
    }

    package func enqueue(line: SpokenLine) -> Bool {
        guard !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        queue.append(line)
        if active == nil { next() }
        else if joinsQueued, draining, let id = active, shouldUseQwen(for: line) {
            draining = false
            player.resume()
            activeText = nil
            let (joined, _) = takeJoined()
            generate(joined, id: id)
        }
        return true
    }

    package func withdraw(_ text: String) -> Bool {
        if let index = queue.firstIndex(where: { $0.text == text }) { queue.remove(at: index); return true }
        guard let id = active, activeText == text, !hasAudio else { return false }
        if nativeActive {
            guard native.withdraw(text) else { return false }
        } else {
            streamClosed = true
            generator.cancel()
            player.stop()
        }
        finished(id)
        return true
    }

    package var supportsMute: Bool { !nativeActive || native.supportsMute }

    private func publishMute() {
        let now = supportsMute
        guard now != publishedMute else { return }
        publishedMute = now
        onSupportsMuteChange?(now)
    }

    package func setMuted(_ muted: Bool) {
        player.setMuted(muted)
        native.setMuted(muted)
    }

    package var supportsDuck: Bool { nativeActive ? native.supportsDuck : true }

    package func setDucked(_ ducked: Bool) {
        player.setDucked(ducked)
        native.setDucked(ducked)
    }

    package func stop() {
        active = nil
        activeText = nil
        nativeActive = false
        nativeLines.removeAll()
        streamClosed = true
        draining = false
        nativeAnswer = nil
        qwenAnswer = nil
        queue.removeAll()
        generator.cancel()
        player.stop()
        player.idle()
        native.stop()
        publishMute()
        onSpeakingChange?(false)
    }

    private func takeJoined() -> (lines: [SpokenLine], useQwen: Bool) {
        let first = queue.removeFirst()
        let firstUsesQwen = shouldUseQwen(for: first)
        if firstUsesQwen {
            qwenAnswer = first.answer
        } else if baseUsesQwen(first.text) {
            nativeAnswer = first.answer
            if qwenAnswer == first.answer { qwenAnswer = nil }
        }
        var taken = [first]
        var text = first.text
        if joinsQueued {
            while let following = queue.first, following.answer == first.answer,
                  firstUsesQwen == shouldUseQwen(for: following), text.count + following.text.count < 2000 {
                taken.append(queue.removeFirst())
                text += " " + following.text
            }
        }
        return (taken, firstUsesQwen)
    }

    private static func joined(_ lines: [SpokenLine]) -> String { lines.map(\.text).joined(separator: " ") }

    private func next() {
        guard !queue.isEmpty else { player.idle(); onSpeakingChange?(false); return }
        let (lines, useQwen) = takeJoined()
        let text = Self.joined(lines)
        let id = UUID()
        active = id
        activeText = text
        hasAudio = false
        draining = false
        onSpeakingChange?(true)
        guard useQwen, text.count <= 2000 else { speakNative(lines, id: id); return }
        generate(lines, id: id)
    }

    private func generate(_ lines: [SpokenLine], id: UUID) {
        let text = Self.joined(lines)
        streamClosed = false
        let segment = Segment()
        let started = Date()
        if let firstChunkLimit {
            Task { @MainActor [weak self] in
                await self?.sleep(firstChunkLimit)
                guard let self, self.active == id, !self.streamClosed, segment.bytes == 0, !segment.over else { return }
                self.logger.notice("firstChunk late; native voice, generator keeps warming")
                self.streamClosed = true
                segment.over = true
                self.generator.release()
                let answer = lines.first?.answer
                self.nativeAnswer = answer
                if self.qwenAnswer == answer { self.qwenAnswer = nil }
                self.recover(lines, id: id, spokenBytes: 0)
            }
        }
        generator.generate(text, onChunk: { [weak self] pcm in
            guard let self, self.active == id, !self.streamClosed else { return }
            do {
                let onStart: (() -> Void)? = segment.bytes > 0 ? nil : { [weak self] in
                    guard let self, self.active == id else { return }
                    lines.forEach { self.onLineStart?($0) }
                }
                try self.player.enqueue(pcm, onStart: onStart)
                if segment.bytes == 0 {
                    self.logger.notice("firstChunk seconds=\(Date().timeIntervalSince(started))")
                }
                segment.bytes += pcm.count
                self.hasAudio = true
            } catch {
                self.streamClosed = true
                segment.over = true
                self.generator.cancel()
                self.recover(lines, id: id, spokenBytes: segment.bytes)
            }
        }, completion: { [weak self] result in
            guard let self, self.active == id, !self.streamClosed else { return }
            self.streamClosed = true
            segment.over = true
            switch result {
            case .success where segment.bytes > 0:
                if self.joinsQueued, let following = self.queue.first, self.shouldUseQwen(for: following) {
                    let (joined, _) = self.takeJoined()
                    self.generate(joined, id: id)
                } else {
                    self.drain(id)
                }
            default:
                self.recover(lines, id: id, spokenBytes: segment.bytes)
            }
        })
    }

    private final class Segment {
        var bytes = 0
        var over = false
    }

    private static let bytesPerSecond = 48_000.0

    package static func unsaid(_ text: String, spokenSeconds: Double,
                               charactersPerSecond: Double = slowestCharactersPerSecond) -> String? {
        let sentences = SpokenReply.paced(text)
        let said = spokenSeconds * charactersPerSecond
        var end = 0.0
        for (index, sentence) in sentences.enumerated() {
            end += Double(sentence.count + 1)
            if end > said { return sentences[index...].joined(separator: " ") }
        }
        return nil
    }

    private func drain(_ id: UUID) {
        draining = true
        player.finish { [weak self] in
            guard let self, self.active == id else { return }
            self.draining = false
            self.finished(id)
        }
    }

    private func recover(_ lines: [SpokenLine], id: UUID, spokenBytes: Int) {
        let answer = lines.first?.answer
        if spokenBytes > 0 {
            let spoken = Double(spokenBytes) / Self.bytesPerSecond
            guard let rest = Self.unsaid(Self.joined(lines), spokenSeconds: spoken),
                  let answer else {
                logger.error("stream interrupted after audio; all said")
                drain(id)
                return
            }
            logger.error("stream interrupted after audio; native voice for the rest")
            nativeAnswer = answer
            if qwenAnswer == answer { qwenAnswer = nil }
            draining = false
            player.finish { [weak self] in
                guard let self, self.active == id else { return }
                self.player.stop()
                self.speakNative(lines, id: id, text: rest, reportsStart: false)
            }
        } else if hasAudio {
            logger.error("stream failed before audio; native voice after the queued audio")
            if let answer {
                nativeAnswer = answer
                if qwenAnswer == answer { qwenAnswer = nil }
            }
            player.finish { [weak self] in
                guard let self, self.active == id else { return }
                self.player.stop()
                self.speakNative(lines, id: id)
            }
        } else {
            logger.error("stream failed before audio; using native voice")
            if let answer {
                nativeAnswer = answer
                if qwenAnswer == answer { qwenAnswer = nil }
            }
            player.stop()
            speakNative(lines, id: id)
        }
    }

    private func speakNative(_ lines: [SpokenLine], id: UUID, text: String? = nil, reportsStart: Bool = true) {
        guard active == id, let first = lines.first else { return }
        nativeActive = true
        publishMute()
        let line = SpokenLine(text ?? Self.joined(lines), answer: first.answer)
        nativeLines = [line.id: reportsStart ? lines : []]
        guard native.enqueue(line: line) else { nativeLines.removeAll(); finished(id); return }
        if !native.reportsLineStarts, let lines = nativeLines.removeValue(forKey: line.id), active == id {
            lines.forEach { onLineStart?($0) }
        }
    }

    private func finished(_ id: UUID) {
        guard active == id else { return }
        active = nil
        activeText = nil
        nativeActive = false
        nativeLines.removeAll()
        publishMute()
        player.stop()
        next()
    }
}

@MainActor
package final class VoiceAudioPlayer: VoiceAudioPlaying {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
    private var pending = 0
    private var bufferedFrames = 0
    private var generation = UUID()
    private var completion: (() -> Void)?
    private var starts: [(() -> Void)?] = []
    package var onPlaybackStart: (() -> Void)?
    private let startFrames: Int
    #if os(iOS)
    private var ownsSession = false
    #endif

    #if os(macOS)
    private let echoFeeder = EchoReferenceFeeder()
    private let outputLatency = OSAllocatedUnfairLock(initialState: 0.0)
    private let renderLevel = OSAllocatedUnfairLock(initialState: Float(0))
    private var muted = false
    #endif

    package init(startFrames: Int = 15360) {
        self.startFrames = startFrames
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        #if os(macOS)
        let feeder = echoFeeder, latency = outputLatency
        let level = renderLevel
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 512, format: nil) { buffer, when in
            feeder.feed(buffer, at: when, latency: latency.withLock { $0 })
            if let channel = buffer.floatChannelData?[0] {
                let rms = PlayedVoiceLevel.write(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
                level.withLock { $0 = rms }
            }
        }
        #endif
    }

    package func enqueue(_ pcm: Data) throws { try enqueue(pcm, onStart: nil) }

    package func enqueue(_ pcm: Data, onStart: (() -> Void)?) throws { try schedule(pcm, onStart: onStart) { _ in } }

    private func schedule(_ pcm: Data, onStart: (() -> Void)?, beforeScheduling: (AVAudioPCMBuffer) -> Void) throws {
        guard !pcm.isEmpty, pcm.count % 2 == 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm.count / 2)),
              let channel = buffer.floatChannelData?[0] else { throw QwenSpeechFailure.playback }
        buffer.frameLength = buffer.frameCapacity
        pcm.withUnsafeBytes { bytes in
            for index in 0..<Int(buffer.frameLength) {
                channel[index] = Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
            }
        }
        if !engine.isRunning {
            #if os(iOS)
            if !ownsSession, !PhoneCallAudio.active {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
                try session.setActive(true, options: [])
                ownsSession = true
            }
            engine.prepare()
            do {
                try engine.start()
            } catch {
                engine.stop()
                engine.reset()
                if node.engine == nil { engine.attach(node) }
                engine.connect(node, to: engine.mainMixerNode, format: format)
                engine.prepare()
                try engine.start()
            }
            #else
            try engine.start()
            #endif
            #if os(macOS)
            let latency = engine.outputNode.presentationLatency
            outputLatency.withLock { $0 = latency }
            #endif
        }
        beforeScheduling(buffer)
        pending += 1
        bufferedFrames += Int(buffer.frameLength)
        starts.append(onStart)
        let id = generation
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == id else { return }
                self.pending -= 1
                if !self.starts.isEmpty { self.starts.removeFirst() }
                self.reportHeadStart()
                self.drain()
            }
        }
        if bufferedFrames >= startFrames { startPlayback() }
        reportHeadStart()
    }

    private func reportHeadStart() {
        guard node.isPlaying, !starts.isEmpty, let start = starts[0] else { return }
        starts[0] = nil
        start()
    }

    package func finish(completion: @escaping () -> Void) {
        self.completion = completion
        if pending > 0 { startPlayback() }
        drain()
    }

    private func startPlayback() {
        guard !node.isPlaying else { return }
        node.play()
        onPlaybackStart?()
        reportHeadStart()
    }

    private func drain() {
        #if os(macOS)
        if pending == 0 {
            renderLevel.withLock { $0 = 0 }
        }
        #endif
        guard pending == 0, let completion else { return }
        self.completion = nil
        completion()
    }

    package func stop() {
        generation = UUID()
        completion = nil
        pending = 0
        bufferedFrames = 0
        starts.removeAll()
        node.stop()
        engine.stop()
        #if os(macOS)
        renderLevel.withLock { $0 = 0 }
        #endif
    }

    package func resume() { completion = nil }

    package func setMuted(_ muted: Bool) {
        mutedNow = muted
        node.volume = volume
        #if os(macOS)
        self.muted = muted
        #endif
    }

    package func setDucked(_ ducked: Bool) {
        duckedNow = ducked
        node.volume = volume
    }

    private var mutedNow = false
    private var duckedNow = false
    private var volume: Float { mutedNow ? 0 : (duckedNow ? BargeInDuck.level : 1) }

    #if os(macOS)
    private func playerSample() -> Int? {
        guard let render = node.lastRenderTime, let time = node.playerTime(forNodeTime: render) else { return nil }
        return Int(time.sampleTime)
    }
    #endif

    package func idle() {
        #if os(iOS)
        guard ownsSession else { return }
        ownsSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}

#if os(macOS)
@MainActor
package final class MachineQwenGenerator: QwenSpeechGenerating {
    private var process: Process?
    private var writer: ChildPipeWriter?
    private var session = UUID()
    private var request: String?
    private var timeout: Task<Void, Never>?
    private var onChunk: ((Data) -> Void)?
    private var completion: ((Result<Void, Error>) -> Void)?
    private var receivedBytes = 0
    private var referenceSent = false
    private let resources: URL?
    package var executable: URL?

    package init(resources: URL? = Bundle.main.resourceURL?.appendingPathComponent("Voice")) {
        self.resources = resources
    }

    deinit {
        let writer = self.writer
        self.writer = nil
        writer?.close()
        if let process { ChildProcess.stop(process) }
    }

    package func generate(_ text: String, onChunk: @escaping (Data) -> Void,
                          completion: @escaping (Result<Void, Error>) -> Void) {
        cancel()
        let id = UUID().uuidString
        request = id
        self.onChunk = onChunk
        self.completion = completion
        receivedBytes = 0
        do {
            guard DarvisProfile.allowsEstate("qwen") else { throw QwenSpeechFailure.resources }
            guard let resources, !text.isEmpty, text.count <= 2000 else { throw QwenSpeechFailure.resources }
            if process?.isRunning != true { try start(resources) }
            var message = ["id": id, "text": text]
            if !referenceSent {
                let reference = try Data(contentsOf: resources.appendingPathComponent("clear-midhigh.wav"))
                message["reference"] = reference.base64EncodedString()
                referenceSent = true
            }
            var payload = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
            payload.append(10)
            guard payload.count <= 800_000, let writer else { throw QwenSpeechFailure.resources }
            writer.send(payload) { _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.request == id else { return }
                    self.fail()
                }
            }
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(40)) } catch { return }
                guard let self, self.request == id else { return }
                self.fail()
            }
        } catch { fail() }
    }

    private func start(_ resources: URL) throws {
        shutdown()
        let id = session
        let program = try String(contentsOf: resources.appendingPathComponent("qwen-speech.py"), encoding: .utf8)
        let process = Process() // pattern-ok:
        let machine = MachineRegistry.machine(for: .localModel)
        let python = machine?.python ?? "python3"
        if let executable {
            process.executableURL = executable
        } else if machine?.isThisMac() == true, machine?.pythonBin != nil, FileManager.default.isExecutableFile(atPath: python) {
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = ["-u", "-c", program]
        } else {
            let host = MachineRegistry.host(for: .localModel)
            guard Machine.isValidHost(host) else { throw CocoaError(.featureUnsupported) }
            process.executableURL = SSHCommand.executable
            let quoted = ShellCommand.quoted(program)
            process.arguments = SSHCommand.arguments(host: host, remote: [python + " -u -c " + quoted], connectTimeout: 5,
                                                     noTTY: true, keepAlive: true, strictHostKey: true)
        }
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        self.process = process
        self.writer = ChildPipeWriter(input.fileHandleForWriting)
        try process.run()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = Data()
            var invalid = false
            while !invalid {
                guard case .data(let part) = ChildProcess.readSome(output.fileHandleForReading, until: .distantFuture,
                                                                   stop: { !process.isRunning }) else { break }
                buffer.append(part)
                while let end = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<end])
                    buffer.removeSubrange(...end)
                    guard line.count <= 400_000 else { invalid = true; break }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.session == id else { return }
                        self.receive(line)
                    }
                }
                if buffer.count > 400_000 { invalid = true }
            }
            try? output.fileHandleForReading.close()
            ChildProcess.stop(process)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == id else { return }
                self.fail()
            }
        }
    }

    private func receive(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let event = message["event"] as? String else { fail(); return }
        if event == "ready" { return }
        guard let request, message["id"] as? String == request else { return }
        switch event {
        case "audio":
            guard let encoded = message["pcm"] as? String, let pcm = Data(base64Encoded: encoded),
                  !pcm.isEmpty, pcm.count % 2 == 0, receivedBytes + pcm.count <= 5_760_000
            else { fail(); return }
            receivedBytes += pcm.count
            onChunk?(pcm)
        case "done":
            guard receivedBytes > 0 else { fail(); return }
            let callback = completion
            clearRequest()
            callback?(.success(()))
        default:
            fail()
        }
    }

    package func cancel() {
        let wasGenerating = completion != nil
        clearRequest()
        if wasGenerating { shutdown() }
    }

    private func clearRequest() {
        timeout?.cancel()
        timeout = nil
        request = nil
        onChunk = nil
        completion = nil
    }

    private func shutdown() {
        session = UUID()
        referenceSent = false
        let writer = self.writer
        self.writer = nil
        writer?.close()
        if let process { ChildProcess.stop(process) }
        process = nil
    }

    private func fail() {
        let callback = completion
        clearRequest()
        shutdown()
        callback?(.failure(QwenSpeechFailure.generation))
    }
}

#endif

enum QwenSpeechFailure: Error { case resources, generation, playback }

package enum PlayedVoiceLevel {
    private static let last = OSAllocatedUnfairLock(initialState: (rms: Float(0), at: TimeInterval(-1)))
    package static let stale: TimeInterval = 0.25

    @discardableResult
    package static func write(_ samples: UnsafeBufferPointer<Float>, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Float {
        var sum: Float = 0
        for value in samples { sum += value * value }
        let rms = samples.isEmpty ? 0 : (sum / Float(samples.count)).squareRoot()
        last.withLock { $0 = (rms, now) }
        return rms
    }

    package static func read(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Float {
        let (rms, at) = last.withLock { $0 }
        return at >= 0 && now - at <= stale ? rms : 0
    }

    package static func reset() { last.withLock { $0 = (0, -1) } }
}
