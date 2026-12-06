import Foundation
import DarvisCore

@MainActor
package enum PhoneCallAudio {
    package static var active = false
}

@MainActor
package protocol PhoneSegmentTranscribing: AnyObject {
    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void)
    func cancel()
}

@MainActor
package final class ScriptedSegmentTranscriber: PhoneSegmentTranscribing {
    private var lines: [String]
    private let delay: Duration
    private var generation = 0
    package init(lines: [String], delay: Duration = .milliseconds(400)) { self.lines = lines; self.delay = delay }
    package func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {
        let current = generation
        let text = lines.isEmpty ? "" : lines.removeFirst()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.delay ?? .zero)
            guard let self, current == self.generation else { return }
            completion(.success(text))
        }
    }
    package func cancel() { generation += 1 }
}

#if os(iOS)
import AVFoundation
import Speech
import Observation
import OSLog

@MainActor
package final class PhoneSegmentTranscriber: PhoneSegmentTranscribing {
    private var task: SFSpeechRecognitionTask?
    private var generation = 0
    package init() {}

    package func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {
        cancel()
        let current = generation
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: PhonePrefs.speechLocale())),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            completion(.failure(PhoneCallFailure.recognizer)); return
        }
        let request = SFSpeechURLRecognitionRequest(url: audio)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self, current == self.generation else { return }
                if let result, result.isFinal { self.task = nil; completion(.success(result.bestTranscription.formattedString)); return }
                if let error { self.task = nil; completion(.failure(error)) }
            }
        }
    }

    package func cancel() {
        generation += 1
        task?.cancel()
        task = nil
    }
}

package enum PhoneCallFailure: LocalizedError {
    case recognizer, microphone, permission
    package var errorDescription: String? {
        switch self {
        case .recognizer: return "이 iPhone 음성 인식 없음"
        case .microphone: return "마이크 사용 실패"
        case .permission: return "마이크·음성 인식 권한 없음 · 설정 → Darvis"
        }
    }
}

@MainActor @Observable
package final class PhoneCallListener {
    package private(set) var hearing = false
    package private(set) var transcribing = false
    package private(set) var running = false
    package private(set) var muted = false
    package private(set) var interrupted = false
    package private(set) var isOpen = false
    package private(set) var lastError: String?
    package private(set) var voiceProcessing: Bool?

    @ObservationIgnored package var onUtterance: ((HandsFreeUtterance) -> Void)?
    @ObservationIgnored package var onBargeIn: (() -> UUID?)?
    @ObservationIgnored package var onBargeInSettled: ((UUID, Bool) -> Void)?
    @ObservationIgnored package var onBargeInSustained: ((UUID) -> Void)?
    @ObservationIgnored private var segmentBargeIn: UUID?
    @ObservationIgnored package var isSpeaking: () -> Bool = { false }
    @ObservationIgnored package var spokenDuring: (Date, Date) -> [String] = { _, _ in [] }
    @ObservationIgnored package var lastSpokenQuestion: () -> (text: String, endedAt: Date)? = { nil }
    @ObservationIgnored package var currentApproval: () -> UUID? = { nil }
    @ObservationIgnored package var onTrace: ((String, String?) -> Void)?
    @ObservationIgnored package var fileSource: HandsFreeFileSource?
    @ObservationIgnored package var detectorConfig = VoiceActivityDetector.Config()
    @ObservationIgnored package var writeSegment: @Sendable (AVAudioFile, AVAudioPCMBuffer) throws -> Void = { try $0.write(from: $1) }

    @ObservationIgnored private let transcriber: PhoneSegmentTranscribing
    @ObservationIgnored private var capture: PhoneCallCapture?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var routeObserver: NSObjectProtocol?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored package private(set) var engineRun = 0
    @ObservationIgnored private var queue = SegmentQueue<HandsFreeListenerSegment>()
    @ObservationIgnored private var deadlineTask: Task<Void, Never>?
    @ObservationIgnored private var segmentStartedAt: Date?
    @ObservationIgnored private var segmentApproval: UUID?
    @ObservationIgnored private var segmentDigest: String?
    @ObservationIgnored private var segmentTask: UUID?
    @ObservationIgnored private var timeline = ApprovalTimeline()
    @ObservationIgnored package var liveShown: (() -> ShownApproval?)?
    @ObservationIgnored private let log = Logger(subsystem: "app.darvis", category: "PhoneCall")

    @ObservationIgnored package let grace = TurnGraceJoiner()

    package init(transcriber: PhoneSegmentTranscribing) {
        self.transcriber = transcriber
        grace.emit = { [weak self] line in self?.onUtterance?(line) }
        grace.onTrace = { [weak self] event, detail in self?.onTrace?(event, detail) }
    }

    package static let recognizerFailed = "음성 인식 실패"

    private var runningNotice: Bool {
        lastError == SegmentQueue<HandsFreeListenerSegment>.dropNotice || lastError == Self.recognizerFailed
            || lastError == PhoneCallFailure.recognizer.localizedDescription
    }

    private func showNotice(_ notice: String) {
        if lastError == nil || runningNotice { lastError = notice }
    }

    package var pauseLine: String? {
        let notice = runningNotice
        if let lastError, !notice, !running, !muted { return lastError }
        if interrupted { return "다른 통화 중 · 끝나면 다시 듣기" }
        if muted { return "마이크 꺼짐 · 마이크 켜기로 다시 듣기" }
        if notice, running { return lastError }
        return nil
    }

    package func open() async {
        guard !isOpen else { return }
        isOpen = true
        if fileSource == nil {
            let mic = await AVAudioApplication.requestRecordPermission()
            let speech = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
            guard isOpen else { return }
            guard mic, speech else { lastError = PhoneCallFailure.permission.localizedDescription; return }
        }
        configureSession()
        observeSession()
        startEngine()
    }

    package func close() {
        guard isOpen else { return }
        isOpen = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        stopEngine()
        cancelPending()
        fileSource?.finish()
        if PhoneCallAudio.active {
            PhoneCallAudio.active = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    package func setMuted(_ on: Bool) {
        guard on != muted else { return }
        muted = on
        onTrace?(on ? "muted" : "unmuted", nil)
        if on { stopEngine(); cancelPending() } else if isOpen, !interrupted { startEngine() }
    }

    package func noteApproval(_ shown: ShownApproval?) {
        timeline.note(shown?.approvalID, digest: shown?.digest, task: shown?.taskID, at: HandsFreeClock.now())
    }

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .voiceChat,
                                    options: [.defaultToSpeaker, .allowBluetoothHFP, .allowBluetoothA2DP])
            try session.setActive(true, options: [])
            PhoneCallAudio.active = true
        } catch {
            log.error("call session failed: \(error.localizedDescription, privacy: .public)")
            lastError = "오디오 켜기 실패"
        }
    }

    private func observeSession() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            MainActor.assumeIsolated { self?.interruption(type) }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild("media services reset", session: true) }
        })
    }

    private func interruption(_ type: AVAudioSession.InterruptionType?) {
        switch type {
        case .began:
            interrupted = true
            onTrace?("interrupted", nil)
            stopEngine(); cancelPending()
        case .ended:
            interrupted = false
            onTrace?("interruption ended", nil)
            rebuild("interruption ended", session: true)
        default: break
        }
    }

    private func rebuild(_ why: String, session: Bool) {
        guard isOpen else { return }
        log.notice("call rebuild: \(why, privacy: .public)")
        onTrace?("call rebuild", why)
        stopEngine(); cancelPending()
        if session { configureSession() }
        if !muted, !interrupted { startEngine() }
    }

    private func startEngine() {
        guard capture == nil, isOpen, !muted, !interrupted else { return }
        let capture = PhoneCallCapture(config: detectorConfig, source: fileSource)
        capture.writeSegment = writeSegment
        capture.isSpeaking = { [weak self] in MainActor.assumeIsolated { self?.isSpeaking() ?? false } }
        let run = engineRun + 1
        capture.onEvent = { [weak self] event in Task { @MainActor [weak self] in Self.deliver(event, run: run, to: self) } }
        do {
            voiceProcessing = try capture.start()
            engineRun = run
            self.capture = capture
            running = true
            lastError = nil
            engineStartedAt = Date()
            if fileSource == nil {
                routeObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: capture.engineObject,
                                                                       queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.configurationChanged() }
                }
            }
            onTrace?("engine on", fileSource != nil ? "file" : "microphone, voice processing \(voiceProcessing == true)")
        } catch {
            capture.stop()
            running = false
            lastError = PhoneCallFailure.microphone.localizedDescription
            onTrace?("engine failed", error.localizedDescription)
        }
    }

    package func configurationChanged() {
        let arrival = configurationWait.changed(startedAt: engineStartedAt, isRunning: { [weak self] in self?.capture?.isRunning == true }) { [weak self] verdict in
            guard let self else { return }
            switch verdict {
            case .restart: self.rebuild("route change", session: false)
            case .ignoredStillRunning:
                self.log.notice("call route change in the warm-up ignored: engine still running")
                self.onTrace?("route change ignored", "engine still running")
            }
        }
        if arrival != .restartNow {
            onTrace?("route change deferred", arrival == .joined ? "joined" : String(format: "%.2f s after engine on", Date().timeIntervalSince(engineStartedAt)))
        }
    }

    @ObservationIgnored private let configurationWait = ConfigurationChangeWait()
    @ObservationIgnored package var engineStartedAt = Date.distantPast
    package var deferredConfiguration: Task<Void, Never>? { configurationWait.pending }

    private func stopEngine() {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
        configurationWait.cancel()
        engineRun += 1
        guard let capture else { return }
        capture.stop()
        self.capture = nil
        running = false
        hearing = false
        MicLevel.shared.reset()
        onTrace?("engine off", nil)
    }

    private func cancelPending() {
        generation += 1
        grace.discard(reason: "pause")
        transcriber.cancel()
        deadlineTask?.cancel(); deadlineTask = nil
        for segment in queue.cancelAll() { discard(segment) }
        transcribing = false
        segmentStartedAt = nil
        settleBargeIn(segmentBargeIn, words: false)
        segmentBargeIn = nil
    }

    package func receive(_ event: PhoneCallCapture.Event, run: Int) {
        guard run == engineRun else {
            Self.discard(event)
            onTrace?("stale event", nil)
            return
        }
        handle(event)
    }

    package static func deliver(_ event: PhoneCallCapture.Event, run: Int, to listener: PhoneCallListener?) {
        guard let listener else { discard(event); return }
        listener.receive(event, run: run)
    }

    private static func discard(_ event: PhoneCallCapture.Event) {
        if case .segment(let url, _) = event { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    private func handle(_ event: PhoneCallCapture.Event) {
        switch event {
        case .started(let bargeIn, let audioStart):
            hearing = true
            onTrace?("segment start", bargeIn ? "barge-in" : nil)
            segmentStartedAt = Date().addingTimeInterval(-max(0, HandsFreeClock.now() - audioStart)) // pattern-ok:
            segmentApproval = timeline.approval(at: audioStart)
            segmentDigest = timeline.digest(at: audioStart)
            segmentTask = timeline.task(at: audioStart)
            let noted = segmentTask.flatMap { task in segmentApproval.flatMap { ShownApproval(taskID: task, approvalID: $0, digest: segmentDigest) } }
            if noted == nil || noted != liveShown?() { segmentApproval = nil; segmentDigest = nil; segmentTask = nil }
            settleBargeIn(segmentBargeIn, words: false)
            segmentBargeIn = bargeIn ? onBargeIn?() ?? nil : nil
            if let started = segmentStartedAt {
                grace.endSilence = detectorConfig.endSilence
                grace.segmentStarted(at: started)
            }
        case .dropped:
            hearing = false
            onTrace?("segment dropped", "short")
            grace.segmentEndedEmpty(startedAt: segmentStartedAt)
            settleBargeIn(segmentBargeIn, words: false)
            segmentBargeIn = nil
        case .sustained:
            if let id = segmentBargeIn { onTrace?("barge-in sustained", nil); onBargeInSustained?(id) }
        case .segment(let url, let voiced):
            hearing = false
            onTrace?("segment end", String(format: "voiced %.2f s", voiced))
            guard running else {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                settleBargeIn(segmentBargeIn, words: false)
                segmentBargeIn = nil
                return
            }
            let started = segmentStartedAt ?? Date().addingTimeInterval(-60) // pattern-ok:
            let segment = HandsFreeListenerSegment(url: url, spoken: spokenDuring(started, Date()), approvalID: segmentApproval,
                                                   approvalDigest: segmentDigest, approvalTask: segmentTask, startedAt: segmentStartedAt ?? .distantPast, voiced: voiced, bargeIn: segmentBargeIn)
            for dropped in queue.append(segment, endedAt: segment.endedAt) { drop(dropped) }
            segmentStartedAt = nil; segmentApproval = nil; segmentDigest = nil; segmentTask = nil; segmentBargeIn = nil
            PhoneHaptics.play(.listenEnd)
            transcribeNext()
        case .failed(let message):
            lastError = message
            onTrace?("capture failed", message)
            settleBargeIn(segmentBargeIn, words: false)
            segmentBargeIn = nil
            stopEngine()
        }
    }

    private func transcribeNext() {
        guard !transcribing, running, !queue.isEmpty else { return }
        let (next, dropped) = queue.next(now: Date())
        for segment in dropped { drop(segment) }
        guard let segment = next else { return }
        let current = generation
        transcribing = true
        transcriber.transcribe(segment.url) { [weak self] result in
            try? FileManager.default.removeItem(at: segment.url.deletingLastPathComponent())
            guard let self, current == self.generation, self.queue.active?.url == segment.url else { return }
            self.transcribing = false
            self.queue.finishActive()
            self.deadlineTask?.cancel(); self.deadlineTask = nil
            switch result {
            case .success(let text):
                if self.runningNotice { self.lastError = nil }
                self.onTrace?("transcript", text)
                self.deliver(text, segment: segment)
            case .failure(let error):
                self.showNotice((error as? PhoneCallFailure)?.localizedDescription ?? Self.recognizerFailed)
                self.onTrace?("recognizer failed", error.localizedDescription)
                self.grace.segmentEndedEmpty(startedAt: segment.startedAt)
                self.settleBargeIn(segment.bargeIn, words: false)
            }
            self.transcribeNext()
        }
        guard current == generation, queue.active?.url == segment.url else { return }
        let deadline = SegmentQueue<HandsFreeListenerSegment>.transcribeDeadline
        deadlineTask?.cancel()
        deadlineTask = Task { [weak self] in
            do { try await Task.sleep(for: deadline) } catch { return }
            guard let self, current == self.generation, self.queue.active?.url == segment.url else { return }
            self.transcriber.cancel()
            self.queue.finishActive()
            self.deadlineTask = nil
            self.drop(segment)
            self.transcribing = false
            self.transcribeNext()
        }
    }

    private func discard(_ segment: HandsFreeListenerSegment) {
        try? FileManager.default.removeItem(at: segment.url.deletingLastPathComponent())
        settleBargeIn(segment.bargeIn, words: false)
    }

    private func drop(_ segment: HandsFreeListenerSegment) {
        discard(segment)
        grace.segmentEndedEmpty(startedAt: segment.startedAt)
        onTrace?("segment dropped", "queue")
        showNotice(SegmentQueue<HandsFreeListenerSegment>.dropNotice)
    }

    private func deliver(_ text: String, segment: HandsFreeListenerSegment) {
        var sent = false
        defer { settleBargeIn(segment.bargeIn, words: sent) }
        defer { if !sent { grace.segmentEndedEmpty(startedAt: segment.startedAt) } }
        guard isOpen, !muted, !interrupted else { return }
        let answering = segment.approvalID != nil && segment.approvalID == currentApproval()
            && segment.voiced >= SpokenApprovalGate.minimumVoiced
        let question = lastSpokenQuestion()
        let replying = CallShortAnswer.expectsAnswer(lastSpoken: question?.text, spokenEndedAt: question?.endedAt,
                                                     segmentStartedAt: segment.startedAt, voiced: segment.voiced)
        switch HandsFreeFilter.verdict(text, recentSpoken: segment.spoken, expectsAnswer: answering || replying) {
        case .drop(let reason): onTrace?("drop", reason)
        case .send(let words):
            onTrace?("heard", words)
            sent = true
            grace.endSilence = detectorConfig.endSilence
            grace.utterance(HandsFreeUtterance(text: words, approvalID: segment.approvalID, approvalDigest: segment.approvalDigest,
                                               approvalTask: segment.approvalTask, startedAt: segment.startedAt, voiced: segment.voiced,
                                               endedAt: segment.endedAt))
        }
    }

    private func settleBargeIn(_ id: UUID?, words: Bool) {
        if let id { onBargeInSettled?(id, words) }
    }
}

package struct HandsFreeListenerSegment {
    let url: URL
    let spoken: [String]
    let approvalID: UUID?
    var approvalDigest: String? = nil
    var approvalTask: UUID? = nil
    let startedAt: Date
    let voiced: Double
    var bargeIn: UUID? = nil
    var endedAt = Date()
}

package final class PhoneCallCapture: @unchecked Sendable {
    package enum Event: Sendable {
        case started(bargeIn: Bool, audioStart: Double)
        case dropped
        case segment(URL, voiced: Double)
        case failed(String)
        case sustained
    }

    var onEvent: (@Sendable (Event) -> Void)?
    var isSpeaking: (@Sendable () -> Bool)?
    var writeSegment: @Sendable (AVAudioFile, AVAudioPCMBuffer) throws -> Void = { try $0.write(from: $1) }
    private var writeFailed = false
    static let recordingFailed = "녹음 실패"
    private var engine: AVAudioEngine?
    var engineObject: AnyObject? { engine }
    var isRunning: Bool { source?.isAttached ?? engine?.isRunning ?? false }
    private let lock = NSLock()
    private var detector: VoiceActivityDetector
    private var preroll: [AVAudioPCMBuffer] = []
    private var prerollFrames = 0
    private var file: AVAudioFile?
    private var fileURL: URL?
    private var speakingCache = false
    private var speakingCheckedAt: TimeInterval = 0
    private let source: HandsFreeFileSource?

    init(config: VoiceActivityDetector.Config, source: HandsFreeFileSource?) {
        detector = VoiceActivityDetector(config: config)
        self.source = source
    }

    func start() throws -> Bool {
        if let source {
            source.attach { [weak self] buffer, when in self?.receive(buffer, at: when) }
            return false
        }
        for enableProcessing in [true, false] {
            let engine = AVAudioEngine()
            let input = engine.inputNode
            var processing = false
            if enableProcessing {
                processing = (try? input.setVoiceProcessingEnabled(true)) != nil && input.isVoiceProcessingEnabled
            }
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                if processing { try? input.setVoiceProcessingEnabled(false) }
                continue
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, when in self?.receive(buffer, at: when) }
            self.engine = engine
            engine.prepare()
            do {
                try engine.start()
                return processing
            } catch {
                stop()
                if !enableProcessing { throw error }
            }
        }
        throw PhoneCallFailure.microphone
    }

    func stop() {
        lock.withLock {
            file = nil
            if let fileURL { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
            fileURL = nil
            preroll.removeAll(); prerollFrames = 0
            detector.reset()
        }
        if let source { source.detach(); return }
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if engine.inputNode.isVoiceProcessingEnabled { try? engine.inputNode.setVoiceProcessingEnabled(false) }
        self.engine = nil
    }

    private func receive(_ raw: AVAudioPCMBuffer, at when: AVAudioTime) {
        let bufferStart = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : HandsFreeClock.now()
        guard let buffer = Self.mono(raw), let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        MicLevel.shared.feed(buffer)
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for index in 0..<count { sum += samples[index] * samples[index] }
        let rms = Double((sum / Float(count)).squareRoot())
        let duration = Double(count) / buffer.format.sampleRate
        let now = ProcessInfo.processInfo.systemUptime
        if now - speakingCheckedAt > 0.1 {
            speakingCheckedAt = now
            let check = isSpeaking
            DispatchQueue.main.async { [weak self] in
                let speaking = check?() ?? false
                self?.lock.withLock { self?.speakingCache = speaking }
            }
        }
        var events: [Event] = []
        lock.withLock {
            switch detector.feed(level: VoiceActivityDetector.decibels(rms: rms), duration: duration, speaking: speakingCache) {
            case .none:
                if detector.inSpeech { write(buffer) } else { keepPreroll(buffer) }
            case .started(let bargeIn):
                let audioStart = bufferStart + duration - detector.onsetLead
                openFile(format: buffer.format)
                for old in preroll { write(old) }
                preroll.removeAll(); prerollFrames = 0
                write(buffer)
                events.append(.started(bargeIn: bargeIn, audioStart: audioStart))
            case .ended(let voiced, _, _):
                write(buffer)
                file = nil
                if let url = fileURL, !writeFailed { events.append(.segment(url, voiced: voiced)); fileURL = nil }
            case .dropped:
                file = nil
                if let url = fileURL { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                fileURL = nil
                events.append(.dropped)
            }
            if detector.takeSustained() { events.append(.sustained) }
            if writeFailed {
                writeFailed = false
                file = nil
                if let fileURL { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
                fileURL = nil
                detector.reset()
                events.append(.failed(Self.recordingFailed))
            }
        }
        for event in events { onEvent?(event) }
    }

    static func mono(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let format = buffer.format
        guard let source = buffer.floatChannelData?[0] else { return nil }
        if format.channelCount == 1, !format.isInterleaved { return copy(buffer) }
        guard let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let target = mono.floatChannelData?[0] else { return nil }
        let frames = Int(buffer.frameLength), stride = buffer.stride
        for index in 0..<frames { target[index] = source[index * stride] }
        mono.frameLength = buffer.frameLength
        return mono
    }

    private func keepPreroll(_ buffer: AVAudioPCMBuffer) {
        preroll.append(buffer)
        prerollFrames += Int(buffer.frameLength)
        let limit = Int(buffer.format.sampleRate * 0.4)
        while prerollFrames > limit, let first = preroll.first {
            prerollFrames -= Int(first.frameLength)
            preroll.removeFirst()
        }
    }

    private func openFile(format: AVAudioFormat) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-phone-call-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let url = directory.appendingPathComponent("segment.caf")
            file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            fileURL = url
        } catch {
            file = nil; fileURL = nil
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        guard let file, !writeFailed else { return }
        do { try writeSegment(file, buffer) } catch { writeFailed = true }
    }

    static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength),
              let source = buffer.floatChannelData, let target = copy.floatChannelData else { return nil }
        copy.frameLength = buffer.frameLength
        target[0].update(from: source[0], count: Int(buffer.frameLength))
        return copy
    }
}
#endif
