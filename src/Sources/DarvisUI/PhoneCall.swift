import Foundation
import Observation
import DarvisCore

package struct PhoneCallJudgeHost: Sendable {
    package var supportsAddressee: @Sendable () async -> Bool
    package var judge: @Sendable (_ line: String, _ context: AddresseeContext) async throws -> AddresseeVerdict
    package var warm: @Sendable () async -> Void

    package init(supportsAddressee: @escaping @Sendable () async -> Bool,
                 judge: @escaping @Sendable (_ line: String, _ context: AddresseeContext) async throws -> AddresseeVerdict,
                 warm: @escaping @Sendable () async -> Void = {}) {
        self.supportsAddressee = supportsAddressee; self.judge = judge; self.warm = warm
    }

    package static func remote(_ client: RemoteClient) -> PhoneCallJudgeHost {
        PhoneCallJudgeHost(supportsAddressee: { (try? await client.info().supportsAddressee) == true },
                           judge: { line, context in try await client.addresseeJudge(line, context: context) },
                           warm: { try? await client.addresseeWarm() })
    }

    package static let limit: Duration = .milliseconds(5_000)

    package func verdict(_ line: String, context: AddresseeContext, limit: Duration = PhoneCallJudgeHost.limit) async -> AddresseeVerdict {
        let failed = AddresseeVerdict.unsure(AddresseeReason.failed)
        let judge = self.judge
        let race = VerdictRace()
        return await withCheckedContinuation { continuation in
            race.arm(continuation)
            let judging = Task { race.finish((try? await judge(line, context)) ?? failed) }
            let timer = Task { try? await Task.sleep(for: limit); race.finish(failed) }
            race.onFinish { judging.cancel(); timer.cancel() }
        }
    }
}

private final class VerdictRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AddresseeVerdict, Never>?
    private var result: AddresseeVerdict?
    private var cancel: (@Sendable () -> Void)?

    func arm(_ continuation: CheckedContinuation<AddresseeVerdict, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func onFinish(_ stop: @escaping @Sendable () -> Void) {
        let done = lock.withLock { () -> Bool in
            if result != nil { return true }
            cancel = stop
            return false
        }
        if done { stop() }
    }

    func finish(_ verdict: AddresseeVerdict) {
        let (resume, stop) = lock.withLock { () -> (CheckedContinuation<AddresseeVerdict, Never>?, (@Sendable () -> Void)?) in
            guard result == nil else { return (nil, nil) }
            result = verdict
            defer { continuation = nil; cancel = nil }
            return (continuation, cancel)
        }
        resume?.resume(returning: verdict)
        stop?()
    }
}

package struct PhoneCallWaiting: Equatable, Sendable {
    package enum Source: Equatable, Sendable {
        case approval(taskID: UUID, approvalID: UUID, digest: String?)
        case input(taskID: UUID, inputID: UUID, questionID: String)
    }
    package struct Option: Equatable, Sendable, Identifiable {
        package var id: Int { number }
        package let number: Int
        package let label: String
        package init(number: Int, label: String) { self.number = number; self.label = label }
    }
    package let source: Source
    package let who: String
    package let question: String
    package let options: [Option]
    package let speakable: Bool
    package init(source: Source, who: String, question: String, options: [Option], speakable: Bool) {
        self.source = source; self.who = who; self.question = question; self.options = options; self.speakable = speakable
    }

    package var spokenApproval: ShownApproval? {
        guard speakable, case .approval(let taskID, let id, let digest) = source else { return nil }
        return ShownApproval(taskID: taskID, approvalID: id, digest: digest)
    }

    package var key: String {
        switch source {
        case .approval(_, let id, _): "approval-\(id)"
        case .input(_, let id, _): "input-\(id)"
        }
    }

    package static func candidates(tasks: [TaskRecord], machine: String, now: Date = Date()) -> [PhoneCallWaiting] {
        var result: [PhoneCallWaiting] = []
        for task in tasks {
            let who = "\(name(task.kind)) · \(machine)"
            if task.status == .awaitingApproval, let approval = task.pendingApproval, approval.expiresAt > now {
                let conversation = task.kind == .conversation
                var options = [Option(number: 1, label: "이번만")]
                let standing = conversation ? CallApproval.offersStanding(approval) : approval.offersStandingDecisions(conversation: false)
                if standing { options.append(Option(number: 2, label: "이 작업 동안 계속")) }
                options.append(Option(number: 3, label: "거절"))
                result.append(PhoneCallWaiting(source: .approval(taskID: task.id, approvalID: approval.id, digest: approval.proposalDigest), who: who,
                                               question: approvalText(approval, conversation: conversation), options: options, speakable: conversation))
            } else if task.status == .awaitingInput, let input = task.pendingInput, input.expiresAt > now, let first = input.questions.first {
                let options = input.questions.count == 1
                    ? first.options.enumerated().map { Option(number: $0.offset + 1, label: $0.element.label) } : []
                result.append(PhoneCallWaiting(source: .input(taskID: task.id, inputID: input.id, questionID: first.id), who: who,
                                               question: first.question, options: options, speakable: false))
            }
        }
        return result
    }

    static func name(_ kind: TaskKind) -> String {
        switch kind {
        case .codex: "Codex"
        case .claude: "Claude Code"
        default: "Darvis"
        }
    }

    static func approvalText(_ approval: CodexApprovalRequest, conversation: Bool) -> String {
        let reason = approval.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if conversation, !reason.isEmpty { return reason }
        if let command = approval.command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return conversation || reason.isEmpty ? command : command + "\n" + reason
        }
        if !approval.files.isEmpty {
            let paths = approval.files.map { "\($0.title) \($0.path)" + ($0.movePath.map { " → \($0)" } ?? "") }.joined(separator: "\n")
            return paths + "\n" + (approval.files.count == 1 ? "이 파일을 바꿔도 될까요?" : "이 \(approval.files.count)개 파일을 바꿔도 될까요?")
                + (reason.isEmpty ? "" : "\n" + reason)
        }
        return reason.isEmpty ? "진행해도 될까요?" : reason
    }
}

package struct PhoneCallSummary: Equatable, Sendable {
    package let endedAt: Date
    package let duration: TimeInterval
    package let ignored: [String]
    package init(endedAt: Date, duration: TimeInterval, ignored: [String]) {
        self.endedAt = endedAt; self.duration = duration; self.ignored = ignored
    }

    package var line: String {
        let seconds = max(0, Int(duration.rounded()))
        let time = seconds >= 60 ? "\(seconds / 60)분 \(seconds % 60)초" : "\(seconds)초"
        return ignored.isEmpty ? "통화 \(time)" : "통화 \(time) · 안 보낸 말 \(ignored.count)개"
    }
}

@MainActor @Observable
package final class PhoneCallRecord {
    package static let shared = PhoneCallRecord()
    package var last: PhoneCallSummary?
}

@MainActor @Observable
package final class PhoneCallController {
    package struct Ignored: Equatable { package let id: UUID; package let text: String }

    package let model: DarvisViewModel
    package let startedAt: Date
    package private(set) var now: Date
    package private(set) var gateOn = false
    package private(set) var judgingLines = 0
    package private(set) var ignored: Ignored?
    package private(set) var ignoredLines: [String] = []
    package private(set) var asideAt: Date?
    package private(set) var lastSaid: String?
    package private(set) var lastReply: String?
    package var awaitingMicrophone = false
    package var awaitingGate = false
    private var gateQueued: [HandsFreeUtterance] = []
    package private(set) var waiting: PhoneCallWaiting?
    package private(set) var ended = false
    package enum Wake: Equatable {
        case none
        case waking(connectingSince: Date?)
        case releasing
        case asleep
    }
    package private(set) var wake = Wake.none
    package var waking: Bool { if case .waking = wake { true } else { false } }
    package var asleep: Bool { wake == .asleep }
    package var preview: Preview?

    package struct Preview: Equatable {
        package var speaking = false
        package var sentence: String?
        package var hearing = false
        package var muted = false
        package var understanding = false
        package init(speaking: Bool = false, sentence: String? = nil, hearing: Bool = false, muted: Bool = false, understanding: Bool = false) {
            self.speaking = speaking; self.sentence = sentence; self.hearing = hearing; self.muted = muted; self.understanding = understanding
        }
    }

    @ObservationIgnored package var send: (String, HandsFreeUtterance?) -> Void
    @ObservationIgnored package var onTrace: ((String, String?) -> Void)?
    @ObservationIgnored package var reachable: () -> Bool
    @ObservationIgnored package var waker: (any MacWaking)?
    @ObservationIgnored private var held: [(text: String, heard: HandsFreeUtterance?)] = []
    @ObservationIgnored private var wakeTask: Task<Void, Never>?
    @ObservationIgnored private var gateChecks = 0
    @ObservationIgnored private var judgingHeld: [(id: UUID, text: String)] = []
    @ObservationIgnored private var gateRetry = false
    @ObservationIgnored private let host: PhoneCallJudgeHost?
    @ObservationIgnored private var gate: AddresseeGate?
    @ObservationIgnored private var utterances: [UUID: HandsFreeUtterance] = [:]
    @ObservationIgnored private var firstSeen: [String: Date] = [:]
    @ObservationIgnored private var wasSpeaking = false
    @ObservationIgnored private var repliedTasks: Set<UUID> = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    #if os(iOS)
    @ObservationIgnored package private(set) var listener: PhoneCallListener?
    #endif

    package static let asideFor: TimeInterval = 4
    package static let asideLine = "옆 대화 · 답 건너뜀"
    package static let wakingLine = "Mac을 깨우는 중…"
    package static let asleepLine = "Mac 잠듦 · 깨우기 실패"
    package static let awakeNotice = "Mac 깨어남"
    package static let heldLimit = 3
    package static let connectLimit: TimeInterval = 15

    package init(model: DarvisViewModel, host: PhoneCallJudgeHost?, startedAt: Date = Date()) {
        self.model = model
        self.host = host
        self.startedAt = startedAt
        now = startedAt
        send = { _, _ in }
        reachable = { [weak model] in model?.isConnected ?? false }
        repliedTasks = Set(model.tasks.filter { $0.status.isTerminal }.map(\.id))
        wasSpeaking = model.isSpeaking
        model.phoneCallOpen = true
        model.beginCall()
        send = { [weak model, weak self] text, heard in model?.sendHandsFree(text, heard: heard, shown: self?.shownApproval) }
    }

    package var shownApproval: ShownApproval? {
        guard !ended, preview == nil, let shown = waiting?.spokenApproval else { return nil }
        let now = Self.newest(PhoneCallWaiting.candidates(tasks: model.tasks, machine: model.connectionLabel, now: Date()),
                              firstSeen: firstSeen, now: Date())
        return now?.spokenApproval == shown ? shown : nil
    }

    private static func newest(_ candidates: [PhoneCallWaiting], firstSeen: [String: Date], now: Date) -> PhoneCallWaiting? {
        candidates.max { (firstSeen[$0.key] ?? now) < (firstSeen[$1.key] ?? now) }
    }

    package func start() async {
        guard preview == nil else { return }
        wakeIfNeeded()
        await setUpGate()
    }

    package func wakeIfNeeded() {
        if preview == nil, !reachable() { beginWaking() }
    }

    private func setUpGate(force: Bool = false) async {
        guard let host, gate == nil, !ended, AddresseeSettings.isEnabled() else {
            awaitingGate = false
            flushGateQueued()
            return
        }
        guard force || gateChecks == 0 else { gateRetry = true; return }
        gateChecks += 1
        let supported = await host.supportsAddressee()
        gateChecks -= 1
        guard supported, gate == nil, !ended else {
            onTrace?("gate", "off")
            if gateRetry, !ended { gateRetry = false; await setUpGate(); return }
            awaitingGate = false
            flushGateQueued()
            return
        }
        gateRetry = false
        let gate = AddresseeGate(judge: { line, context in await host.verdict(line, context: context) },
                                 isSecret: { _ in false },
                                 send: { [weak self] id, text in
                                     guard let self else { return }
                                     self.judgingHeld.removeAll { $0.id == id }
                                     self.deliver(text, heard: self.utterances.removeValue(forKey: id))
                                 })
        gate.policy = .send
        gate.canAsk = { false }
        gate.onIgnored = { [weak self] line in self?.judgingHeld.removeAll { $0.id == line.id }; self?.ignore(line) }
        gate.onJudged = { [weak self] verdict, source, seconds in
            self?.onTrace?("judged", "\(Self.word(verdict)) \(source.rawValue) \(String(format: "%.2f", seconds)) s")
        }
        gate.onChange = { [weak self, weak gate] in
            self?.judgingLines = gate?.lines.filter { $0.state == .judging }.count ?? 0
        }
        self.gate = gate
        gateOn = true
        awaitingGate = false
        onTrace?("gate", "on")
        flushGateQueued()
        Task.detached { await host.warm() }
    }

    private func flushGateQueued() {
        guard !gateQueued.isEmpty else { return }
        let queued = gateQueued
        gateQueued = []
        guard !ended else { ignoredLines.append(contentsOf: queued.map(\.text)); return }
        for utterance in queued {
            let approvalPending = model.pendingConversationApproval != nil
            if let gate, AddresseeRouting.route(utterance.text, gateOn: true, approvalPending: approvalPending) == .gate {
                let id = gate.hear(utterance.text)
                judgingHeld.append((id, utterance.text))
                utterances[id] = utterance
            } else {
                deliver(utterance.text, heard: utterance)
            }
        }
    }

    static func word(_ verdict: AddresseeVerdict) -> String {
        switch verdict {
        case .toDarvis: "darvis"
        case .notForDarvis: "other"
        case .unsure: "unsure"
        }
    }

    package func heard(_ utterance: HandsFreeUtterance) {
        guard !ended else { return }
        if awaitingGate, gate == nil, host != nil, !waking {
            if gateQueued.count < Self.heldLimit {
                gateQueued.append(utterance)
                onTrace?("gate held", utterance.text)
            } else {
                ignoredLines.append(utterance.text)
                onTrace?("unsent", utterance.text)
            }
            return
        }
        let approvalPending = model.pendingConversationApproval != nil
        switch AddresseeRouting.route(utterance.text, gateOn: gate != nil, approvalPending: approvalPending) {
        case .direct:
            deliver(utterance.text, heard: utterance)
        case .gate:
            guard let gate else { deliver(utterance.text, heard: utterance); return }
            let id = gate.hear(utterance.text)
            utterances[id] = utterance
        }
    }

    private func deliver(_ text: String, heard: HandsFreeUtterance?) {
        guard !ended else { return }
        if !waking, !reachable() { beginWaking() }
        guard wake != .releasing, !waking else { hold(text, heard: heard); return }
        dispatch(text, heard: heard)
    }

    private func dispatch(_ text: String, heard: HandsFreeUtterance?) {
        lastSaid = text
        lastReply = nil
        onTrace?("sent", text)
        send(text, heard)
    }

    package func sendTyped(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ended, !words.isEmpty else { return }
        deliver(words, heard: nil)
    }

    private func hold(_ text: String, heard: HandsFreeUtterance?) {
        if held.count < Self.heldLimit {
            held.append((text, heard))
            onTrace?("held", text)
        } else {
            ignoredLines.append(text)
            onTrace?("unsent", text)
        }
    }

    private func beginWaking() {
        guard let waker, !waking, !ended, preview == nil else { return }
        wake = .waking(connectingSince: nil)
        onTrace?("wake", "start")
        wakeTask = Task { [weak self] in
            let result = await waker.wake()
            guard !Task.isCancelled, let self, self.waking, !self.ended else { return }
            self.finishWaking(result)
        }
    }

    private func finishWaking(_ result: MacWakeResult) {
        wakeTask?.cancel(); wakeTask = nil
        if case .awake(let probes) = result, !reachable(), model.remoteClient != nil {
            if wake == .waking(connectingSince: nil) { wake = .waking(connectingSince: Date()); onTrace?("wake", "answered \(probes)") }
            model.refresh()
            return
        }
        switch result {
        case .awake(let probes):
            wake = .none
            onTrace?("wake", "awake \(probes)")
            model.showCallNotice(Self.awakeNotice)
            releaseHeld()
        case .asleep(let probes):
            wake = .asleep
            onTrace?("wake", "asleep \(probes)")
            ignoredLines.append(contentsOf: held.map { $0.text })
            held = []
        }
    }

    private func releaseHeld() {
        guard host != nil, gate == nil else { sendHeld(); return }
        wake = .releasing
        Task {
            await self.setUpGate(force: true)
            guard self.wake == .releasing else { self.onTrace?("wake", "release superseded"); return }
            self.wake = .none
            self.sendHeld()
        }
    }

    private func sendHeld() {
        let lines = held
        held = []
        guard !ended else { ignoredLines.append(contentsOf: lines.map { $0.text }); return }
        for line in lines {
            if let gate, AddresseeRouting.route(line.text, gateOn: true, approvalPending: model.pendingConversationApproval != nil) == .gate {
                let id = gate.hear(line.text)
                judgingHeld.append((id, line.text))
                if let heard = line.heard { utterances[id] = heard }
            } else {
                dispatch(line.text, heard: line.heard)
            }
        }
    }

    private func recoverGate() {
        if gate == nil, host != nil, !ended { Task { await self.setUpGate() } }
    }

    private func ignore(_ line: AddresseeGate.Line) {
        ignored = Ignored(id: line.id, text: line.text)
        ignoredLines.append(line.text)
        asideAt = Date()
        onTrace?("ignored", line.text)
    }

    package func sendIgnored() {
        guard let ignored else { return }
        self.ignored = nil
        if let index = ignoredLines.lastIndex(of: ignored.text) { ignoredLines.remove(at: index) }
        asideAt = nil
        gate?.sendLine(ignored.id)
    }

    package var aside: Bool { asideAt.map { now.timeIntervalSince($0) < Self.asideFor } ?? false }

    package func choose(_ number: Int, shown: PhoneCallWaiting) {
        guard let waiting else { return }
        if case .approval = shown.source, shown != waiting { return }
        switch waiting.source {
        case .approval(let taskID, let approvalID, let digest):
            guard shown == waiting else { return }
            guard let task = model.tasks.first(where: { $0.id == taskID }), let approval = task.pendingApproval, approval.id == approvalID,
                  approval.proposalDigest == digest else { return }
            let decision: CodexApprovalDecision?
            switch number {
            case 1: decision = .accept
            case 2: decision = task.kind == .conversation ? DarvisViewModel.decision(for: 2, approval: approval)
                : approval.offersStandingDecisions(conversation: false) ? .acceptForSession : nil
            case 3: decision = .decline
            default: decision = nil
            }
            guard let decision else { return }
            model.decideApproval(task: task, decision: decision)
        case .input(let taskID, let inputID, let questionID):
            guard shown == waiting else { return }
            guard let task = model.tasks.first(where: { $0.id == taskID }), task.pendingInput?.id == inputID,
                  let option = waiting.options.first(where: { $0.number == number }) else { return }
            model.answer(task: task, answers: [questionID: option.label])
        }
    }

    package func run() {
        guard loop == nil, preview == nil else { return }
        loop = Task { [weak self] in
            var refreshAt = Date.distantPast
            while !Task.isCancelled {
                guard let self, !self.ended else { return }
                self.tick()
                if Date().timeIntervalSince(refreshAt) >= 1 { refreshAt = Date(); self.model.refresh() }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    package func tick(at date: Date = Date()) {
        now = date
        if preview != nil { return }
        if !ended, waking || asleep, reachable() {
            if waking { finishWaking(.awake(probes: 0)) } else { wake = .none; recoverGate() }
        } else if !ended, case .waking(let since?) = wake, date.timeIntervalSince(since) >= Self.connectLimit {
            finishWaking(.asleep(probes: 0))
        }
        let candidates = PhoneCallWaiting.candidates(tasks: model.tasks, machine: model.connectionLabel, now: date)
        for candidate in candidates where firstSeen[candidate.key] == nil { firstSeen[candidate.key] = date }
        let keys = Set(candidates.map(\.key))
        firstSeen = firstSeen.filter { keys.contains($0.key) }
        waiting = Self.newest(candidates, firstSeen: firstSeen, now: date)
        model.noteApprovalsShown(now: date)
        #if os(iOS)
        listener?.noteApproval(shownApproval)
        #endif
        let speaking = model.isSpeaking
        if speaking, let spoken = model.spokenNow?.text, !spoken.isEmpty { lastReply = spoken }
        if wasSpeaking, !speaking { gate?.darvisFinishedAt = date }
        wasSpeaking = speaking
        for task in model.tasks where task.kind == .conversation && task.status.isTerminal && !repliedTasks.contains(task.id) {
            repliedTasks.insert(task.id)
            if task.status == .completed, let result = task.result {
                gate?.addReply(result)
                let plain = SpokenReply.plainText(result)
                if !plain.isEmpty { lastReply = plain }
                onTrace?("reply", result)
            }
            if gate?.darvisFinishedAt == nil || !speaking { gate?.darvisFinishedAt = date }
        }
    }

    @discardableResult
    package func end(at date: Date = Date()) -> PhoneCallSummary {
        if !ended {
            wakeTask?.cancel(); wakeTask = nil
            awaitingGate = false
            if wake != .asleep { wake = .none }
            ignoredLines.append(contentsOf: gateQueued.map(\.text) + judgingHeld.map(\.text) + held.map(\.text))
            gateQueued = []
            judgingHeld = []
            held = []
        }
        let summary = PhoneCallSummary(endedAt: date, duration: date.timeIntervalSince(startedAt), ignored: ignoredLines)
        guard !ended else { return summary }
        ended = true
        loop?.cancel(); loop = nil
        if preview == nil {
            model.stopSpeaking()
        }
        #if os(iOS)
        listener?.close()
        listener = nil
        #endif
        gate?.clear()
        gate = nil
        utterances.removeAll()
        if preview == nil {
            model.phoneCallOpen = false
            model.endCall()
            PhoneCallRecord.shared.last = summary
        }
        onTrace?("ended", summary.line)
        return summary
    }

    package var isSpeaking: Bool { preview?.speaking ?? model.isSpeaking }
    package var sentence: String? { preview?.sentence ?? model.spokenNow?.text }
    package var muted: Bool {
        if let preview { return preview.muted }
        #if os(iOS)
        return listener?.muted ?? false
        #else
        return false
        #endif
    }
    package var hearing: Bool {
        if let preview { return preview.hearing }
        #if os(iOS)
        return listener?.hearing ?? false
        #else
        return false
        #endif
    }

    package var understanding: Bool {
        if let preview { return preview.understanding }
        #if os(iOS)
        if listener?.transcribing == true { return true }
        #endif
        return judgingLines > 0 || !gateQueued.isEmpty
    }
    package static let understandingLine = "알아듣는 중…"

    private var isWorking: Bool {
        guard preview == nil else { return false }
        return model.responsePhase == .thinking || model.callJobs.jobs.contains { $0.state == .running || $0.state == .queued }
    }

    package var characterState: DarvisCharacterState {
        if waiting != nil { return .needsYou }
        if isSpeaking { return .speaking }
        if isWorking { return .thinking }
        if hearing { return .listening }
        if understanding { return .thinking }
        return preview == nil ? .listening : .idle
    }

    package var line: String {
        #if os(iOS)
        if let pause = listener?.pauseLine { return pause }
        #endif
        if muted { return "마이크 꺼짐 · 마이크 켜기로 다시 듣기" }
        if waking { return Self.wakingLine }
        if asleep { return Self.asleepLine }
        if aside { return Self.asideLine }
        if isSpeaking, let sentence, !sentence.isEmpty { return sentence }
        if !hearing, understanding { return Self.understandingLine }
        if let notice = model.callNotice { return notice }
        if isWorking { return "생각하는 중…" }
        #if os(iOS)
        if preview == nil, awaitingMicrophone, listener?.running != true { return "마이크 준비 중…" }
        #endif
        return "듣는 중"
    }

    #if os(iOS)
    package func listen(transcriber: PhoneSegmentTranscribing, fileSource: HandsFreeFileSource? = nil) async {
        guard listener == nil, preview == nil, !ended else { return }
        model.stopSpeaking()
        let listener = PhoneCallListener(transcriber: transcriber)
        listener.fileSource = fileSource
        listener.detectorConfig = .call
        listener.onTrace = onTrace
        listener.onUtterance = { [weak self] utterance in self?.heard(utterance) }
        listener.liveShown = { [weak self] in self?.shownApproval }
        listener.onBargeIn = { [weak self] in
            self?.onTrace?("barge-in", nil)
            return self?.model.bargeIn()
        }
        listener.onBargeInSettled = { [weak self] id, words in self?.model.settleBargeIn(id, words: words) }
        listener.onBargeInSustained = { [weak self] id in self?.model.cutBargeIn(id) }
        listener.isSpeaking = { [weak self] in self?.model.isSpeaking ?? false }
        listener.spokenDuring = { [weak self] start, end in self?.model.spoken(from: start, to: end) ?? [] }
        listener.lastSpokenQuestion = { [weak self] in self?.model.lastSpokenQuestion }
        listener.currentApproval = { [weak self] in self?.model.pendingConversationApproval?.pendingApproval?.id }
        self.listener = listener
        await listener.open()
        awaitingMicrophone = false
    }

    package func toggleMute() { listener.map { $0.setMuted(!$0.muted) } }
    #else
    package func toggleMute() {}
    #endif

    package static func preview(_ state: String, model: DarvisViewModel) -> PhoneCallController {
        let open = model.phoneCallOpen
        let live = model.callLive
        let call = PhoneCallController(model: model, host: nil, startedAt: Date().addingTimeInterval(-252)) // pattern-ok:
        model.phoneCallOpen = open
        model.callLive = live
        call.preview = Preview(hearing: true)
        call.gateOn = true
        switch state {
        case "speaking":
            call.preview = Preview(speaking: true, sentence: "걸어서 8분 안에 두 곳 있어요. 오스테리아 도우가 리뷰가 더 좋아요.") // copy:fixture
            call.lastSaid = "근처 파스타집 찾아줘"
        case "ignored":
            call.preview = Preview()
            call.ignored = Ignored(id: UUID(), text: "여보 저녁 뭐 먹을까?")
            call.ignoredLines = ["여보 저녁 뭐 먹을까?"]
            call.asideAt = Date().addingTimeInterval(3600) // pattern-ok:
        case "approval":
            call.preview = Preview()
            call.waiting = PhoneCallWaiting(source: .approval(taskID: UUID(), approvalID: UUID(), digest: nil), who: "Darvis · 맥북",
                                            question: "메시지 앱에서 ‘엄마’에게 “7시에 도착해요”를 보낼까요?",
                                            options: [.init(number: 1, label: "이번만"), .init(number: 3, label: "거절")], speakable: true)
        case "understanding":
            call.preview = Preview(understanding: true)
        case "waking":
            call.preview = Preview()
            call.wake = .waking(connectingSince: nil)
        case "asleep":
            call.preview = Preview()
            call.wake = .asleep
        default: break
        }
        call.now = Date()
        return call
    }
}
