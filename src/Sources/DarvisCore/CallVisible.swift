import Foundation

public enum CallVisible {
    public static let countdown: TimeInterval = 2
    public static let pickerTimeout: TimeInterval = 8
    public static let sentHold: TimeInterval = 1.5
    public static let maxPicks = 5
    public static let cardBudget: TimeInterval = 0.3
    public static let replyStartBudget: TimeInterval = 0.3

    public static let sendNowTitle = "지금 보내기"
    public static let cancelTitle = "취소"
    public static let confirmTitle = "1 · 보내기"
    public static let pickerHead = "어느 작업이요?"
    public static let pickerHint = "‘첫 번째’, ‘2번’처럼 말하거나 숫자를 누르세요 · esc 취소"
    public static let pickerClosed = "나중에 다시 말해 주세요"
    public static let openTitle = "열기"
    public static let continueTitle = "이어서 말하기"
    public static let sentBanner = "지금 보냄"

    public static func laneLabel(_ lane: CallJobLane?) -> String {
        lane == .coding ? "코딩" : "조사"
    }

    public static func isRisky(_ text: String) -> Bool {
        SpokenApprovalGate.actionClass(in: text) != nil
    }

    public static func oneLine(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = flat.firstIndex(where: { ".!?。".contains($0) }) {
            return String(flat[...index])
        }
        if flat.count > 80 { return String(flat.prefix(80)) }
        return flat
    }

    public static func clipStatus(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var stops = 0
        var end: String.Index?
        for index in flat.indices where ".!?。".contains(flat[index]) {
            stops += 1
            if stops == 2 { end = index; break }
        }
        let clipped = end.map { String(flat[...$0]) } ?? flat
        if clipped.count > 60 { return String(clipped.prefix(60)) }
        return clipped
    }

    public static func relative(_ date: Date?, now: Date) -> String {
        guard let date else { return "방금" }
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "방금" }
        return "\(max(1, Int(seconds / 60)))분 전"
    }

    public static func countdownLine(remaining: TimeInterval) -> String {
        let seconds = Int(ceil(remaining - 0.001))
        if seconds >= 2 { return "2초 뒤 보내요" }
        if seconds == 1 { return "1초 뒤 보내요" }
        return "지금 보내요"
    }

    public static func statusWord(_ state: CallJobState) -> String { state.title }

    public static func pickerRows(jobs: [CallJobSnapshot], now: Date) -> [CallPickerRow] {
        let active = jobs.filter(\.state.isActive).sorted {
            ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast)
        }
        return active.prefix(maxPicks).enumerated().map { offset, job in
            let index = offset + 1
            let summary = job.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let name = summary.isEmpty ? job.text : summary
            let line = "\(index) · \(job.id)번 · \(name) · \(laneLabel(job.lane)) · \(relative(job.startedAt, now: now))"
            return CallPickerRow(id: index, jobID: job.id, line: line)
        }
    }

    public static func makeSend(kind: CallVisibleKind, jobs: [CallJobSnapshot], nextID: String, say: String, draft: CallJobDraft? = nil) -> CallVisibleSend {
        let id: String
        let body: String
        let stateWord: String
        let lane: CallJobLane?
        switch kind {
        case .newJob(let text):
            id = nextID
            body = text
            stateWord = StatusWord.waiting
            lane = draft?.assignment.lane ?? CallJobPool.lane(text)
        case .steer(let jobID, let text):
            id = jobID
            body = text
            let job = jobs.first { $0.id == jobID }
            stateWord = job?.state.title ?? StatusWord.working
            lane = job?.lane ?? CallJobPool.lane(text)
        case .cancel(let jobID):
            id = jobID
            body = ""
            let job = jobs.first { $0.id == jobID }
            stateWord = job?.state.title ?? StatusWord.stopped
            lane = job?.lane
        }
        var line = say
        if (line.contains("어느") || line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty), !id.isEmpty {
            line = "\(id)번에 보낼게요"
        }
        let name: String
        if case .newJob = kind, let draft { name = " · " + draft.assignment.displayName } else { name = "" }
        let recipient = "→ \(id)번\(name) · \(laneLabel(lane)) · \(stateWord)"
        return CallVisibleSend(kind: kind, say: oneLine(line), recipient: recipient, risky: isRisky(body), body: body, draft: draft)
    }

    public static func route(_ send: CallVisibleSend, riskyHeld: Bool) -> CallVisibleRoute {
        if case .cancel = send.kind { return .immediate }
        if !send.risky { return .countdown }
        return riskyHeld ? .held : .immediate
    }

    public static func caption(_ face: CallVisibleFace) -> String? {
        switch face {
        case .none: return nil
        case .routing(let card): return card.say
        case .picker(let card): return card.head
        case .status(let card): return card.body
        case .sent: return sentBanner
        case .closed(let line): return line
        }
    }
}

public enum CallVisibleFace: Equatable, Sendable {
    case none
    case routing(CallRoutingCard)
    case picker(CallPickerCard)
    case status(CallStatusCard)
    case sent
    case closed(String)
}

public struct CallRoutingCard: Equatable, Sendable {
    public var recipient: String
    public var say: String
    public var countdown: String
    public var phase: CallRoutingPhase
    public var showsTimer: Bool
    public var progress: Double
    public var token: UInt64

    public init(recipient: String, say: String, countdown: String, phase: CallRoutingPhase, showsTimer: Bool, progress: Double,
                token: UInt64 = 0) {
        self.recipient = recipient
        self.say = say
        self.countdown = countdown
        self.phase = phase
        self.showsTimer = showsTimer
        self.progress = progress
        self.token = token
    }
}

public struct CallPickerRow: Equatable, Sendable, Identifiable {
    public var id: Int
    public var jobID: String
    public var line: String

    public init(id: Int, jobID: String, line: String) {
        self.id = id
        self.jobID = jobID
        self.line = line
    }
}

public struct CallPickerCard: Equatable, Sendable {
    public var head: String
    public var hint: String
    public var rows: [CallPickerRow]
    public var token: UInt64

    public init(head: String, hint: String, rows: [CallPickerRow], token: UInt64 = 0) {
        self.head = head
        self.hint = hint
        self.rows = rows
        self.token = token
    }
}

public struct CallStatusCard: Equatable, Sendable {
    public var jobID: String
    public var head: String
    public var body: String

    public init(jobID: String, head: String, body: String) {
        self.jobID = jobID
        self.head = head
        self.body = body
    }
}

public enum CallVisibleKind: Equatable, Sendable {
    case newJob(String)
    case steer(jobID: String, text: String)
    case cancel(jobID: String)
}

public struct CallVisibleSend: Equatable, Sendable {
    public let draft: CallJobDraft?
    public var kind: CallVisibleKind
    public var say: String
    public var recipient: String
    public var risky: Bool
    public var body: String

    public init(kind: CallVisibleKind, say: String, recipient: String, risky: Bool, body: String, draft: CallJobDraft? = nil) {
        self.draft = draft
        self.kind = kind
        self.say = say
        self.recipient = recipient
        self.risky = risky
        self.body = body
    }
}

public enum CallVisibleOffer: Equatable, Sendable {
    case countdown(CallVisibleSend)
    case immediate(CallVisibleSend)
    case held(CallVisibleSend)
    case picker(kind: CallVisibleKind, say: String)
    case status(jobID: String?, say: String)
    case chat(String)
}

public enum CallRoutingPhase: String, Equatable, Sendable {
    case waiting = "보내기 대기"
    case sentNow = "지금 보냄"
    case cancelled = "취소됨"
    case held = "확인 필요"
    case sent = "보냄"
    case idle = ""
}

public enum CallVisibleRoute: Equatable, Sendable {
    case countdown
    case held
    case immediate
}

public enum CallVisibleHear: Equatable, Sendable {
    case taken
    case pass
    case arm(CallVisibleSend)
    case commit(CallVisibleSend)
    case blocked(String)
}

public enum CallShortReply {
    public static let lines: [String] = [
        "네, 보냈어요",
        "여기요",
        "어느 거요?",
        "수고하셨어요",
        "볼게요.",
        "한번 볼게요.",
        "화면 볼게요.",
        "할게요.",
        "바로 할게요.",
        "해 볼게요.",
        "찾아볼게요.",
        "알아볼게요.",
        "확인해 볼게요.",
        "잠깐만요.",
        "잠시만요.",
        "네, 잠깐만요.",
        "네",
        "알겠어요",
        "바로 볼게요",
        "2초 뒤 보내요",
        "1초 뒤 보내요",
        "지금 보내요",
        "취소했어요",
        "나중에 다시 말해 주세요",
        "어느 작업이요?",
        "지금 하는 일이 없어요",
        "그 번호의 작업은 없어요",
        "보낼게요",
        "멈출게요",
        "이어서 말할게요"
    ]

    private static let lock = NSLock()
    private static var cache: [String: String] = [:]

    public static func warm() {
        lock.lock()
        defer { lock.unlock() }
        guard cache.isEmpty else { return }
        for (index, line) in lines.enumerated() {
            cache[String(index + 1)] = line
            cache[line] = line
        }
    }

    public static func forget() {
        lock.lock()
        cache = [:]
        lock.unlock()
    }

    public static func lookup(_ key: String, started: Date = Date()) -> String? {
        warm()
        if Date().timeIntervalSince(started) > CallVisible.replyStartBudget { return nil }
        lock.lock()
        let hit = cache[key]
        lock.unlock()
        return hit
    }
}

public struct CallLatency: Sendable {
    public var speechEndedAt: Date?
    public var textMs: Int?
    public var soundMs: Int?
    public var cardMs: Int?
    public var cardLate = false

    public init() {}

    public mutating func noteSpeechEnded(at date: Date) {
        speechEndedAt = date
        textMs = nil
        soundMs = nil
    }

    public mutating func noteTranscript(at date: Date) {
        guard let start = speechEndedAt, textMs == nil else { return }
        textMs = Self.milliseconds(date.timeIntervalSince(start))
    }

    public mutating func noteSound(at date: Date) {
        guard let start = speechEndedAt, soundMs == nil else { return }
        soundMs = Self.milliseconds(date.timeIntervalSince(start))
    }

    public mutating func noteCard(elapsed: TimeInterval) {
        cardMs = Self.milliseconds(elapsed)
        cardLate = elapsed > CallVisible.cardBudget
    }

    public var line: String {
        var parts: [String] = []
        if let textMs { parts.append("speech-text \(textMs)ms") }
        if let soundMs { parts.append("speech-sound \(soundMs)ms") }
        if let cardMs {
            var part = "decision-card \(cardMs)ms"
            if cardLate { part += " late" }
            parts.append(part)
        }
        return parts.joined(separator: " ")
    }

    private static func milliseconds(_ seconds: TimeInterval) -> Int {
        Int((seconds * 1000).rounded())
    }
}

@MainActor
public final class CallVisibleSession {
    private enum Card {
        case idle
        case countdown(CallVisibleSend, started: Date, face: CallRoutingCard)
        case held(CallVisibleSend, token: UInt64)
        case picker(kind: CallVisibleKind, say: String, face: CallPickerCard, shownAt: Date)
        case status(CallStatusCard)
        case flash(CallVisibleFace, phase: CallRoutingPhase, until: Date)
    }
    private var card = Card.idle
    private var flashAfterSend = false
    private var lastToken: UInt64 = 0

    private func freshToken() -> UInt64 {
        lastToken &+= 1
        return lastToken
    }

    public var token: UInt64? {
        switch card {
        case .countdown(_, _, let face): face.token
        case .held(_, let token): token
        case .picker(_, _, let face, _): face.token
        case .idle, .status, .flash: nil
        }
    }

    public var phase: CallRoutingPhase {
        switch card {
        case .countdown: .waiting
        case .held: .held
        case .flash(_, let phase, _): phase
        case .idle, .picker, .status: .idle
        }
    }
    public var face: CallVisibleFace {
        switch card {
        case .idle: .none
        case .countdown(_, _, let face): .routing(face)
        case .held(let send, let token): .routing(Self.heldFace(send, token: token))
        case .picker(_, _, let face, _): .picker(face)
        case .status(let face): .status(face)
        case .flash(let face, _, _): face
        }
    }
    public var pending: CallVisibleSend? {
        switch card {
        case .countdown(let send, _, _), .held(let send, _): send
        default: nil
        }
    }
    public var countdownStarted: Date? { if case .countdown(_, let started, _) = card { started } else { nil } }
    public var flashUntil: Date? { if case .flash(_, _, let until) = card { until } else { nil } }
    public private(set) var shownAt: Date?
    public private(set) var cardLate = false
    public private(set) var decisionToCardMs: Int?
    public private(set) var continueJobID: String?
    private var jobs: [CallJobSnapshot] = []
    private var declinedFollowUp: String?

    public init() {}

    public var countdownSend: CallVisibleSend? {
        if case .countdown(let send, _, _) = card { return send }
        return nil
    }

    public var blocksUtterance: Bool {
        switch card {
        case .countdown, .held, .picker: true
        case .flash(let face, _, _): face == .sent
        case .idle, .status: false
        }
    }

    public func reset() {
        card = .idle
        shownAt = nil
        cardLate = false
        decisionToCardMs = nil
        continueJobID = nil
        jobs = []
    }

    public func present(_ offer: CallVisibleOffer, jobs: [CallJobSnapshot], decidedAt: Date, now: Date) {
        self.jobs = jobs
        let elapsed = now.timeIntervalSince(decidedAt)
        decisionToCardMs = Int((elapsed * 1000).rounded())
        cardLate = elapsed > CallVisible.cardBudget
        shownAt = now
        switch offer {
        case .countdown(let send):
            showCountdown(send, now: now)
        case .immediate, .chat:
            card = .idle
        case .held(let send):
            card = .held(send, token: freshToken())
        case .picker(let kind, let say):
            showPicker(kind: kind, say: say, jobs: jobs, now: now)
        case .status(let jobID, let say):
            showStatus(jobID: jobID, say: say, jobs: jobs, now: now)
        }
    }

    public func tick(now: Date) {
        switch card {
        case .flash(_, _, let until) where until <= now:
            card = .idle
        case .picker(_, _, _, let shown) where now.timeIntervalSince(shown) >= CallVisible.pickerTimeout:
            flash(.closed(CallVisible.pickerClosed), .sent, now: now)
        case .countdown(let send, let started, var face) where face.showsTimer:
            let remaining = max(0, CallVisible.countdown - now.timeIntervalSince(started))
            face.countdown = CallVisible.countdownLine(remaining: remaining)
            face.progress = remaining / CallVisible.countdown
            card = .countdown(send, started: started, face: face)
        default:
            break
        }
    }

    public func fire(now: Date) -> CallVisibleSend? {
        guard case .countdown(let send, let started, _) = card else { return nil }
        guard now.timeIntervalSince(started) + 0.001 >= CallVisible.countdown else { return nil }
        flash(.closed("보냄"), .sent, afterSend: true, now: now)
        return send
    }

    public func sendNow(now: Date) -> CallVisibleSend? {
        guard let token else { return nil }
        return sendNow(token: token, now: now)
    }

    public func sendNow(token: UInt64, now: Date) -> CallVisibleSend? {
        guard case .countdown(let send, _, let face) = card, face.token == token, !send.risky else { return nil }
        flash(.sent, .sentNow, afterSend: true, now: now)
        return send
    }

    public func confirmHeld(now: Date) -> CallVisibleSend? {
        guard let token else { return nil }
        return confirmHeld(token: token, now: now)
    }

    public func confirmHeld(token: UInt64, now: Date) -> CallVisibleSend? {
        guard case .held(let send, let shown) = card, shown == token else { return nil }
        flash(.sent, .sentNow, afterSend: true, now: now)
        return send
    }

    public func pick(_ rowID: Int, token: UInt64, now: Date) -> CallVisibleHear {
        guard case .picker(_, _, let face, _) = card, face.token == token else { return .pass }
        return pick(rowID, now: now)
    }

    public func cancel(now: Date) {
        flash(.closed("취소됨"), .cancelled, now: now)
    }

    public func pinContinue(_ jobID: String) {
        continueJobID = jobID
    }

    public func takeContinue() -> String? {
        let id = continueJobID
        continueJobID = nil
        return id
    }

    public func lineOnCard(_ text: String, typed: Bool) -> CallCardLine {
        switch card {
        case .idle, .status:
            return .route
        case .countdown(let send, _, _):
            if isCancelWord(text) || SpokenApprovalAnswer.normalized(text) == "지금보내기" { return .control }
            if case .cancel = send.kind { return .keep(reason: CallCardReason.justSent) }
            return .join
        case .held(let send, _):
            if isCancelWord(text) { return .control }
            let klass = SpokenApprovalGate.actionClass(in: send.body)
            let tapOnly = SpokenApprovalGate.tapOnlyClass(in: send.body)
            switch SpokenApprovalAnswer.hear(text, actionClass: klass, tapOnly: tapOnly, typed: typed) {
            case .answer(let answer) where answer.choice != 3 || Self.startsWithNo(text) || answer.followUp == nil: return .control
            default: return .keep(reason: CallCardReason.held)
            }
        case .picker:
            if isCancelWord(text) || pickerIndex(text, typed: typed) != nil { return .control }
            return .keep(reason: CallCardReason.picker)
        case .flash:
            return holdsLines && !typed ? .keep(reason: CallCardReason.justSent) : .route
        }
    }

    public var holdsLines: Bool {
        switch card {
        case .countdown, .held, .picker: true
        case .flash: flashAfterSend
        case .idle, .status: false
        }
    }

    public func restartCountdown(_ send: CallVisibleSend, now: Date) {
        guard case .countdown = card else { return }
        var shown = send
        shown.say = CallVisible.oneLine(send.body)
        showCountdown(shown, now: now)
    }

    public func hear(_ text: String, typed: Bool, now: Date) -> CallVisibleHear {
        switch card {
        case .held(let send, _): hearHeld(text, send: send, typed: typed, now: now)
        case .picker: hearPicker(text, typed: typed, now: now)
        case .countdown: hearWaiting(text, now: now)
        default: .pass
        }
    }

    private func flash(_ face: CallVisibleFace, _ phase: CallRoutingPhase, afterSend: Bool = false, now: Date) {
        card = .flash(face, phase: phase, until: now.addingTimeInterval(CallVisible.sentHold))
        flashAfterSend = afterSend
    }

    private func showCountdown(_ send: CallVisibleSend, now: Date) {
        card = .countdown(send, started: now, face: CallRoutingCard(
            recipient: send.recipient,
            say: send.say,
            countdown: CallVisible.countdownLine(remaining: CallVisible.countdown),
            phase: .waiting,
            showsTimer: true,
            progress: 1,
            token: freshToken()
        ))
    }

    private static func heldFace(_ send: CallVisibleSend, token: UInt64) -> CallRoutingCard {
        CallRoutingCard(
            recipient: send.recipient,
            say: send.say,
            countdown: SpokenApprovalGate.tapLine,
            phase: .held,
            showsTimer: false,
            progress: 1,
            token: token
        )
    }

    private func showPicker(kind: CallVisibleKind, say: String, jobs: [CallJobSnapshot], now: Date) {
        let rows = CallVisible.pickerRows(jobs: jobs, now: now)
        guard !rows.isEmpty else { flash(.closed(CallVisible.pickerClosed), .sent, now: now); return }
        card = .picker(kind: kind, say: say, face: CallPickerCard(head: CallVisible.pickerHead, hint: CallVisible.pickerHint, rows: rows,
                                                                       token: freshToken()),
                       shownAt: now)
    }

    private func showStatus(jobID: String?, say: String, jobs: [CallJobSnapshot], now: Date) {
        let job = jobs.first { $0.id == jobID } ?? jobs.first { $0.state.isActive }
        guard let job else { flash(.closed(CallVisible.clipStatus(say)), .sent, now: now); return }
        let summary = job.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = summary.isEmpty ? CallVisible.oneLine(job.text) : summary
        card = .status(CallStatusCard(
            jobID: job.id,
            head: "\(job.id)번 · \(name) · \(CallVisible.statusWord(job.state))",
            body: CallVisible.clipStatus(say)
        ))
    }

    private func hearPicker(_ text: String, typed: Bool, now: Date) -> CallVisibleHear {
        if let index = pickerIndex(text, typed: typed) { return pick(index, now: now) }
        if isCancelWord(text) {
            cancel(now: now)
            return .taken
        }
        return .pass
    }

    private func hearWaiting(_ text: String, now: Date) -> CallVisibleHear {
        if isCancelWord(text) {
            cancel(now: now)
            return .taken
        }
        if SpokenApprovalAnswer.normalized(text) == "지금보내기" {
            if let send = sendNow(now: now) { return .commit(send) }
            return .taken
        }
        return .pass
    }

    private func hearHeld(_ text: String, send: CallVisibleSend, typed: Bool, now: Date) -> CallVisibleHear {
        if isCancelWord(text) {
            cancel(now: now)
            return .taken
        }
        if isOrdinalThree(text) { return .pass }
        let klass = SpokenApprovalGate.actionClass(in: send.body)
        let tapOnly = SpokenApprovalGate.tapOnlyClass(in: send.body)
        let heard = SpokenApprovalAnswer.hear(text, actionClass: klass, tapOnly: tapOnly, typed: typed)
        switch heard {
        case .answer(let answer) where answer.choice == 1:
            if typed { return commitHeld(send, now: now) }
            if (klass == .pay || klass == .delete) && tapOnly == nil { return commitHeld(send, now: now) }
            return .taken
        case .answer(let answer) where answer.choice == 3 && Self.startsWithNo(text):
            cancel(now: now)
            declinedFollowUp = answer.followUp
            return .taken
        default:
            return .taken
        }
    }

    static func startsWithNo(_ text: String) -> Bool {
        let flat = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return flat.range(of: #"^(?:아니|아뇨|안\s*돼|하지\s*마|no(?=$|[\s,.!?]))"#, options: .regularExpression) != nil
    }

    public func takeDeclinedFollowUp() -> String? {
        defer { declinedFollowUp = nil }
        return declinedFollowUp
    }

    private func pick(_ index: Int, now: Date) -> CallVisibleHear {
        guard case .picker(let kind, let say, let face, _) = card, let row = face.rows.first(where: { $0.id == index }) else { return .pass }
        let send = CallVisible.makeSend(kind: filled(kind, jobID: row.jobID), jobs: jobs, nextID: row.jobID, say: say)
        if case .cancel = send.kind { return commitHeld(send, now: now) }
        if send.risky {
            card = .held(send, token: freshToken())
            return .blocked(SpokenApprovalGate.tapLine)
        }
        showCountdown(send, now: now)
        return .arm(send)
    }

    private func filled(_ kind: CallVisibleKind?, jobID: String) -> CallVisibleKind {
        switch kind {
        case .cancel:
            return .cancel(jobID: jobID)
        case .steer(_, let text):
            return .steer(jobID: jobID, text: text)
        case .newJob(let text):
            return .steer(jobID: jobID, text: text)
        case nil:
            return .steer(jobID: jobID, text: "")
        }
    }

    private func commitHeld(_ send: CallVisibleSend, now: Date) -> CallVisibleHear {
        flash(.sent, .sentNow, afterSend: true, now: now)
        return .commit(send)
    }

    private func pickerIndex(_ text: String, typed: Bool) -> Int? {
        if isOrdinalThree(text) { return 3 }
        if let row = spokenRow(text) { return row }
        let flat = SpokenApprovalAnswer.normalized(text)
        if typed, let number = Int(flat), (1...CallVisible.maxPicks).contains(number) { return number }
        switch SpokenApprovalAnswer.hear(text, actionClass: nil, typed: false) {
        case .answer(let answer) where answer.choice == 1 || answer.choice == 2:
            return answer.choice
        default:
            return nil
        }
    }

    private func isOrdinalThree(_ text: String) -> Bool {
        let flat = SpokenApprovalAnswer.normalized(text)
        return flat == "3번" || flat == "세번째" || flat == "세번째로" || flat == "삼번"
    }

    private func spokenRow(_ text: String) -> Int? {
        switch SpokenApprovalAnswer.normalized(text) {
        case "4번", "네번째", "네번째로", "사번": 4
        case "5번", "다섯번째", "다섯번째로", "오번": 5
        default: nil
        }
    }

    private func isCancelWord(_ text: String) -> Bool {
        let flat = SpokenApprovalAnswer.normalized(text)
        return ["취소", "취소해줘", "아니야", "아니요", "아니", "잠깐", "잠깐만"].contains(flat)
    }
}
