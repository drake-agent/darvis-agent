import AppKit
import AVFoundation
import Carbon
import Speech
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor @Observable
final class ThoughtCenter {
    static let shared = ThoughtCenter()
    static let maxSeconds: Double = 3_600
    static let segmentSeconds: Double = 30

    private(set) var records: [ThoughtRecord] = []
    private struct Recording {
        let id: UUID
        let startedAt: Date
        let recorder: ThoughtRecorder?
        let deadline: Task<Void, Never>?
        var meeting: MeetingRecorder? = nil
        var isMeeting = false
    }
    private var recording: Recording?
    var recordingID: UUID? { recording?.id }
    var recordingStartedAt: Date? { recording?.startedAt }
    var isRecordingMeeting: Bool { recording?.isMeeting == true }
    private(set) var isStartingMeeting = false
    var screenRecordingRefused = false
    @ObservationIgnored private var askedScreenAccess = false
    private(set) var savedSeconds: Double = 0
    var selectedID: UUID?
    private(set) var notice: String?
    private(set) var processing: Set<UUID> = []
    private(set) var player: ThoughtPlayer?
    private(set) var liveCopilot = MeetingCopilotSnapshot()
    private(set) var copilotRevision = 0

    @ObservationIgnored private var store: ThoughtStore?
    @ObservationIgnored private weak var model: DarvisViewModel?
    @ObservationIgnored private weak var panel: NotchPanelController?
    @ObservationIgnored private var writer: ThoughtOrganizer.Writer?
    @ObservationIgnored private var meetingResearcher: MeetingCopilotRunner.ResearchExecutor?
    @ObservationIgnored private var meetingActionExecutor: MeetingCopilotRunner.ActionExecutor?
    @ObservationIgnored private var stopScreenWork: () -> Void = {}
    @ObservationIgnored private var interruptTalk: () -> Void = {}
    @ObservationIgnored private var noticeClear: Task<Void, Never>?
    @ObservationIgnored private var copilotRunner: MeetingCopilotRunner?
    @ObservationIgnored private var copilotTap: MeetingLiveAudioTap?
    @ObservationIgnored private let copilotTranscriber = MeetingLiveTranscriber(fallback: { pcm, rate in
        await ThoughtCenter.localMeetingChunkTranscribe(pcm16: pcm, sampleRate: rate)
    })
    @ObservationIgnored private var copilotSTTTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var measuredDurations: [UUID: [Double]] = [:]
    @ObservationIgnored private var unsaved: [UUID: ThoughtRecord] = [:]

    var isRecording: Bool { recording != nil }
    var meetingEngine: String { Self.engineName(ModelPreferences.current.speech) }
    var isAvailable: Bool { store != nil }

    func configure(base: URL, model: DarvisViewModel, panel: NotchPanelController, writer: ThoughtOrganizer.Writer?,
                   meetingResearcher: MeetingCopilotRunner.ResearchExecutor? = nil,
                   meetingActionExecutor: MeetingCopilotRunner.ActionExecutor? = nil,
                   stopScreenWork: @escaping () -> Void = {},
                   interruptTalk: @escaping () -> Void) {
        let store = ThoughtStore(base: base)
        self.store = store
        self.model = model
        self.panel = panel
        self.writer = writer
        self.meetingResearcher = meetingResearcher
        self.meetingActionExecutor = meetingActionExecutor
        self.stopScreenWork = stopScreenWork
        self.interruptTalk = interruptTalk
        try? FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        store.recoverInterrupted(durationOf: ThoughtAudio.duration)
        for var record in store.all() where record.status.isWorking {
            record.status = record.transcript == nil ? .transcribeFailed : .organizeFailed
            record.error = "Darvis 꺼짐 · 작업 멈춤 · 다시 시도"
            if !store.saveReporting(&record) { say(Self.unsavedNotice(record)) }
            keep(record)
        }
        reload()
        HostThoughts.bind(base: base)
        model.onThoughtRecord = { [weak self] in self?.toggle() }
        panel.onStopThought = { [weak self] in self?.stop() }
        panel.onOpenThought = { [weak self] id in self?.open(id) }
    }

    func reload() {
        var byID = Dictionary(uniqueKeysWithValues: (store?.all() ?? []).map { ($0.id, $0) })
        for (id, record) in unsaved { byID[id] = record }
        records = byID.values.sorted { $0.startedAt > $1.startedAt }
    }

    private func keep(_ record: ThoughtRecord) {
        if record.saveError != nil { unsaved[record.id] = record } else { unsaved[record.id] = nil }
    }

    static func unsavedNotice(_ record: ThoughtRecord) -> String {
        "\(record.saveError ?? "저장하지 못했어요") Darvis를 끄면 저장하지 못한 내용은 사라져요."
    }

    func toggle() { if isRecording { stop() } else { start() } }

    func start() {
        guard let store, let model, !isRecording, !isStartingMeeting else { return }
        interruptTalk()
        guard !model.isListening, !model.isPreparingSpeech, !model.isFinishingSpeech else {
            say("말하는 중에는 생각 녹음을 시작할 수 없어요. 말하기가 끝난 뒤 다시 눌러 주세요.")
            return
        }
        guard !model.isRedlining else { say("리드라인 중 · 생각 녹음 시작 불가"); return }
        if model.isSpeaking { model.stopSpeaking() }
        Task { [weak self] in
            guard await ThoughtRecorder.permission() else {
                self?.say("시스템 설정에서 Darvis의 마이크를 허용해 주세요.")
                return
            }
            self?.begin(store: store)
        }
    }

    private func begin(store: ThoughtStore) {
        guard let model, !isRecording, !model.isListening, !model.isPreparingSpeech, !model.isRedlining else { return }
        let record: ThoughtRecord
        do { record = try store.create() } catch { say("녹음 폴더 만들기 실패 · \(error.localizedDescription)"); return }
        let id = record.id
        let recorder = ThoughtRecorder()
        MicrophoneArbiter.shared.claim("thought")
        do {
            try recorder.start(directory: store.folder(id), segmentSeconds: Self.segmentSeconds, maxSeconds: Self.maxSeconds,
                               onSegment: { [weak self] names, seconds in
                                   Task { @MainActor in self?.saved(id: id, segments: names, seconds: seconds) }
                               },
                               onLimit: { [weak self] in Task { @MainActor in self?.stop(reason: "limit", id: id) } },
                               onFailure: { [weak self] error in
                                   Task { @MainActor in
                                       self?.stop(reason: "failed", id: id,
                                                  problem: "녹음 저장에 실패해 멈췄어요(\(error.localizedDescription)). 그때까지의 소리로 정리해요.")
                                   }
                               },
                               onDeviceChange: { [weak self] in
                                   Task { @MainActor in
                                       self?.stop(reason: "device", id: id, problem: "입력 장치가 바뀌어 녹음을 멈췄어요. 그때까지의 소리로 정리해요.")
                                   }
                               })
        } catch {
            MicrophoneArbiter.shared.release("thought")
            try? FileManager.default.removeItem(at: store.folder(id))
            say(error.localizedDescription)
            return
        }
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxSeconds + 5))
            guard !Task.isCancelled else { return }
            self?.stop(reason: "limit", id: id)
        }
        recording = Recording(id: id, startedAt: record.startedAt, recorder: recorder, deadline: deadline)
        savedSeconds = 0
        selectedID = id
        model.isRecordingThought = true
        panel?.setThoughtRecording(id, startedAt: record.startedAt)
        reload()
        DarvisAnnouncer.announce("생각 녹음을 시작했어요")
    }

    func startMeeting(consent: Bool, engine: String) {
        guard consent, let store, let model, !isRecording, !isStartingMeeting else { return }
        interruptTalk()
        guard !model.isListening, !model.isPreparingSpeech, !model.isFinishingSpeech else {
            say("말하는 중 · 회의 녹음 시작 불가")
            return
        }
        guard !model.isRedlining else { say("리드라인 중 · 회의 녹음 시작 불가"); return }
        if model.isSpeaking { model.stopSpeaking() }
        guard SystemAudioSource.permitted else {
            screenRecordingRefused = true
            if !askedScreenAccess { askedScreenAccess = true; _ = CGRequestScreenCaptureAccess() }
            return
        }
        screenRecordingRefused = false
        isStartingMeeting = true
        Task { [weak self] in
            guard await ThoughtRecorder.permission() else {
                self?.isStartingMeeting = false
                self?.say("마이크 권한 필요 · 시스템 설정 → 개인정보 보호 및 보안 → 마이크")
                return
            }
            await self?.beginMeeting(store: store, consent: consent, engine: engine)
        }
    }

    func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") else { return }
        NSWorkspace.shared.open(url)
    }

    private func beginMeeting(store: ThoughtStore, consent: Bool, engine: String) async {
        defer { isStartingMeeting = false }
        guard let model, !isRecording, !model.isListening, !model.isPreparingSpeech, !model.isRedlining else { return }
        let record: ThoughtRecord
        do { record = try MeetingStart.create(store: store, consent: consent, engine: engine) } catch {
            say("녹음 폴더 만들기 실패 · \(error.localizedDescription)")
            return
        }
        let id = record.id
        let recorder = MeetingRecorder()
        let copilot = makeMeetingCopilot(recordID: id, folder: store.folder(id))
        let tap = MeetingLiveAudioTap { [weak self] chunk in
            Task { @MainActor [weak self] in
                self?.handleLiveMeetingChunk(chunk, runner: copilot)
            }
        }
        MicrophoneArbiter.shared.claim("meeting")
        do {
            try await recorder.start(directory: store.folder(id), segmentSeconds: Self.segmentSeconds, maxSeconds: MeetingStart.maxSeconds,
                                     onSegment: { [weak self] names, seconds in
                                         Task { @MainActor in self?.saved(id: id, segments: names, seconds: seconds) }
                                     },
                                     onLimit: { [weak self] in Task { @MainActor in self?.stop(reason: "limit", id: id) } },
                                     onFailure: { [weak self] error in
                                         Task { @MainActor in
                                             self?.stop(reason: "failed", id: id, problem: "녹음 저장 실패 · \(error.localizedDescription) · 그때까지 소리로 정리")
                                         }
                                     },
                                     onDeviceChange: { [weak self] in
                                         Task { @MainActor in self?.stop(reason: "device", id: id, problem: "입력 장치 바뀜 · 그때까지 소리로 정리") }
                                     },
                                     onSystemStopped: { [weak self] _ in
                                         Task { @MainActor in self?.systemAudioStopped(id: id) }
                                     },
                                     onLiveBuffer: { buffer, source in
                                         tap.append(buffer, from: source)
                                     })
        } catch {
            MicrophoneArbiter.shared.release("meeting")
            Task { await copilot.stop() }
            try? FileManager.default.removeItem(at: store.folder(id))
            say("회의 녹음 시작 실패 · \(error.localizedDescription)")
            return
        }
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(MeetingStart.maxSeconds + 5))
            guard !Task.isCancelled else { return }
            self?.stop(reason: "limit", id: id)
        }
        copilotRunner = copilot
        copilotTap = tap
        liveCopilot = MeetingCopilotSnapshot()
        recording = Recording(id: id, startedAt: record.startedAt, recorder: nil, deadline: deadline, meeting: recorder, isMeeting: true)
        savedSeconds = 0
        selectedID = id
        model.isRecordingThought = true
        panel?.setThoughtRecording(id, startedAt: record.startedAt, meeting: true)
        MeetingHUDController.shared.isCollapsed = false
        MeetingHUDController.shared.show()
        reload()
        DarvisAnnouncer.announce("회의 녹음 시작됨")
    }

    private func systemAudioStopped(id: UUID) {
        guard recordingID == id, let store, var record = store.load(id) else { return }
        record.recordingProblem = Self.systemStoppedProblem
        if !store.saveReporting(&record) { say(Self.unsavedNotice(record)) }
        keep(record)
        reload()
        say(Self.systemStoppedProblem)
    }

    static let systemStoppedProblem = "상대방 소리 끊김 · 그 뒤로 내 마이크만 녹음"
    static let meetingLimitNotice = "2시간 지남 · 회의 녹음 멈추고 정리"

    private func saved(id: UUID, segments: [String], seconds: Double) {
        guard recordingID == id, let store, var record = store.load(id) else { return }
        record.segments = segments
        record.segmentTexts = segments.map { _ in nil }
        record.duration = seconds
        if !store.saveReporting(&record) { say(Self.unsavedNotice(record)) }
        keep(record)
        savedSeconds = seconds
    }

    func stop(reason: String? = nil, id expected: UUID? = nil, problem: String? = nil) {
        guard let current = recording, expected == nil || expected == current.id, let store,
              current.recorder != nil || current.meeting != nil else { return }
        let id = current.id
        current.deadline?.cancel()
        stopMeetingCopilot()
        let result: (segments: [String], seconds: Double, error: Error?) = current.meeting?.stop() ?? current.recorder?.stop() ?? ([], 0, nil)
        MicrophoneArbiter.shared.release(current.isMeeting ? "meeting" : "thought")
        recording = nil
        model?.isRecordingThought = false
        panel?.setThoughtRecording(nil)
        guard var record = store.load(id) else { reload(); return }
        record.segments = store.segmentFiles(id)
        record.segmentTexts = record.segments.map { _ in nil }
        record.duration = result.seconds
        record.endedAt = Date()
        record.stopReason = reason
        record.recordingProblem = problem ?? result.error.map { "녹음 저장 실패(\($0.localizedDescription)) · 그때까지 녹음으로 정리" }
            ?? record.recordingProblem
        record.status = .transcribing
        let stored = store.saveReporting(&record)
        keep(record)
        reload()
        if current.isMeeting {
            DarvisAnnouncer.announce(problem ?? (reason == "limit" ? Self.meetingLimitNotice : "녹음을 멈추고 정리해요"))
        } else {
            DarvisAnnouncer.announce(problem ?? (reason == "limit" ? "한 시간이 되어 녹음을 멈추고 정리해요" : "녹음을 멈추고 정리해요"))
        }
        if let problem { say(problem) }
        if !stored { say(Self.unsavedNotice(record)) }
        process(id)
    }

    func discard() {
        guard let current = recording, current.recorder != nil || current.meeting != nil else { return }
        let id = current.id
        current.deadline?.cancel()
        stopMeetingCopilot()
        _ = current.meeting?.stop() ?? current.recorder?.stop()
        MicrophoneArbiter.shared.release(current.isMeeting ? "meeting" : "thought")
        recording = nil
        model?.isRecordingThought = false
        panel?.setThoughtRecording(nil)
        delete(id)
    }

    func process(_ id: UUID) {
        guard let store, let record = unsaved[id] ?? store.load(id), !processing.contains(id), recordingID != id else { return }
        processing.insert(id)
        let current = Self.engineName(ModelPreferences.current.speech)
        let writer = organizer
        Task { [weak self] in
            let final = await ThoughtPipeline.run(record, store: store, current: current, engines: Self.engines,
                                                  isSilent: { ThoughtAudio.isSilent($0) },
                                                  readable: { ThoughtAudio.duration($0) != nil }, writer: writer,
                                                  changed: { record in await MainActor.run { self?.changed(record) } })
            self?.finished(final)
        }
    }

    static func engineName(_ speech: ModelPreferences.Speech) -> String {
        speech == .mac || DarvisProfile.hearsOnThisMacOnly ? ThoughtEngine.mac : ThoughtEngine.whisper
    }

    private static var engines: [String: ThoughtPipeline.Transcribe] {
        var engines: [String: ThoughtPipeline.Transcribe] = [ThoughtEngine.mac: { url in try await MacSegmentRecognizer.transcribe(url) }]
        if !DarvisProfile.hearsOnThisMacOnly { engines[ThoughtEngine.whisper] = { url in try await RemoteSegmentTranscriber.transcribe(url) } }
        return engines
    }

    private var organizer: ThoughtOrganizer.Writer {
        if let writer { return writer }
        return { _, _ in throw DarvisError.unsupported("정리할 모델 없음 · 설정 → 연결") }
    }

    func reorganize(_ id: UUID) {
        guard let store, let record = unsaved[id] ?? store.load(id), record.transcript != nil, !processing.contains(id) else { process(id); return }
        processing.insert(id)
        let writer = organizer
        Task { [weak self] in
            let final = await ThoughtPipeline.organize(record, store: store, writer: writer,
                                                       changed: { record in await MainActor.run { self?.changed(record) } })
            self?.finished(final)
        }
    }

    private func changed(_ record: ThoughtRecord) {
        keep(record)
        reload()
        if record.saveError != nil { say(Self.unsavedNotice(record)) }
    }

    private func finished(_ record: ThoughtRecord) {
        processing.remove(record.id)
        keep(record)
        reload()
        let count = record.organized?.memos.count ?? 0
        let notSaved = record.saveError != nil
        let text = notSaved ? "메모 저장 실패"
            : record.status == .done ? (count > 0 ? "메모 \(count)개 정리됨" : "생각 정리됨") : "메모 정리 실패"
        DarvisAnnouncer.announce(text)
        guard let panel, let model else { return }
        selectedID = record.id
        if panel.isExpanded, !model.showSettings, !model.showWorkPlan, !model.showCodexPrompt {
            panel.showMemos()
        } else {
            panel.showThoughtNote(record.id, text: text, failed: notSaved || record.status != .done)
        }
    }

    func open(_ id: UUID?) {
        selectedID = id
        panel?.showMemos()
    }

    func setMeetingProactive(_ enabled: Bool) {
        guard let runner = copilotRunner else { return }
        Task { await runner.setProactiveEnabled(enabled) }
    }

    func copilotCards(for recordID: UUID) -> [MeetingActionCard] {
        _ = copilotRevision
        if recordingID == recordID {
            return liveCopilot.visibleCards
        }
        guard let store else { return [] }
        return MeetingCopilotStore(folder: store.folder(recordID)).load().filter { $0.state != .dismissed }
    }

    func copyCopilotCard(_ card: MeetingActionCard) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(card.copyText, forType: .string)
        say("복사됨")
    }

    func dismissCopilotCard(_ id: UUID, recordID: UUID? = nil) {
        if let runner = copilotRunner, recordID == nil || recordID == recordingID {
            Task { await runner.dismiss(id: id) }
            return
        }
        guard let recordID, let store else { return }
        let copilotStore = MeetingCopilotStore(folder: store.folder(recordID))
        var cards = copilotStore.load()
        if let index = cards.firstIndex(where: { $0.id == id }) {
            cards[index].state = .dismissed
            cards[index].updatedAt = Date()
            do {
                try copilotStore.save(cards)
            } catch {
                say("저장 실패 · \(error.localizedDescription)")
            }
            copilotRevision += 1
        }
    }

    func approveCopilotDraft(_ card: MeetingActionCard, recordID: UUID? = nil) {
        guard card.canApprove else { return }
        let payload = (card.draftPayload?.isEmpty == false ? card.draftPayload : nil) ?? card.body
        let target = card.draftTarget ?? .task
        let execute: @Sendable (MeetingActionCard) async -> Bool = { [weak self] _ in
            await MainActor.run { [weak self] in
                guard let self else { return false }
                switch target {
                case .followUp:
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(payload, forType: .string)
                    self.model?.draft = payload
                    self.say("후속 메시지 초안 복사됨")
                    return true
                case .dasksCard, .task:
                    guard let model = self.model else { return false }
                    let prompt = target == .dasksCard ? "Dasks 카드 초안 만들어줘:\n\(payload)" : payload // copy:prompt
                    model.draft = prompt
                    model.showMemos = false
                    model.send()
                    self.say("보냄")
                    return true
                }
            }
        }
        if let runner = copilotRunner, recordID == nil || recordID == recordingID {
            Task { _ = await runner.approveDraft(id: card.id, execute: execute) }
            return
        }
        guard let recordID, let store else { return }
        Task { [weak self] in
            let ok = await execute(card)
            guard ok else { return }
            let copilotStore = MeetingCopilotStore(folder: store.folder(recordID))
            var cards = copilotStore.load()
            if let index = cards.firstIndex(where: { $0.id == card.id }) {
                cards[index].state = .approved
                cards[index].updatedAt = Date()
                do {
                    try copilotStore.save(cards)
                } catch {
                    await MainActor.run { self?.say("저장 실패 · \(error.localizedDescription)") }
                }
                await MainActor.run { self?.copilotRevision += 1 }
            }
        }
    }

    private func makeMeetingCopilot(recordID: UUID, folder: URL) -> MeetingCopilotRunner {
        let copilotStore = MeetingCopilotStore(folder: folder)
        let configuredWriter = self.writer
        let configuredResearcher = self.meetingResearcher
        let configuredActionExecutor = self.meetingActionExecutor
        let researchSystem = """
        너는 회의 중 화면 옆에서 조용히 조사·확인해 주는 Darvis 어시스턴트야.
        회의 맥락과 요청을 보고 핵심 사실이나 답만 1~3문장의 쉬운 한국어로 간결하게 답해. 모르는 사실은 지어내지 말고 모른다고 말해. 비밀번호·토큰은 절대 쓰지 마.
        """
        let draftSystem = """
        너는 회의 중 조용히 초안을 준비하는 Darvis 어시스턴트야. 실행하지 말고 JSON 하나만 출력해:
        {"title":"짧은 제목(24자 이내)","body":"핵심 요약 1~2문장","payload":"승인 시 전달할 완성된 요청 또는 메시지"}
        """
        let fallbackWriter: ThoughtOrganizer.Writer = { system, input in
            if let fast = try? await CortexRouterClient.shared.frontDesk(system: system, prompt: input), !fast.isEmpty {
                return fast
            }
            if let configuredWriter {
                return try await configuredWriter(system, input)
            }
            throw DarvisError.unsupported("회의 어시스턴트 모델 없음")
        }
        return MeetingCopilotRunner(
            store: copilotStore,
            researchExecutor: { query, context in
                if let configuredResearcher {
                    do {
                        let researched = try await configuredResearcher(query, context)
                        let trimmed = researched.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { return trimmed }
                    } catch {
                    }
                }
                let input = context.isEmpty ? "요청: \(query)" : "최근 회의 맥락:\n\(context)\n\n요청: \(query)" // copy:prompt
                if let configuredWriter {
                    return try await configuredWriter(researchSystem, input)
                }
                return try await fallbackWriter(researchSystem, input)
            },
            actionExecutor: configuredActionExecutor,
            draftExecutor: { target, prompt, context in
                let input = "초안 종류: \(target.label)\n최근 회의 맥락:\n\(context)\n\n요청: \(prompt)" // copy:prompt
                let raw = try await fallbackWriter(draftSystem, input)
                if let open = raw.firstIndex(of: "{"), let close = raw.lastIndex(of: "}"), open < close,
                   let data = String(raw[open...close]).data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let title = (obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let body = (obj["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let payload = (obj["payload"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !body.isEmpty || !payload.isEmpty {
                        return (title.isEmpty ? target.label : title, body.isEmpty ? payload : body, payload.isEmpty ? body : payload)
                    }
                }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return (target.label, trimmed.isEmpty ? prompt : trimmed, trimmed.isEmpty ? prompt : trimmed)
            },
            proactiveAnalyzer: { system, input in
                try await fallbackWriter(system, input)
            },
            onUpdate: { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    guard let self, self.recordingID == recordID else { return }
                    self.liveCopilot = snapshot
                }
            }
        )
    }

    private func handleLiveMeetingChunk(_ chunk: MeetingLiveAudioTap.Chunk, runner: MeetingCopilotRunner) {
        copilotSTTTasks = copilotSTTTasks.filter { !$0.isCancelled }
        guard copilotSTTTasks.count < 4 else { return }
        let transcriber = copilotTranscriber
        let task = Task { [weak self] in
            guard let text = await transcriber.transcribe(pcm16: chunk.pcm16), !Task.isCancelled else { return }
            let line = MeetingTranscriptLine(
                offsetSeconds: chunk.offsetSeconds,
                speaker: chunk.speaker,
                text: text,
                voiceConfidence: chunk.voiceConfidence
            )
            await runner.ingest(line)
            await MainActor.run { [weak self] in
                self?.copilotSTTTasks.removeAll { $0.isCancelled }
            }
        }
        copilotSTTTasks.append(task)
    }

    private nonisolated static func localMeetingChunkTranscribe(pcm16: Data, sampleRate: Int) async -> String? {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return nil }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("darvis-meeting-live-\(UUID().uuidString).wav")
        let wav = MeetingLiveAudioTap.wavData(pcm16: pcm16, sampleRate: sampleRate)
        do {
            try wav.write(to: tempURL, options: .atomic)
        } catch {
            return nil
        }
        defer {
            do { try FileManager.default.removeItem(at: tempURL) } catch {}
        }
        do {
            let piece = try await MacSegmentRecognizer.transcribe(tempURL, timeoutSeconds: 12, requestPermission: false)
            let trimmed = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        } catch {
            return nil
        }
    }

    func submitMeetingCommand(_ text: String) {
        guard let runner = copilotRunner else { return }
        Task { await runner.submitDirectCommand(text) }
    }

    func stopMeetingScreenWork() {
        stopScreenWork()
        MeetingHUDController.shared.resolveApproval(.stopped)
        if let runner = copilotRunner {
            Task { await runner.cancelActiveScreenWork() }
        }
    }

    private func stopMeetingCopilot() {
        stopScreenWork()
        MeetingHUDController.shared.hide()
        copilotTap?.flushAll()
        copilotTap = nil
        for task in copilotSTTTasks { task.cancel() }
        copilotSTTTasks.removeAll()
        if let runner = copilotRunner {
            copilotRunner = nil
            Task { await runner.stop() }
        }
        liveCopilot = MeetingCopilotSnapshot()
        copilotRevision += 1
    }

    func delete(_ id: UUID) {
        guard let store, recordingID != id, !processing.contains(id) else { return }
        do { try store.trash(id) } catch { say("휴지통으로 옮기지 못했어요. \(error.localizedDescription)"); return }
        unsaved[id] = nil
        if player?.recordID == id { stopPlayback() }
        if selectedID == id { selectedID = nil }
        reload()
    }

    func durations(_ record: ThoughtRecord) -> [Double] {
        let stored = record.segmentDurations ?? []
        if stored.count == record.segments.count, stored.allSatisfy({ $0 != nil }) { return stored.map { $0 ?? 0 } }
        if let cached = measuredDurations[record.id], cached.count == record.segments.count { return cached }
        let available = store != nil
        let lengths = ThoughtFiles.lengths(record, folder: folder(record.id)) { available ? ThoughtAudio.duration($0) : nil }
        measuredDurations[record.id] = lengths
        return lengths
    }

    func canPlay(_ record: ThoughtRecord) -> Bool {
        !processing.contains(record.id) && ThoughtFiles.isPlayable(record, durations: durations(record))
    }

    func player(for record: ThoughtRecord) -> ThoughtPlayer? { player?.recordID == record.id ? player : nil }

    func togglePlay(_ record: ThoughtRecord) {
        if let current = player(for: record) { current.toggle(); return }
        startPlayer(record).play()
    }

    func seek(_ record: ThoughtRecord, to time: Double) {
        (player(for: record) ?? startPlayer(record)).seek(to: time)
    }

    func stopPlayback() {
        player?.stop()
        player = nil
    }

    @discardableResult private func startPlayer(_ record: ThoughtRecord) -> ThoughtPlayer {
        player?.stop()
        let made = ThoughtPlayer(record: record, folder: folder(record.id), durations: durations(record))
        player = made
        return made
    }

    private func folder(_ id: UUID) -> URL {
        store?.folder(id) ?? FileManager.default.temporaryDirectory.appendingPathComponent("darvis-thought-preview", isDirectory: true)
    }

    func copy(_ memo: ThoughtMemo) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(memo.copyText, forType: .string)
        DarvisAnnouncer.announce("메모를 복사했어요")
    }

    func copyAll(_ organized: ThoughtOrganized) {
        let text = organized.memos.map(\.copyText).joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        DarvisAnnouncer.announce("메모를 모두 복사했어요")
    }

    private func say(_ text: String) {
        notice = text
        model?.showPointingNotice(text)
        noticeClear?.cancel()
        noticeClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func loadPreview(_ records: [ThoughtRecord], selected: UUID?, recording: (UUID, Date)? = nil, meeting: Bool = false,
                     screenRefused: Bool = false) {
        stopPlayback()
        self.records = records
        selectedID = selected
        self.recording = recording.map { Recording(id: $0.0, startedAt: $0.1, recorder: nil, deadline: nil, isMeeting: meeting) }
        screenRecordingRefused = screenRefused
    }

    func previewPlayback(_ record: ThoughtRecord, at time: Double) {
        startPlayer(record).seek(to: time, play: false)
    }

    func loadCheck(store: ThoughtStore) {
        stopPlayback()
        self.store = store
        reload()
        selectedID = records.first?.id
    }
}

@MainActor
final class ThoughtRecorder {
    private let engine = AVAudioEngine()
    private var writer: ThoughtSegmentWriter?
    private var hasTap = false
    private var configurationObserver: NSObjectProtocol?

    static func permission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start(directory: URL, segmentSeconds: Double, maxSeconds: Double,
               onSegment: @escaping @Sendable ([String], Double) -> Void, onLimit: @escaping @Sendable () -> Void,
               onFailure: @escaping @Sendable (Error) -> Void, onDeviceChange: @escaping @Sendable () -> Void) throws {
        let writer = ThoughtSegmentWriter(directory: directory, segmentSeconds: segmentSeconds, maxSeconds: maxSeconds)
        writer.onSegment = onSegment
        writer.onLimit = onLimit
        writer.onFailure = onFailure
        try startTap(onBuffer: { writer.append($0) }, onDeviceChange: onDeviceChange)
        self.writer = writer
    }

    func startTap(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void, onDeviceChange: @escaping @Sendable () -> Void) throws {
        guard AVCaptureDevice.default(for: .audio) != nil else { throw ThoughtRecordingError.microphone }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        let hardware = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, hardware.sampleRate > 0, hardware.channelCount > 0 else {
            throw ThoughtRecordingError.microphone
        }
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                       queue: .main) { _ in onDeviceChange() }
        input.installTap(onBus: 0, bufferSize: 4_096, format: format) { buffer, _ in onBuffer(buffer) }
        hasTap = true
        engine.prepare()
        do { try engine.start() } catch {
            input.removeTap(onBus: 0); hasTap = false
            if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
            configurationObserver = nil
            throw ThoughtRecordingError.start(error.localizedDescription)
        }
    }

    func stop() -> (segments: [String], seconds: Double, error: Error?) {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false }
        engine.stop()
        let result = writer?.finish() ?? ([], 0, nil)
        writer = nil
        return result
    }
}

@MainActor
final class MeetingRecorder {
    private let mic = ThoughtRecorder()
    private let system = SystemAudioSource()
    private var mixer: MeetingMixer?
    private var ticker: Task<Void, Never>?

    func start(directory: URL, segmentSeconds: Double, maxSeconds: Double,
               onSegment: @escaping @Sendable ([String], Double) -> Void, onLimit: @escaping @Sendable () -> Void,
               onFailure: @escaping @Sendable (Error) -> Void, onDeviceChange: @escaping @Sendable () -> Void,
               onSystemStopped: @escaping @Sendable (Error) -> Void,
               onLiveBuffer: (@Sendable (AVAudioPCMBuffer, MeetingSource) -> Void)? = nil) async throws {
        let writer = ThoughtSegmentWriter(directory: directory, segmentSeconds: segmentSeconds, maxSeconds: maxSeconds)
        writer.onSegment = onSegment
        writer.onLimit = onLimit
        writer.onFailure = onFailure
        let mixer = MeetingMixer(writer: writer)
        self.mixer = mixer
        system.onBuffer = { buffer in
            mixer.append(buffer, from: .system)
            onLiveBuffer?(buffer, .system)
        }
        system.onStop = onSystemStopped
        do {
            try await system.start()
        } catch {
            self.mixer = nil
            _ = writer.finish()
            throw MeetingRecordingError.system(error.localizedDescription)
        }
        do {
            try mic.startTap(onBuffer: { buffer in
                mixer.append(buffer, from: .mic)
                onLiveBuffer?(buffer, .mic)
            }, onDeviceChange: onDeviceChange)
        } catch {
            await system.stop()
            self.mixer = nil
            _ = writer.finish()
            throw error
        }
        ticker = Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                mixer.tick()
            }
        }
    }

    func stop() -> (segments: [String], seconds: Double, error: Error?) {
        ticker?.cancel(); ticker = nil
        let system = self.system
        system.onBuffer = nil
        system.onStop = nil
        Task { await system.stop() }
        _ = mic.stop()
        let result = mixer?.finish() ?? ([], 0, nil)
        mixer = nil
        return result
    }
}

enum MeetingRecordingError: LocalizedError {
    case system(String)
    var errorDescription: String? {
        switch self {
        case .system(let detail): return "상대방 소리 녹음 실패 · \(detail)"
        }
    }
}

enum ThoughtRecordingError: LocalizedError {
    case microphone, start(String)
    var errorDescription: String? {
        switch self {
        case .microphone: return "사용 가능한 마이크 없음 · 입력 장치 확인"
        case .start(let detail): return "녹음 시작 실패 · \(detail)"
        }
    }
}

@MainActor
final class ThoughtHotKey {
    static let shared = ThoughtHotKey()
    private var hotKey: EventHotKeyRef?
    private var routed = false
    var onPress: () -> Void = {}

    func install() -> Bool {
        if !routed {
            guard HotKeyRegistry.installHandler() else { return false }
            HotKeyRegistry.route(.thought) { [weak self] in self?.onPress() }
            routed = true
        }
        let ok = register(ThoughtShortcutCenter.shared.current) == noErr
        ThoughtShortcutCenter.shared.registered = ok
        return ok
    }

    func register(_ shortcut: TalkShortcut) -> OSStatus {
        unregister()
        return HotKeyRegistry.register(.thought, keyCode: shortcut.keyCode, modifiers: shortcut.modifiers, &hotKey)
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
    }
}

final class ThoughtShortcutCenter: ShortcutRecorder {
    static let shared = ThoughtShortcutCenter(target: ShortcutTarget(
        title: "생각 녹음", titleObject: "생각 녹음을", standard: ThoughtShortcut.standard,
        load: { ThoughtShortcut.load() },
        save: { ThoughtShortcut.save($0) },
        register: { ThoughtHotKey.shared.register($0) },
        unregister: { ThoughtHotKey.shared.unregister() },
        refusal: { ThoughtShortcut.typingRefusal($0) ?? ShortcutConflicts.refusal($0, for: .thought) },
        changedNote: " · 한 번 누르면 시작, 다시 누르면 멈추고 정리"))
}
