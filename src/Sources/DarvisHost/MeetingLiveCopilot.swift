import Foundation
import DarvisCore

#if os(macOS)
import AVFoundation

public final class MeetingLiveAudioTap: @unchecked Sendable {
    public struct Chunk: Sendable {
        public let speaker: MeetingSpeaker
        public let pcm16: Data
        public let durationSeconds: Double
        public let offsetSeconds: TimeInterval
        public let voiceConfidence: Double?
    }

    public typealias Clock = @Sendable () -> TimeInterval
    public typealias VoiceVerifier = @Sendable (_ pcm16: Data) -> Double?

    public static let sampleRate: Double = 16_000
    public static let speechRMSThreshold: Float = 0.012
    public static let minVoicedSeconds: Double = 0.55
    public static let endSilenceSeconds: Double = 0.85
    public static let maxChunkSeconds: Double = 8.0

    private struct LaneState {
        var converter: AVAudioConverter?
        var inputFormat: AVAudioFormat?
        var samples: [Float] = []
        var voicedFrames = 0
        var silenceFrames = 0
        var chunkStartOffset: TimeInterval = 0
    }

    private let onChunk: @Sendable (Chunk) -> Void
    private let voiceVerifier: VoiceVerifier?
    private let clock: Clock
    private let startedAt: TimeInterval
    private let lock = NSLock()
    private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    private var lanes: [MeetingSource: LaneState] = [.mic: LaneState(), .system: LaneState()]
    private var closed = false

    public init(clock: @escaping Clock = MeetingMixer.monotonic,
                voiceVerifier: VoiceVerifier? = nil,
                onChunk: @escaping @Sendable (Chunk) -> Void) {
        self.clock = clock
        self.voiceVerifier = voiceVerifier
        self.onChunk = onChunk
        self.startedAt = clock()
    }

    public func append(_ buffer: AVAudioPCMBuffer, from source: MeetingSource) {
        let emitted: Chunk? = lock.withLock {
            guard !closed, buffer.frameLength > 0, let mono = convert(buffer, source: source) else { return nil }
            return ingest(mono, source: source, now: clock())
        }
        if let emitted { onChunk(emitted) }
    }

    public func appendMono16k(_ samples: [Float], from source: MeetingSource) {
        let emitted: Chunk? = lock.withLock {
            guard !closed, !samples.isEmpty else { return nil }
            return ingest(samples, source: source, now: clock())
        }
        if let emitted { onChunk(emitted) }
    }

    public func flushAll() {
        let flushed: [Chunk] = lock.withLock {
            guard !closed else { return [] }
            closed = true
            return MeetingSource.allCases.compactMap { finalizeLane($0) }
        }
        for chunk in flushed { onChunk(chunk) }
    }

    private func ingest(_ mono: [Float], source: MeetingSource, now: TimeInterval) -> Chunk? {
        guard var lane = lanes[source] else { return nil }
        let rms = Self.rms(mono)
        let isSpeech = rms >= Self.speechRMSThreshold
        let offset = max(0, now - startedAt)

        if lane.samples.isEmpty {
            guard isSpeech else { return nil }
            lane.chunkStartOffset = offset
        }

        lane.samples.append(contentsOf: mono)
        if isSpeech {
            lane.voicedFrames += mono.count
            lane.silenceFrames = 0
        } else {
            lane.silenceFrames += mono.count
        }

        let totalSeconds = Double(lane.samples.count) / Self.sampleRate
        let silenceSeconds = Double(lane.silenceFrames) / Self.sampleRate
        lanes[source] = lane

        if silenceSeconds >= Self.endSilenceSeconds || totalSeconds >= Self.maxChunkSeconds {
            return finalizeLane(source)
        }
        return nil
    }

    private func finalizeLane(_ source: MeetingSource) -> Chunk? {
        guard var lane = lanes[source], !lane.samples.isEmpty else { return nil }
        let voicedSeconds = Double(lane.voicedFrames) / Self.sampleRate
        let totalSeconds = Double(lane.samples.count) / Self.sampleRate
        let startOffset = lane.chunkStartOffset
        let captured = lane.samples
        lane.samples.removeAll(keepingCapacity: true)
        lane.voicedFrames = 0
        lane.silenceFrames = 0
        lanes[source] = lane

        guard voicedSeconds >= Self.minVoicedSeconds else { return nil }
        let pcm16 = Self.floatToInt16PCM(captured)
        let speaker: MeetingSpeaker = source == .mic ? .me : .other
        let confidence: Double? = (speaker == .me) ? voiceVerifier?(pcm16) : nil
        return Chunk(speaker: speaker, pcm16: pcm16, durationSeconds: totalSeconds, offsetSeconds: startOffset, voiceConfidence: confidence)
    }

    private func convert(_ buffer: AVAudioPCMBuffer, source: MeetingSource) -> [Float]? {
        if lanes[source]?.converter == nil || lanes[source]?.inputFormat != buffer.format {
            let converter = AVAudioConverter(from: buffer.format, to: outputFormat)
            converter?.downmix = true
            lanes[source]?.converter = converter
            lanes[source]?.inputFormat = buffer.format
        }
        guard let converter = lanes[source]?.converter else { return nil }
        let ratio = outputFormat.sampleRate / max(1.0, buffer.format.sampleRate)
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, state in
            if given { state.pointee = .noDataNow; return nil }
            given = true
            state.pointee = .haveData
            return buffer
        }
        guard status != .error, let ptr = out.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: ptr, count: Int(out.frameLength)))
    }

    public static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }

    public static func floatToInt16PCM(_ samples: [Float]) -> Data {
        var data = Data(count: samples.count * 2)
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: Int16.self)
            for i in 0..<samples.count {
                let clamped = max(-1.0, min(1.0, samples[i]))
                out[i] = Int16((clamped * 32767.0).rounded()).littleEndian
            }
        }
        return data
    }

    public static func wavData(pcm16: Data, sampleRate: Int = 16_000) -> Data {
        let rate = UInt32(max(8_000, sampleRate))
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = rate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let dataSize = UInt32(min(pcm16.count, Int(UInt32.max - 36)))
        let riffSize = dataSize + 36

        var header = Data(capacity: 44 + pcm16.count)
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
        }
        header.append(contentsOf: [0x52, 0x49, 0x46, 0x46])
        appendLE(riffSize)
        header.append(contentsOf: [0x57, 0x41, 0x56, 0x45])
        header.append(contentsOf: [0x66, 0x6D, 0x74, 0x20])
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(channels)
        appendLE(rate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        header.append(contentsOf: [0x64, 0x61, 0x74, 0x61])
        appendLE(dataSize)
        header.append(pcm16.prefix(Int(dataSize)))
        return header
    }
}

public actor MeetingLiveTranscriber {
    public typealias Fallback = @Sendable (_ pcm16: Data, _ sampleRate: Int) async -> String?

    private let session: URLSession
    private let defaults: UserDefaults
    private let fallback: Fallback?
    private var downUntil = Deadline(after: .zero)

    public init(defaults: UserDefaults = .standard, fallback: Fallback? = nil) {
        self.defaults = defaults
        self.fallback = fallback
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 2
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    public func transcribe(pcm16: Data, sampleRate: Int = 16_000) async -> String? {
        guard !pcm16.isEmpty else { return nil }
        if downUntil.expired, let base = CortexConfig.baseURL(defaults: defaults) {
            var req = URLRequest(url: base.appendingPathComponent("v1/stt"))
            req.httpMethod = "POST"
            req.setValue("audio/pcm", forHTTPHeaderField: "Content-Type")
            req.setValue(String(sampleRate), forHTTPHeaderField: "X-Sample-Rate")
            req.setValue("keep-alive", forHTTPHeaderField: "Connection")
            req.httpBody = pcm16
            do {
                let (data, response) = try await session.data(for: req)
                if (response as? HTTPURLResponse)?.statusCode == 200,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let text = obj["text"] as? String {
                    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    return cleaned.isEmpty ? nil : cleaned
                }
                downUntil = Deadline(seconds: 15)
            } catch {
                downUntil = Deadline(seconds: 15)
            }
        }
        guard let fallback else { return nil }
        let local = await fallback(pcm16, sampleRate)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return local.isEmpty ? nil : local
    }
}
#endif

public struct MeetingCopilotSnapshot: Equatable, Sendable {
    public var instantConfirmation: String?
    public var activeStep: String?
    public var transcript: [MeetingTranscriptLine]
    public var cards: [MeetingActionCard]
    public var proactiveEnabled: Bool
    public var isSilent: Bool
    public var saveError: String?

    public init(instantConfirmation: String? = nil,
                activeStep: String? = nil,
                transcript: [MeetingTranscriptLine] = [],
                cards: [MeetingActionCard] = [],
                proactiveEnabled: Bool = true,
                isSilent: Bool = MeetingCopilotPolicy.silentByDefault,
                saveError: String? = nil) {
        self.instantConfirmation = instantConfirmation
        self.activeStep = activeStep
        self.transcript = transcript
        self.cards = cards
        self.proactiveEnabled = proactiveEnabled
        self.isSilent = isSilent
        self.saveError = saveError
    }

    public var visibleCards: [MeetingActionCard] {
        cards.filter { $0.state != .dismissed }
    }

    public var runningCount: Int {
        visibleCards.filter { $0.state == .running }.count
    }

    public var hasActiveScreenWork: Bool {
        visibleCards.contains { $0.kind == .screenAction && $0.state == .running }
    }
}

public actor MeetingCopilotRunner {
    public typealias ResearchExecutor = @Sendable (_ query: String, _ context: String) async throws -> String
    public typealias ActionExecutor = @Sendable (_ prompt: String, _ context: String, _ onStep: @escaping @Sendable (String) async -> Void) async throws -> String
    public typealias DraftExecutor = @Sendable (_ target: MeetingDraftTarget, _ prompt: String, _ context: String) async throws -> (title: String, body: String, payload: String)
    public typealias ProactiveAnalyzer = @Sendable (_ system: String, _ input: String) async throws -> String
    public typealias Clock = @Sendable () -> Date

    private let store: MeetingCopilotStore?
    private let researchExecutor: ResearchExecutor
    private let actionExecutor: ActionExecutor?
    private let draftExecutor: DraftExecutor
    private let proactiveAnalyzer: ProactiveAnalyzer?
    private let clock: Clock
    private let onUpdate: @Sendable (MeetingCopilotSnapshot) -> Void

    private var transcript: [MeetingTranscriptLine] = []
    private var cards: [MeetingActionCard] = []
    private var instantConfirmation: String?
    private var activeStep: String?
    private var proactiveEnabled = true
    private var isSilent = MeetingCopilotPolicy.silentByDefault
    private var saveError: String?
    private var lastProactiveScanAt: Date = .distantPast
    private var charsSinceLastScan = 0
    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var proactiveScanInFlight = false
    private var stopped = false

    public init(store: MeetingCopilotStore? = nil,
                researchExecutor: @escaping ResearchExecutor,
                actionExecutor: ActionExecutor? = nil,
                draftExecutor: @escaping DraftExecutor,
                proactiveAnalyzer: ProactiveAnalyzer? = nil,
                clock: @escaping Clock = Date.init,
                onUpdate: @escaping @Sendable (MeetingCopilotSnapshot) -> Void = { _ in }) {
        self.store = store
        self.researchExecutor = researchExecutor
        self.actionExecutor = actionExecutor
        self.draftExecutor = draftExecutor
        self.proactiveAnalyzer = proactiveAnalyzer
        self.clock = clock
        self.onUpdate = onUpdate
        if let store {
            self.cards = store.load()
        }
    }

    public func snapshot() -> MeetingCopilotSnapshot {
        MeetingCopilotSnapshot(
            instantConfirmation: instantConfirmation,
            activeStep: activeStep,
            transcript: transcript,
            cards: cards,
            proactiveEnabled: proactiveEnabled,
            isSilent: isSilent,
            saveError: saveError
        )
    }

    public func setProactiveEnabled(_ enabled: Bool) {
        proactiveEnabled = enabled
        publish()
    }

    public func submitDirectCommand(_ rawText: String) {
        guard !stopped, let cue = MeetingCueDetector.parseDirectCommand(rawText) else { return }
        handleCue(cue, trigger: .directInput, sourceText: cue.prompt)
    }

    public func cancelActiveScreenWork() {
        var changed = false
        for index in cards.indices where cards[index].kind == .screenAction && cards[index].state == .running {
            let id = cards[index].id
            activeTasks.removeValue(forKey: id)?.cancel()
            cards[index].state = .failed
            cards[index].liveStep = nil
            cards[index].body = "화면 실행을 멈췄어요."
            cards[index].updatedAt = clock()
            changed = true
        }
        activeStep = nil
        if changed { persistAndPublish() } else { publish() }
    }

    public func ingest(_ rawLine: MeetingTranscriptLine) {
        guard !stopped else { return }
        let cleanedText = SecretText.redact(rawLine.text).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedText.isEmpty else { return }
        let line = MeetingTranscriptLine(
            id: rawLine.id,
            timestamp: rawLine.timestamp,
            offsetSeconds: rawLine.offsetSeconds,
            speaker: rawLine.speaker,
            text: cleanedText,
            voiceConfidence: rawLine.voiceConfidence
        )
        transcript.append(line)
        if transcript.count > 80 { transcript.removeFirst(transcript.count - 80) }
        charsSinceLastScan += cleanedText.count

        if let cue = MeetingCueDetector.detect(line) {
            handleCue(cue, trigger: .explicitCue, sourceText: line.text)
            return
        }

        publish()

        maybeRunProactiveScan()
    }

    @discardableResult
    public func approveDraft(id: UUID, execute: @Sendable (MeetingActionCard) async -> Bool) async -> Bool {
        guard let index = cards.firstIndex(where: { $0.id == id }), cards[index].canApprove else { return false }
        let card = cards[index]
        let ok = await execute(card)
        guard let latestIndex = cards.firstIndex(where: { $0.id == id }) else { return false }
        if ok {
            cards[latestIndex].state = .approved
            cards[latestIndex].updatedAt = clock()
            persistAndPublish()
        }
        return ok
    }

    public func dismiss(id: UUID) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        activeTasks.removeValue(forKey: id)?.cancel()
        cards[index].state = .dismissed
        cards[index].updatedAt = clock()
        persistAndPublish()
    }

    public func stop() {
        stopped = true
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()
        persist()
        publish()
    }

    public func waitForIdle() async {
        while !activeTasks.isEmpty {
            let tasks = Array(activeTasks.values)
            for task in tasks { await task.value }
        }
    }

    private func handleCue(_ cue: MeetingExplicitCue, trigger: MeetingActionTrigger, sourceText: String) {
        let now = clock()
        instantConfirmation = cue.confirmationLine
        if cue.kind == .screenAction {
            activeStep = cue.confirmationLine
        }
        let card = MeetingActionCard(
            createdAt: now,
            updatedAt: now,
            kind: cue.kind,
            state: .running,
            trigger: trigger,
            title: cue.topic,
            confirmationLine: cue.confirmationLine,
            body: "",
            draftTarget: cue.draftTarget,
            draftPayload: nil,
            sourceSnippet: String(sourceText.prefix(120)),
            dedupeKey: MeetingCopilotPolicy.normalizeDedupeKey(cue.topic),
            liveStep: cue.kind == .screenAction ? "화면 작업 준비 중" : nil
        )
        insertCard(card)
        let context = recentContextString()
        launchWorker(for: card.id) { [weak self, researchExecutor, actionExecutor, draftExecutor] in
            do {
                switch cue.kind {
                case .draft:
                    let target = cue.draftTarget ?? .task
                    let draft = try await draftExecutor(target, cue.prompt, context)
                    await self?.completeDraft(id: card.id, title: draft.title, body: draft.body, payload: draft.payload)
                case .screenAction:
                    let answer: String
                    if let actionExecutor {
                        let runner = self
                        answer = try await actionExecutor(cue.prompt, context) { step in
                            await runner?.updateLiveStep(id: card.id, step: step)
                        }
                    } else {
                        answer = try await researchExecutor(cue.prompt, context)
                    }
                    await self?.completeCard(id: card.id, body: answer)
                default:
                    let answer = try await researchExecutor(cue.prompt, context)
                    await self?.completeCard(id: card.id, body: answer)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await self?.failCard(id: card.id, reason: error.localizedDescription)
            }
        }
    }

    private func updateLiveStep(id: UUID, step: String) {
        let safe = SecretText.redact(step).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safe.isEmpty, let index = cards.firstIndex(where: { $0.id == id }), cards[index].state == .running else { return }
        cards[index].liveStep = safe
        cards[index].updatedAt = clock()
        activeStep = safe
        publish()
    }

    private func maybeRunProactiveScan() {
        guard proactiveEnabled,
              !proactiveScanInFlight,
              let proactiveAnalyzer,
              activeTasks.count < MeetingCopilotPolicy.maxConcurrentWorkers,
              charsSinceLastScan >= MeetingCopilotPolicy.minimumNewCharactersForProactive else { return }
        let now = clock()
        guard now.timeIntervalSince(lastProactiveScanAt) >= MeetingCopilotPolicy.proactiveCooldownSeconds else { return }

        lastProactiveScanAt = now
        charsSinceLastScan = 0
        proactiveScanInFlight = true

        let window = Array(transcript.suffix(MeetingCopilotPolicy.rollingWindowLines))
        let existingTitles = cards.filter { $0.state != .dismissed }.map(\.title)
        let input = MeetingCopilotPrompt.proactiveInput(lines: window, existingTitles: existingTitles)
        let scanID = UUID()

        let task = Task { [weak self] in
            if let raw = try? await proactiveAnalyzer(MeetingCopilotPrompt.proactiveSystem, input),
               !Task.isCancelled {
                let suggestions = MeetingCopilotPrompt.parseProactive(raw)
                await self?.applyProactiveSuggestions(suggestions)
            }
            await self?.finishProactiveScan(taskID: scanID)
        }
        activeTasks[scanID] = task
    }

    private func finishProactiveScan(taskID: UUID) {
        proactiveScanInFlight = false
        activeTasks.removeValue(forKey: taskID)
    }

    private func applyProactiveSuggestions(_ suggestions: [MeetingCopilotPrompt.ProactiveSuggestion]) {
        guard !stopped, !suggestions.isEmpty else { return }
        let now = clock()
        let context = recentContextString()
        for item in suggestions {
            let dedupeKey = MeetingCopilotPolicy.normalizeDedupeKey(item.title)
            guard !MeetingCopilotPolicy.isDuplicate(dedupeKey: dedupeKey, existing: cards) else { continue }
            let needsWork = item.needsLookup && !(item.lookupQuery ?? "").isEmpty && activeTasks.count < MeetingCopilotPolicy.maxConcurrentWorkers
            let initialState: MeetingActionState = needsWork ? .running : .ready
            let card = MeetingActionCard(
                createdAt: now,
                updatedAt: now,
                kind: item.kind,
                state: initialState,
                trigger: .proactive,
                title: item.title,
                confirmationLine: "\(item.kind.label) · \(item.title)",
                body: item.body,
                draftTarget: item.draftTarget,
                draftPayload: item.draftPayload,
                sourceSnippet: item.sourceSnippet,
                dedupeKey: dedupeKey
            )
            insertCard(card)

            if needsWork, let query = item.lookupQuery {
                launchWorker(for: card.id) { [weak self, researchExecutor] in
                    do {
                        let answer = try await researchExecutor(query, context)
                        await self?.completeCard(id: card.id, body: answer)
                    } catch {
                        guard !Task.isCancelled else { return }
                        await self?.completeCardKeepingExisting(id: card.id, fallbackError: error.localizedDescription)
                    }
                }
            }
        }
    }

    private func insertCard(_ card: MeetingActionCard) {
        cards.insert(card, at: 0)
        if cards.count > MeetingCopilotPolicy.maxCards {
            cards.removeLast(cards.count - MeetingCopilotPolicy.maxCards)
        }
        persistAndPublish()
    }

    private func launchWorker(for cardID: UUID, work: @escaping @Sendable () async -> Void) {
        let task = Task { [weak self] in
            await work()
            await self?.clearTask(cardID)
        }
        activeTasks[cardID] = task
    }

    private func clearTask(_ id: UUID) {
        activeTasks.removeValue(forKey: id)
    }

    private func completeCard(id: UUID, body: String) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        let safe = SecretText.redact(body).text.trimmingCharacters(in: .whitespacesAndNewlines)
        cards[index].body = safe.isEmpty ? "관련 내용을 찾지 못했어요." : safe
        cards[index].state = .ready
        cards[index].liveStep = nil
        cards[index].updatedAt = clock()
        refreshActiveStep()
        persistAndPublish()
    }

    private func completeCardKeepingExisting(id: UUID, fallbackError: String) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[index].liveStep = nil
        if cards[index].body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            cards[index].body = fallbackError
            cards[index].state = .failed
        } else {
            cards[index].state = .ready
        }
        cards[index].updatedAt = clock()
        refreshActiveStep()
        persistAndPublish()
    }

    private func completeDraft(id: UUID, title: String, body: String, payload: String) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        let safeTitle = SecretText.redact(title).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBody = SecretText.redact(body).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let safePayload = SecretText.redact(payload).text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !safeTitle.isEmpty { cards[index].title = String(safeTitle.prefix(40)) }
        cards[index].body = safeBody
        cards[index].draftPayload = safePayload.isEmpty ? safeBody : safePayload
        cards[index].liveStep = nil
        cards[index].state = .ready
        cards[index].updatedAt = clock()
        refreshActiveStep()
        persistAndPublish()
    }

    private func failCard(id: UUID, reason: String) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[index].body = SecretText.redact(reason).text
        cards[index].state = .failed
        cards[index].liveStep = nil
        cards[index].updatedAt = clock()
        refreshActiveStep()
        persistAndPublish()
    }

    private func refreshActiveStep() {
        activeStep = cards.first(where: { $0.kind == .screenAction && $0.state == .running })?.liveStep
    }

    private func recentContextString() -> String {
        transcript.suffix(12).map { "[\($0.speaker.label)] \($0.text)" }.joined(separator: "\n")
    }

    private func persist() {
        guard let store else { return }
        do {
            try store.save(cards)
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func persistAndPublish() {
        persist()
        publish()
    }

    private func publish() {
        onUpdate(snapshot())
    }
}
