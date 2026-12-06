#if os(macOS)
import Foundation
import AVFoundation
import Speech
import Observation
import OSLog
import DarvisCore

@MainActor
package final class MicrophoneArbiter {
    package static let shared = MicrophoneArbiter()
    package private(set) var claims: Set<String> = []
    nonisolated package static let recordingOwners: Set<String> = ["thought", "meeting", "redline"]
    nonisolated package static func isRecording(_ claims: Set<String>) -> Bool { !claims.isDisjoint(with: recordingOwners) }
    private var observers: [UUID: (Set<String>) -> Void] = [:]

    package func claim(_ owner: String) {
        guard !claims.contains(owner) else { return }
        claims.insert(owner)
        notify()
    }

    package func release(_ owner: String) {
        guard claims.remove(owner) != nil else { return }
        notify()
    }

    @discardableResult
    package func observe(_ observer: @escaping (Set<String>) -> Void) -> UUID {
        let id = UUID()
        observers[id] = observer
        return id
    }

    package func stopObserving(_ id: UUID) { observers.removeValue(forKey: id) }

    private func notify() { for observer in observers.values { observer(claims) } }
}

@MainActor
package protocol HandsFreeTranscribing: AnyObject {
    func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void)
    func cancel()
}

extension RemoteWhisperTranscriber: HandsFreeTranscribing {}

package enum HandsFreeFailure: LocalizedError {
    case recognizer, microphone
    package var errorDescription: String? {
        switch self {
        case .recognizer: return "이 Mac 음성 인식 없음"
        case .microphone: return "사용 가능한 마이크 없음"
        }
    }
}

@MainActor @Observable
package final class HandsFreeListener {
    package private(set) var conditions = HandsFreeConditions()
    package struct OpenSegment: Equatable {
        package let startedAt: Date
        package let approval: UUID?
        package var approvalDigest: String? = nil
        package var approvalTask: UUID? = nil
        package let bargeIn: UUID?
        package var selection: CallJobSelection? = nil
    }
    package private(set) var openSegment: OpenSegment?
    package var hearing: Bool { openSegment != nil }
    private struct Recognition { let url: URL; let transcriber: any HandsFreeTranscribing }
    private var recognition: Recognition?
    package var transcribing: Bool { recognition != nil }
    package var activeSegment: URL? { recognition?.url }
    package var running: Bool { capture != nil }
    @ObservationIgnored package private(set) var engineRun = 0
    package private(set) var voiceProcessing: Bool?
    package private(set) var lastDrop: String?
    package private(set) var lastError: String?
    private var errorLine: (text: String, clearsOnTranscript: Bool)?
    package private(set) var generation = 0

    package struct Segment {
        package let url: URL
        package let spoken: [String]
        package let approvalID: UUID?
        package let approvalDigest: String?
        package let approvalTask: UUID?
        package let startedAt: Date
        package let voiced: Double
        package let bargeIn: UUID?
        package let endedAt: Date
        package let selection: CallJobSelection?
        package init(url: URL, spoken: [String], approvalID: UUID? = nil, approvalDigest: String? = nil, approvalTask: UUID? = nil,
                     startedAt: Date = Date(), voiced: Double = 1, bargeIn: UUID? = nil, endedAt: Date = Date(),
                     selection: CallJobSelection? = nil) {
            self.url = url; self.spoken = spoken; self.approvalID = approvalID; self.approvalDigest = approvalDigest
            self.approvalTask = approvalTask
            self.startedAt = startedAt; self.voiced = voiced
            self.bargeIn = bargeIn; self.endedAt = endedAt; self.selection = selection
        }
    }

    @ObservationIgnored package var onUtterance: ((HandsFreeUtterance) -> Void)?
    @ObservationIgnored package var onBargeIn: (() -> UUID?)?
    @ObservationIgnored package var onBargeInSettled: ((UUID, Bool) -> Void)?
    @ObservationIgnored package var onBargeInSustained: ((UUID) -> Void)?
    @ObservationIgnored package var isSpeaking: () -> Bool = { false }
    @ObservationIgnored package var spokenDuring: (Date, Date) -> [String] = { _, _ in [] }
    @ObservationIgnored package var lastSpokenQuestion: () -> (text: String, endedAt: Date)? = { nil }
    @ObservationIgnored package var currentApproval: () -> UUID? = { nil }
    @ObservationIgnored package var currentCallJobSelection: () -> CallJobSelection? = { nil }
    @ObservationIgnored package var usesOnDeviceRecognition: () -> Bool = { false }
    @ObservationIgnored private let transcriber: () -> any HandsFreeTranscribing
    @ObservationIgnored private let inputAvailable: () -> Bool
    @ObservationIgnored private let permission: () -> Bool
    @ObservationIgnored private let speechPermission: () -> SFSpeechRecognizerAuthorizationStatus
    private var capture: HandsFreeCapture?
    @ObservationIgnored private var configurationObserver: NSObjectProtocol?
    @ObservationIgnored package var engineStartedAt = Date.distantPast
    @ObservationIgnored package var transcribeDeadline = SegmentQueue<Segment>.transcribeDeadline
    @ObservationIgnored private var queue = SegmentQueue<Segment>()
    @ObservationIgnored private var deadlineTask: Task<Void, Never>?
    package var segmentQueue: [Segment] { queue.waiting }
    @ObservationIgnored private var arbiterObservation: UUID?
    @ObservationIgnored private let log = Logger(subsystem: "app.darvis", category: "HandsFree")
    @ObservationIgnored package var detectorConfig = VoiceActivityDetector.Config()
    @ObservationIgnored package let grace = TurnGraceJoiner()

    package init(transcriber: @escaping () -> any HandsFreeTranscribing,
                 inputAvailable: @escaping () -> Bool = HandsFreeListener.defaultInputAvailable,
                 permission: @escaping () -> Bool = { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized },
                 speechPermission: @escaping () -> SFSpeechRecognizerAuthorizationStatus = { SFSpeechRecognizer.authorizationStatus() }) {
        self.transcriber = transcriber
        self.inputAvailable = inputAvailable
        self.permission = permission
        self.speechPermission = speechPermission
        grace.emit = { [weak self] line in self?.onUtterance?(line) }
        grace.onTrace = { [weak self] event, detail in self?.onTrace?(event, detail) }
        arbiterObservation = MicrophoneArbiter.shared.observe { [weak self] claims in
            self?.update { $0.pushToTalk = claims.contains("talk"); $0.thoughtRecording = MicrophoneArbiter.isRecording(claims); $0.textGrabbing = claims.contains("text-grab") }
        }
    }

    package nonisolated static func defaultInputAvailable() -> Bool {
        AVCaptureDevice.default(for: .audio) != nil
    }

    package var pause: HandsFreeConditions.Pause? { conditions.pause }

    package var stateLine: String? {
        if let pause, pause != .closed { return pause.line }
        return errorLine?.text
    }

    private func fail(_ message: String, line: String, clearsOnTranscript: Bool) {
        lastError = message
        if errorLine?.clearsOnTranscript == false, clearsOnTranscript { return }
        errorLine = (line, clearsOnTranscript)
    }

    package func update(_ change: (inout HandsFreeConditions) -> Void) {
        var next = conditions
        change(&next)
        guard next != conditions else { return }
        let before = conditions.pause
        conditions = next
        if let onTrace, before != next.pause { onTrace("listening", next.pause.map { String(describing: $0) } ?? "on") }
        reevaluate()
    }

    @ObservationIgnored package var fileSource: HandsFreeFileSource?
    @ObservationIgnored package var segmentOpener: HandsFreeSegmentOpener?
    @ObservationIgnored package var onTrace: ((String, String?) -> Void)?

    package func open() {
        update {
            $0.windowOpen = true; $0.mic = .live
            $0.hasInputDevice = inputAvailable(); $0.microphoneAllowed = permission()
            $0.speechAllowed = speechAllowedNow()
            $0.pushToTalk = MicrophoneArbiter.shared.claims.contains("talk")
            $0.thoughtRecording = MicrophoneArbiter.isRecording(MicrophoneArbiter.shared.claims); $0.textGrabbing = MicrophoneArbiter.shared.claims.contains("text-grab")
        }
        if !conditions.microphoneAllowed, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            Task { [weak self] in
                let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                self?.update { $0.microphoneAllowed = allowed }
            }
        }
        if usesOnDeviceRecognition(), speechPermission() == .notDetermined {
            Task { [weak self] in
                let status = await withCheckedContinuation { continuation in
                    SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
                }
                self?.update { $0.speechAllowed = status == .authorized }
            }
        }
    }

    private func speechAllowedNow() -> Bool {
        guard usesOnDeviceRecognition() else { return true }
        let status = speechPermission()
        return status == .authorized || status == .notDetermined
    }

    package func close() {
        configurationWait.cancel()
        update { $0.windowOpen = false }
        cancelPending()
    }

    package func refreshDevice() {
        update { $0.hasInputDevice = inputAvailable(); $0.microphoneAllowed = permission(); $0.speechAllowed = speechAllowedNow() }
    }

    private func reevaluate() {
        if conditions.pause == nil { startEngine() } else { stopEngine(); cancelPending() }
    }

    private func cancelPending() {
        generation += 1
        grace.discard(reason: "pause")
        recognition?.transcriber.cancel()
        recognition = nil
        deadlineTask?.cancel(); deadlineTask = nil
        for segment in queue.cancelAll() { discard(segment) }
        endOpenSegment()
    }

    package var voiceRising: Bool { capture?.voiceRising ?? false }

    package var pendingVoiceStarts: [Date] {
        var starts = queue.waiting.map(\.startedAt)
        if let active = queue.active?.startedAt { starts.append(active) }
        if let open = openSegment?.startedAt { starts.append(open) }
        if let held = grace.heldStartedAt { starts.append(held) }
        return starts
    }

    @ObservationIgnored package var engineEnabled = true

    package static var usesAppleVoiceProcessing: Bool { HandsFreeCapture.usesAppleVoiceProcessing }

    @ObservationIgnored private var routeMonitor: EchoRouteMonitor?
    package private(set) var echoRoute: EchoOutputRoute = .speakers
    @ObservationIgnored package var echoBypassForMeasurement = false {
        didSet { capture?.setCancelling(!echoBypassForMeasurement && echoRoute == .speakers) }
    }

    private func startEngine() {
        guard engineEnabled, capture == nil else { return }
        let capture = HandsFreeCapture(config: detectorConfig, source: fileSource, opener: segmentOpener ?? HandsFreeCapture.openAudioFile)
        if routeMonitor == nil {
            routeMonitor = EchoRouteMonitor { [weak self] route in
                self?.echoRoute = route
                self?.capture?.setCancelling(route == .speakers && self?.echoBypassForMeasurement != true)
            }
        }
        echoRoute = routeMonitor?.route ?? .speakers
        capture.setCancelling(echoRoute == .speakers && !echoBypassForMeasurement)
        capture.isSpeaking = { [weak self] in MainActor.assumeIsolated { self?.isSpeaking() ?? false } }
        let run = engineRun + 1
        capture.onEvent = { [weak self] event in
            Task { @MainActor [weak self] in self?.receive(event, run: run) }
        }
        do {
            voiceProcessing = try capture.start()
            engineRun = run
            self.capture = capture
            lastError = nil; errorLine = nil
            engineStartedAt = Date()
            configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: capture.engineObject,
                                                                           queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.configurationChanged() }
            }
            log.notice("hands-free engine on, voice processing \(self.voiceProcessing == true, privacy: .public)")
            onTrace?("engine on", fileSource != nil ? "file" : "microphone")
        } catch {
            capture.stop()
            fail(error.localizedDescription, line: "녹음 실패", clearsOnTranscript: false)
            update { $0.hasInputDevice = false }
        }
    }

    private func stopEngine() {
        routeMonitor?.stop(); routeMonitor = nil
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        engineRun += 1
        endOpenSegment()
        guard let capture else { return }
        capture.stop()
        self.capture = nil
        MicLevel.shared.reset()
        onTrace?("engine off", nil)
    }

    package func configurationChanged() {
        configurationWait.changed(startedAt: engineStartedAt, isRunning: { [weak self] in self?.capture?.isRunning == true }) { [weak self] verdict in
            guard let self else { return }
            switch verdict {
            case .restart: self.restartAfterConfigurationChange()
            case .ignoredStillRunning: self.log.notice("hands-free input configuration changed in the warm-up; engine still running, kept")
            }
        }
    }

    @ObservationIgnored private let configurationWait = ConfigurationChangeWait()
    package var deferredConfiguration: Task<Void, Never>? { configurationWait.pending }

    private func restartAfterConfigurationChange() {
        log.notice("hands-free input configuration changed; restarting")
        stopEngine()
        cancelPending()
        conditions.hasInputDevice = inputAvailable()
        reevaluate()
    }

    package func receive(_ event: HandsFreeCaptureEvent, run: Int) {
        guard run == engineRun else {
            if case .segment(let url, _) = event { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            onTrace?("stale event", nil)
            return
        }
        switch event {
        case .started(let bargeIn, let audioStart):
            audioStarted(at: audioStart, bargeIn: bargeIn)
        case .dropped:
            lastDrop = "short"
            onTrace?("segment dropped", "short")
            grace.segmentEndedEmpty(startedAt: openSegment?.startedAt)
            endOpenSegment()
        case .segment(let url, let voiced):
            let open = openSegment
            openSegment = nil
            onTrace?("segment end", String(format: "voiced %.2f s", voiced))
            guard conditions.pause == nil else {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                grace.segmentEndedEmpty(startedAt: open?.startedAt)
                settleBargeIn(open?.bargeIn, words: false)
                return
            }
            let started = open?.startedAt ?? Date().addingTimeInterval(-60) // pattern-ok:
            enqueue(Segment(url: url, spoken: spokenDuring(started, Date()), approvalID: open?.approval,
                            approvalDigest: open?.approvalDigest, approvalTask: open?.approvalTask,
                            startedAt: open?.startedAt ?? .distantPast, voiced: voiced, bargeIn: open?.bargeIn,
                            selection: open?.selection))
        case .sustained:
            if let id = openSegment?.bargeIn { onTrace?("barge-in sustained", nil); onBargeInSustained?(id) }
        case .failed(let message):
            fail(message, line: "녹음 실패", clearsOnTranscript: false)
            onTrace?("capture failed", message)
            stopEngine()
        }
    }

    package func audioStarted(at audioStart: Double, bargeIn: Bool) {
        onTrace?("segment start", bargeIn ? "barge-in" : nil)
        endOpenSegment()
        var approval = approvalTimeline.approval(at: audioStart), digest = approvalTimeline.digest(at: audioStart)
        var task = approvalTimeline.task(at: audioStart)
        if let liveShown {
            let noted = task.flatMap { task in approval.flatMap { ShownApproval(taskID: task, approvalID: $0, digest: digest) } }
            if noted == nil || noted != liveShown() { approval = nil; digest = nil; task = nil }
        }
        openSegment = OpenSegment(startedAt: Date().addingTimeInterval(-max(0, HandsFreeClock.now() - audioStart)), // pattern-ok:
                                  approval: approval,
                                  approvalDigest: digest,
                                  approvalTask: task,
                                  bargeIn: bargeIn ? onBargeIn?() ?? nil : nil,
                                  selection: currentCallJobSelection())
        if let started = openSegment?.startedAt {
            grace.endSilence = detectorConfig.endSilence
            grace.segmentStarted(at: started)
        }
    }

    private func endOpenSegment() {
        let open = openSegment
        openSegment = nil
        settleBargeIn(open?.bargeIn, words: false)
    }

    @ObservationIgnored package private(set) var approvalTimeline = ApprovalTimeline()
    @ObservationIgnored package var liveShown: (() -> ShownApproval?)?

    package func noteApproval(_ id: UUID?, digest: String? = nil, task: UUID? = nil, at time: Double = HandsFreeClock.now()) {
        approvalTimeline.note(id, digest: digest, task: task, at: time)
    }

    package func noteShown(_ shown: ShownApproval?, at time: Double = HandsFreeClock.now()) {
        noteApproval(shown?.approvalID, digest: shown?.digest, task: shown?.taskID, at: time)
    }

    package func enqueue(_ segment: Segment) {
        for dropped in queue.append(segment, endedAt: segment.endedAt) { drop(dropped) }
        transcribeNext()
    }

    private func transcribeNext() {
        guard !transcribing, conditions.pause == nil, !queue.isEmpty else { return }
        let (next, dropped) = queue.next(now: Date())
        for segment in dropped { drop(segment) }
        guard let segment = next else { return }
        let current = generation
        let recognizer = transcriber()
        recognition = Recognition(url: segment.url, transcriber: recognizer)
        recognizer.transcribe(segment.url) { [weak self] result in
            try? FileManager.default.removeItem(at: segment.url.deletingLastPathComponent())
            guard let self, current == self.generation, self.activeSegment == segment.url else { return }
            self.recognition = nil
            self.queue.finishActive()
            self.deadlineTask?.cancel(); self.deadlineTask = nil
            switch result {
            case .success(let text):
                if self.errorLine?.clearsOnTranscript == true, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.lastError = nil; self.errorLine = nil
                }
                self.onTrace?("transcript", text)
                self.deliver(text, segment: segment, generation: current)
            case .failure(let error):
                self.fail(error.localizedDescription, line: "알아듣기 실패", clearsOnTranscript: true)
                self.onTrace?("recognizer failed", error.localizedDescription)
                self.grace.segmentEndedEmpty(startedAt: segment.startedAt)
                self.settleBargeIn(segment.bargeIn, words: false)
            }
            self.transcribeNext()
        }
        guard current == generation, activeSegment == segment.url else { return }
        let deadline = transcribeDeadline
        deadlineTask?.cancel()
        deadlineTask = Task { [weak self] in
            do { try await Task.sleep(for: deadline) } catch { return }
            guard let self, current == self.generation, self.activeSegment == segment.url else { return }
            recognizer.cancel()
            self.recognition = nil
            self.queue.finishActive()
            self.deadlineTask = nil
            self.drop(segment)
            self.transcribeNext()
        }
    }

    private func discard(_ segment: Segment) {
        try? FileManager.default.removeItem(at: segment.url.deletingLastPathComponent())
        settleBargeIn(segment.bargeIn, words: false)
    }

    private func drop(_ segment: Segment) {
        discard(segment)
        grace.segmentEndedEmpty(startedAt: segment.startedAt)
        onTrace?("segment dropped", "queue")
        fail(SegmentQueue<Segment>.dropNotice, line: SegmentQueue<Segment>.dropNotice, clearsOnTranscript: true)
    }

    package func deliver(_ text: String, segment: Segment, generation recorded: Int? = nil) {
        var sent = false
        defer { settleBargeIn(segment.bargeIn, words: sent) }
        defer { if !sent { grace.segmentEndedEmpty(startedAt: segment.startedAt) } }
        guard conditions.windowOpen else { lastDrop = "closed"; return }
        guard conditions.pause == nil else { lastDrop = "paused"; return }
        if let recorded, recorded != generation { lastDrop = "stale"; return }
        let answering = segment.approvalID != nil && segment.approvalID == currentApproval()
            && segment.voiced >= SpokenApprovalGate.minimumVoiced
        let question = lastSpokenQuestion()
        let replying = CallShortAnswer.expectsAnswer(lastSpoken: question?.text, spokenEndedAt: question?.endedAt,
                                                     segmentStartedAt: segment.startedAt, voiced: segment.voiced)
        switch HandsFreeFilter.verdict(text, recentSpoken: segment.spoken, expectsAnswer: answering || replying) {
        case .drop(let reason): lastDrop = reason; log.notice("hands-free drop: \(reason, privacy: .public)"); onTrace?("drop", reason)
        case .send(let words):
            lastDrop = nil
            onTrace?("send", words)
            sent = true
            grace.endSilence = detectorConfig.endSilence
            grace.utterance(HandsFreeUtterance(text: words, approvalID: segment.approvalID,
                                               approvalDigest: segment.approvalDigest, approvalTask: segment.approvalTask,
                                               startedAt: segment.startedAt, voiced: segment.voiced, endedAt: segment.endedAt,
                                               selection: segment.selection))
        }
    }

    private func settleBargeIn(_ id: UUID?, words: Bool) {
        if let id { onBargeInSettled?(id, words) }
    }
}

package enum HandsFreeAudio {
    package static func mono(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let format = buffer.format
        if format.channelCount == 1, !format.isInterleaved { return buffer }
        guard let source = buffer.floatChannelData?[0],
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let target = mono.floatChannelData?[0] else { return nil }
        let frames = Int(buffer.frameLength), stride = buffer.stride
        for index in 0..<frames { target[index] = source[index * stride] }
        mono.frameLength = buffer.frameLength
        return mono
    }
}

package enum HandsFreeCaptureEvent: Sendable {
    case started(bargeIn: Bool, audioStart: Double)
    case dropped
    case segment(URL, voiced: Double)
    case failed(String)
    case sustained
}

package protocol HandsFreeSegmentFile: AnyObject { func write(from buffer: AVAudioPCMBuffer) throws }
extension AVAudioFile: HandsFreeSegmentFile {}
package typealias HandsFreeSegmentOpener = @Sendable (URL, AVAudioFormat) throws -> any HandsFreeSegmentFile

package final class HandsFreeCapture: @unchecked Sendable {
    package typealias Event = HandsFreeCaptureEvent

    package var onEvent: (@Sendable (Event) -> Void)?
    var isSpeaking: (@Sendable () -> Bool)?
    private let engine = AVAudioEngine()
    var engineObject: AnyObject { engine }
    var isRunning: Bool { source?.isAttached ?? engine.isRunning }
    private let lock = NSLock()
    private var detector: VoiceActivityDetector
    private var preroll: [Float] = []
    private var prerollHead = 0
    private var prerollLengths: [Int32] = []
    private var prerollFrames = 0
    private var prerollFormat: AVAudioFormat?
    private var file: (any HandsFreeSegmentFile)?
    private let opener: HandsFreeSegmentOpener
    private var fileURL: URL?
    private var writeFailure: String?
    private var hasTap = false
    private var speakingCache = false
    private var speakingCheckedAt: TimeInterval = 0

    static let usesAppleVoiceProcessing = false
    private let pipeline = CallEchoPipeline(persistent: true)

    var voiceRising: Bool { lock.withLock { detector.isRising } }

    private let source: HandsFreeFileSource?

    package init(config: VoiceActivityDetector.Config, source: HandsFreeFileSource? = nil, opener: @escaping HandsFreeSegmentOpener = openAudioFile) {
        detector = VoiceActivityDetector(config: config)
        self.source = source
        self.opener = opener
    }

    package static let openAudioFile: HandsFreeSegmentOpener = { url, format in
        try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    }

    func setCancelling(_ on: Bool) { lock.withLock { pipeline.cancelling = on } }

    func start() throws -> Bool {
        if let source {
            source.attach { [weak self] buffer, when in self?.receive(buffer, at: when) }
            return false
        }
        guard AVCaptureDevice.default(for: .audio) != nil else { throw HandsFreeFailure.microphone }
        let input = engine.inputNode
        if input.isVoiceProcessingEnabled { try? input.setVoiceProcessingEnabled(false) }
        let processing = input.isVoiceProcessingEnabled
        let format = input.outputFormat(forBus: 0)
        let hardware = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, hardware.sampleRate > 0, hardware.channelCount > 0 else {
            if processing { try? input.setVoiceProcessingEnabled(false) }
            throw HandsFreeFailure.microphone
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, when in self?.receive(buffer, at: when) }
        hasTap = true
        engine.prepare()
        do { try engine.start() } catch { stop(); throw error }
        return processing
    }

    package func stop() {
        lock.withLock {
            file = nil
            if let fileURL { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }
            fileURL = nil
            prerollLengths.removeAll(keepingCapacity: true); prerollFrames = 0
            detector.reset()
        }
        if let source { source.detach(); return }
        if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
        engine.stop()
        if engine.inputNode.isVoiceProcessingEnabled { try? engine.inputNode.setVoiceProcessingEnabled(false) }
    }

    package func receive(_ raw: AVAudioPCMBuffer, at when: AVAudioTime) {
        let captureStart = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : HandsFreeClock.now() - 1
        guard let buffer = lock.withLock({ pipeline.process(raw, host: captureStart) }) else { return }
        let bufferStart = captureStart + Double(raw.frameLength) / raw.format.sampleRate - Double(buffer.frameLength) / buffer.format.sampleRate
        guard let buffer = HandsFreeAudio.mono(buffer) else { return }
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for index in 0..<count { sum += samples[index] * samples[index] }
        MicLevel.shared.feed(rms: (sum / Float(count)).squareRoot())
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
            let event = detector.feed(level: VoiceActivityDetector.decibels(rms: rms), duration: duration, speaking: speakingCache)
            switch event {
            case .none:
                if detector.inSpeech { write(buffer) } else { keepPreroll(buffer) }
            case .started(let bargeIn):
                let audioStart = bufferStart + duration - detector.onsetLead
                if let failure = openFile(format: buffer.format) { events.append(.failed(failure)); break }
                writePreroll()
                write(buffer)
                events.append(.started(bargeIn: bargeIn, audioStart: audioStart))
            case .ended(let voiced, _, _):
                write(buffer)
                file = nil
                if writeFailure == nil, let url = fileURL { events.append(.segment(url, voiced: voiced)); fileURL = nil }
            case .dropped:
                file = nil
                if let url = fileURL { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                fileURL = nil
                events.append(.dropped)
            }
            if detector.takeSustained() { events.append(.sustained) }
            if let failure = writeFailure {
                writeFailure = nil; file = nil
                if let url = fileURL { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                fileURL = nil
                events.append(.failed(failure))
            }
        }
        for event in events { onEvent?(event) }
    }

    private func keepPreroll(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?[0] else { return }
        let limit = Int(buffer.format.sampleRate * 0.4)
        if preroll.count != limit || prerollFormat != buffer.format {
            preroll = [Float](repeating: 0, count: limit)
            prerollHead = 0; prerollLengths.removeAll(keepingCapacity: true); prerollFrames = 0
            prerollFormat = buffer.format
        }
        let count = Int(buffer.frameLength)
        guard limit > 0 else { return }
        var from = samples + max(0, count - limit), remaining = min(count, limit)
        preroll.withUnsafeMutableBufferPointer { ring in
            while remaining > 0 {
                let run = min(remaining, limit - prerollHead)
                (ring.baseAddress! + prerollHead).update(from: from, count: run)
                prerollHead = (prerollHead + run) % limit
                from += run; remaining -= run
            }
        }
        prerollLengths.append(Int32(count))
        prerollFrames += count
        var dropped = 0
        while prerollFrames > limit, dropped < prerollLengths.count {
            prerollFrames -= Int(prerollLengths[dropped])
            dropped += 1
        }
        if dropped > 0 { prerollLengths.removeFirst(dropped) }
    }

    private func writePreroll() {
        defer { prerollLengths.removeAll(keepingCapacity: true); prerollFrames = 0 }
        guard prerollFrames > 0, let format = prerollFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(prerollFrames)),
              let target = buffer.floatChannelData?[0] else { return }
        let limit = preroll.count
        let first = (prerollHead - prerollFrames + limit) % limit
        let run = min(prerollFrames, limit - first)
        preroll.withUnsafeBufferPointer { ring in
            target.update(from: ring.baseAddress! + first, count: run)
            if prerollFrames > run { (target + run).update(from: ring.baseAddress!, count: prerollFrames - run) }
        }
        buffer.frameLength = AVAudioFrameCount(prerollFrames)
        write(buffer)
    }

    private func openFile(format: AVAudioFormat) -> String? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-call-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let url = directory.appendingPathComponent("segment.caf")
            file = try opener(url, format)
            fileURL = url
            return nil
        } catch {
            file = nil; fileURL = nil
            try? FileManager.default.removeItem(at: directory)
            return error.localizedDescription
        }
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        do { try file?.write(from: buffer) } catch { writeFailure = writeFailure ?? error.localizedDescription }
    }
}
#endif

import Foundation
import DarvisCore

package struct HandsFreeUtterance: Sendable, Equatable {
    package let text: String
    package let approvalID: UUID?
    package let approvalDigest: String?
    package let approvalTask: UUID?
    package let startedAt: Date
    package let voiced: Double
    package let endedAt: Date
    package let selection: CallJobSelection?
    package init(text: String, approvalID: UUID?, approvalDigest: String? = nil, approvalTask: UUID? = nil, startedAt: Date,
                 voiced: Double, endedAt: Date = Date(), selection: CallJobSelection? = nil) {
        self.text = text; self.approvalID = approvalID; self.approvalDigest = approvalDigest; self.approvalTask = approvalTask
        self.startedAt = startedAt; self.voiced = voiced; self.endedAt = endedAt
        self.selection = selection
    }
    package var recordedPair: ShownApproval? {
        guard let approvalTask, let approvalID else { return nil }
        return ShownApproval(taskID: approvalTask, approvalID: approvalID, digest: approvalDigest)
    }
}

#if os(macOS) || os(iOS)
#if os(iOS)
import AVFoundation
#endif
package enum HandsFreeClock {
    package static func now() -> Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
}
#endif
