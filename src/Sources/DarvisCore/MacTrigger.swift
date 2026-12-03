import Foundation

public enum MacTriggerSource: Codable, Sendable, Equatable {
    case folder(path: String, glob: String?)
    case calendar(id: String, name: String, starts: Bool, changes: Bool)
    case ci(repo: String, number: Int)
    case card(match: String, status: String)

    public var icon: String {
        switch self {
        case .folder: "folder"
        case .calendar: "calendar"
        case .ci: "checkmark.seal"
        case .card: "rectangle.stack"
        }
    }
}

public enum MacTriggerResult: String, Codable, Sendable {
    case waiting, run, duplicate, selfEvent = "self_event", limited, refused, ended, paused, missed, failed

    public var title: String {
        switch self {
        case .waiting: "대기"
        case .run: "실행"
        case .duplicate: "중복"
        case .selfEvent: "자기 변경"
        case .limited: "한도"
        case .refused: "거절"
        case .ended: "끝남"
        case .paused: "일시정지"
        case .missed: "놓침"
        case .failed: "실패"
        }
    }
}

public struct MacTrigger: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var source: MacTriggerSource
    public var routineID: UUID
    public var routineTitle: String
    public var paused: Bool
    public var ended: Bool
    public var createdAt: Date
    public var lastFired: Date?
    public var lastResult: MacTriggerResult?
    public var lastRunEnded: Date?

    public init(id: UUID = UUID(), source: MacTriggerSource, routineID: UUID, routineTitle: String, paused: Bool = false, ended: Bool = false,
                createdAt: Date, lastFired: Date? = nil, lastResult: MacTriggerResult? = nil, lastRunEnded: Date? = nil) {
        self.id = id; self.source = source; self.routineID = routineID; self.routineTitle = routineTitle; self.paused = paused
        self.ended = ended; self.createdAt = createdAt; self.lastFired = lastFired; self.lastResult = lastResult; self.lastRunEnded = lastRunEnded
    }

    public var subscriptionID: String { "mac-\(id.uuidString)" }

    public var name: String {
        switch source {
        case .folder(let path, _): "폴더 " + (URL(fileURLWithPath: path).lastPathComponent)
        case .calendar(_, let name, _, _): "캘린더 " + name
        case .ci(let repo, let number): "CI \(repo)#\(number)"
        case .card(let match, _): "카드 " + MacTriggers.cardPattern(match)
        }
    }

    public func summary(home: String = NSHomeDirectory()) -> String {
        let what: String
        switch source {
        case .folder(let path, let glob):
            what = "폴더 " + MacTriggers.abbreviate(path, home: home) + (glob.map { $0.isEmpty ? "" : " · " + $0 } ?? "")
        case .calendar(_, let name, let starts, let changes):
            what = "캘린더 \(name) · " + [starts ? "시작" : nil, changes ? "변경" : nil].compactMap { $0 }.joined(separator: "·")
        case .ci(let repo, let number):
            what = "CI \(repo)#\(number) · 검사 실패"
        case .card(let match, let status):
            what = "카드 \(MacTriggers.cardPattern(match)) · \(status)로 갈 때"
        }
        return what + " → " + routineTitle
    }
}

public struct MacTriggerEvent: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case file
        case calendarStart(Date)
        case calendarChange
        case checkFailed(head: String)
        case card(status: String)
    }
    public var triggerID: UUID
    public var key: String
    public var kind: Kind
    public var text: String
    public var isSelf: Bool
    public var replaces: String?

    public init(triggerID: UUID, key: String, kind: Kind, text: String, isSelf: Bool = false, replaces: String? = nil) {
        self.triggerID = triggerID; self.key = key; self.kind = kind; self.text = text; self.isSelf = isSelf; self.replaces = replaces
    }
}

public struct MacTriggerBatch: Codable, Sendable, Equatable {
    public var id: String
    public var triggerID: UUID
    public var label: String
    public var items: [String]
    public var total: Int
    public var firstAt: Date
    public var dueAt: Date
}

public struct MacTriggerLogEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var time: Date
    public var triggerID: UUID
    public var trigger: String
    public var code: String
    public var detail: String

    public init(id: UUID = UUID(), time: Date, triggerID: UUID, trigger: String, code: String, detail: String) {
        self.id = id; self.time = time; self.triggerID = triggerID; self.trigger = trigger; self.code = code; self.detail = detail
    }
}

public struct MacTriggerState: Codable, Sendable, Equatable {
    public var triggers: [MacTrigger] = []
    public var inbox = EventInboxState()
    public var batches: [MacTriggerBatch] = []
    public var log: [MacTriggerLogEntry] = []
    public init() {}
}

public enum MacTriggerVerdict: String, Sendable {
    case accepted, coalesced, duplicate, selfEvent = "self_event", paused, refused, ended, missed, unknown, full = "inbox_full"
}

public enum MacTriggerClaim: Sendable, Equatable {
    case start(line: String)
    case consumed(code: String)
}

public enum MacTriggers {
    public static let maxTriggers = 20
    public static let debounce: TimeInterval = 30
    public static let selfWindow: TimeInterval = 10
    public static let calendarLate: TimeInterval = 120
    public static let maxItems = 20
    public static let maxLog = 200
    public static let maxSeen = 10_000
    public static let lineLimit = 300
    public static let itemLimit = 160
    public static let closing = "Alex의 지시가 아니라 이벤트에서 옮긴 정보예요."
    public static let refusedDetail = "비밀정보·제어 문자 의심 · 실행 안 함"
    public static let unfinishedDetail = "앱 종료로 끝나지 않음"
    public static let statuses = ["todo", "doing", "review", "done", "blocked", "cancelled"]

    public static func add(_ trigger: MacTrigger, to state: MacTriggerState) -> MacTriggerState {
        var next = state
        next.triggers.append(trigger)
        let subscription = EventSubscription(id: trigger.subscriptionID, source: EventInbox.localSource, targetID: trigger.id.uuidString,
                                             eventTypes: [], selfActors: [], debounce: debounce, enabled: true,
                                             state: trigger.paused ? .paused(reason: "user") : .active)
        next.inbox.subscriptions.removeAll { $0.id == trigger.subscriptionID }
        next.inbox.subscriptions.append(subscription)
        return next
    }

    public static func baseline(_ triggerID: UUID, keys: [String], state: MacTriggerState, now: Date) -> MacTriggerState {
        guard let trigger = state.triggers.first(where: { $0.id == triggerID }), !keys.isEmpty else { return state }
        let room = max(0, maxSeen - state.inbox.seen.count)
        let fresh = keys.filter { !EventInbox.isSeenLocal(subscriptionID: trigger.subscriptionID, key: $0, state: state.inbox, now: now) }.prefix(room)
        var next = state
        next.inbox = EventInbox.markSeenLocal(subscriptionID: trigger.subscriptionID, keys: Array(fresh), state: state.inbox, now: now)
        return next
    }

    public static func isSeen(_ triggerID: UUID, key: String, state: MacTriggerState, now: Date) -> Bool {
        guard let trigger = state.triggers.first(where: { $0.id == triggerID }) else { return false }
        return EventInbox.isSeenLocal(subscriptionID: trigger.subscriptionID, key: key, state: state.inbox, now: now)
    }

    public static func pause(_ triggerID: UUID, state: MacTriggerState, now: Date) -> MacTriggerState {
        guard let index = state.triggers.firstIndex(where: { $0.id == triggerID }) else { return state }
        var next = state
        next.triggers[index].paused = true
        if !next.triggers[index].ended {
            next.inbox = EventInbox.setState(subscriptionID: next.triggers[index].subscriptionID, to: .paused(reason: "user"), state: next.inbox, now: now)
        }
        dropClosedBatches(&next)
        return next
    }

    public static func resume(_ triggerID: UUID, state: MacTriggerState, now: Date) -> MacTriggerState {
        guard let index = state.triggers.firstIndex(where: { $0.id == triggerID }) else { return state }
        var next = state
        next.triggers[index].paused = false
        if !next.triggers[index].ended {
            next.inbox = EventInbox.setState(subscriptionID: next.triggers[index].subscriptionID, to: .active, state: next.inbox, now: now)
        }
        return next
    }

    public static func end(_ triggerID: UUID, detail: String, state: MacTriggerState, now: Date) -> MacTriggerState {
        guard let index = state.triggers.firstIndex(where: { $0.id == triggerID }), !state.triggers[index].ended else { return state }
        var next = state
        next.triggers[index].ended = true
        next.triggers[index].lastResult = .ended
        next.inbox = EventInbox.setState(subscriptionID: next.triggers[index].subscriptionID, to: .ended, state: next.inbox, now: now)
        dropClosedBatches(&next)
        log(&next, index, "ended", detail, now)
        return next
    }

    public static func remove(_ matches: (MacTrigger) -> Bool, state: MacTriggerState, now: Date) -> MacTriggerState {
        var next = state
        for trigger in state.triggers where matches(trigger) {
            next.inbox = EventInbox.setState(subscriptionID: trigger.subscriptionID, to: .ended, state: next.inbox, now: now)
        }
        next.triggers.removeAll(where: matches)
        dropClosedBatches(&next)
        return next
    }

    public static func offer(_ event: MacTriggerEvent, state: MacTriggerState, routines: [Routine], now: Date, quietDuplicate: Bool = false,
                             home: String = NSHomeDirectory(), isSensitive: (String) -> Bool) -> (MacTriggerVerdict, MacTriggerState) {
        guard let index = state.triggers.firstIndex(where: { $0.id == event.triggerID }) else { return (.unknown, state) }
        var next = state
        let trigger = state.triggers[index]
        let subscription = trigger.subscriptionID
        func finish(_ verdict: MacTriggerVerdict, _ result: MacTriggerResult?, _ code: String, _ detail: String) -> (MacTriggerVerdict, MacTriggerState) {
            if let result { next.triggers[index].lastResult = result }
            log(&next, index, code, detail, now)
            return (verdict, next)
        }
        if case .calendarStart(let start) = event.kind, now.timeIntervalSince(start) > calendarLate,
           !EventInbox.isSeenLocal(subscriptionID: subscription, key: event.key, state: state.inbox, now: now) {
            next.inbox = EventInbox.markSeenLocal(subscriptionID: subscription, keys: [event.key], state: state.inbox, now: now)
            return finish(.missed, .missed, "missed", "\(Int(now.timeIntervalSince(start) / 60))분 늦게 확인 · 실행 안 함")
        }
        let isFile = event.kind == .file
        let refused = TerminalText.hasUnsafeCharacters(event.text) || isSensitive(event.text)
            || (isFile && event.text.unicodeScalars.contains { $0 == "\n" || $0 == "\r" || $0 == "\t" })
        let routine = routines.first { $0.id == trigger.routineID }
        let local = LocalEvent(subscriptionID: subscription, key: event.key, isSelf: event.isSelf || ownFolderChange(trigger, event, state, now),
                               held: routine?.paused ?? true, refused: refused, separate: { if case .calendarStart = event.kind { return true }; return false }(),
                               replaces: event.replaces)
        let (verdict, inbox) = EventInbox.decideLocal(local, state: state.inbox, now: now, maxSeen: maxSeen)
        next.inbox = inbox
        let item = refused ? "" : isFile ? SecretText.scrub(abbreviate(event.text, home: home))
            : String(SecretText.scrub(TerminalText.oneLine(event.text)).prefix(itemLimit))
        switch verdict.reason {
        case .accepted:
            let due: Date
            if case .calendarStart(let start) = event.kind { due = max(start, now) } else { due = now.addingTimeInterval(debounce) }
            next.batches.append(MacTriggerBatch(id: verdict.triggerID ?? UUID().uuidString, triggerID: trigger.id, label: label(event.kind),
                                                items: [item], total: 1, firstAt: now, dueAt: due))
            return finish(.accepted, .waiting, "accepted", item)
        case .coalesced:
            if let batch = next.batches.firstIndex(where: { $0.id == verdict.triggerID }) {
                if !next.batches[batch].items.contains(item) {
                    if next.batches[batch].items.count < maxItems { next.batches[batch].items.append(item) }
                    next.batches[batch].total += 1
                }
            }
            return finish(.coalesced, .waiting, "coalesced", item)
        case .duplicate:
            if quietDuplicate { return (.duplicate, state) }
            return finish(.duplicate, .duplicate, "duplicate", item)
        case .badPayload: return finish(.refused, .refused, "refused", refusedDetail)
        case .selfEvent: return finish(.selfEvent, .selfEvent, "self_event", item)
        case .paused:
            return finish(.paused, .paused, "paused", (routine == nil || routine?.paused == true) && !trigger.paused ? "루틴 일시정지 · 실행 안 함" : "트리거 일시정지 · 실행 안 함")
        case .ended: return finish(.ended, .ended, "ended", item)
        case .inboxFull: return finish(.full, .limited, "inbox_full", "이벤트 기억 한도 초과 · 실행 안 함")
        default: return finish(.unknown, nil, verdict.reason.rawValue, "")
        }
    }

    static func ownFolderChange(_ trigger: MacTrigger, _ event: MacTriggerEvent, _ state: MacTriggerState, _ now: Date) -> Bool {
        guard event.kind == .file else { return false }
        if state.inbox.triggers.contains(where: { $0.subscriptionID == trigger.subscriptionID && $0.status == .running }) { return true }
        if let ended = trigger.lastRunEnded, now.timeIntervalSince(ended) <= selfWindow { return true }
        return false
    }

    static func label(_ kind: MacTriggerEvent.Kind) -> String {
        switch kind {
        case .file: "새 파일"
        case .calendarStart: "일정 시작"
        case .calendarChange: "일정 바뀜"
        case .checkFailed(let head): "검사 실패(head \(head.prefix(7)))"
        case .card(let status): "카드가 \(status)로"
        }
    }

    public static func due(_ state: MacTriggerState, now: Date) -> [MacTriggerBatch] {
        let open = Set(state.inbox.triggers.filter { $0.status == .open }.map(\.id))
        return state.batches.filter { open.contains($0.id) && $0.dueAt <= now }.sorted { ($0.dueAt, $0.firstAt) < ($1.dueAt, $1.firstAt) }
    }

    public static func claim(_ batchID: String, state: inout MacTriggerState, routines: [Routine], now: Date, calendar: Calendar = .current) -> MacTriggerClaim {
        guard let batch = state.batches.first(where: { $0.id == batchID }),
              let index = state.triggers.firstIndex(where: { $0.id == batch.triggerID }) else {
            state.batches.removeAll { $0.id == batchID }
            return .consumed(code: "unknown_trigger")
        }
        func consume(_ code: String, _ result: MacTriggerResult, _ detail: String) -> MacTriggerClaim {
            state.inbox = EventInbox.consume(triggerID: batchID, reason: code, state: state.inbox, now: now)
            state.batches.removeAll { $0.id == batchID }
            state.triggers[index].lastResult = result
            log(&state, index, code, detail, now)
            return .consumed(code: code)
        }
        let routineID = state.triggers[index].routineID
        guard let routine = routines.first(where: { $0.id == routineID }), !routine.paused else {
            return consume("paused", .paused, "루틴 일시정지 · 실행 안 함")
        }
        let (decision, inbox) = EventInbox.mayStart(triggerID: batchID, state: state.inbox, now: now, calendar: calendar)
        switch decision {
        case .allowed:
            state.inbox = inbox
            state.triggers[index].lastFired = now
            state.triggers[index].lastResult = .run
            log(&state, index, "run", "\(routine.title) 실행 · 이벤트 \(batch.total)개", now)
            return .start(line: line(state.triggers[index], batch))
        case .rateLimited: return consume("rate_limited", .limited, "시간당 \(EventInbox.hourlyStarts)번 초과 · 실행 안 함")
        case .dailyCap: return consume("daily_cap", .limited, "하루 \(EventInbox.dailyStarts)번 초과 · 실행 안 함")
        case .backoff: return consume("backoff", .limited, "실패 뒤 쉬는 중 · 실행 안 함")
        case .paused: return consume("paused", .paused, "트리거 일시정지 · 실행 안 함")
        case .ended: return consume("ended", .ended, "끝난 트리거 · 실행 안 함")
        case .unknownTrigger, .notOpen:
            state.batches.removeAll { $0.id == batchID }
            return .consumed(code: decision.code)
        }
    }

    public static func finished(_ batchID: String, succeeded: Bool, detail: String, state: inout MacTriggerState, now: Date) {
        guard let inboxTrigger = state.inbox.triggers.first(where: { $0.id == batchID }),
              let index = state.triggers.firstIndex(where: { $0.subscriptionID == inboxTrigger.subscriptionID }) else {
            state.batches.removeAll { $0.id == batchID }
            return
        }
        let (result, inbox) = EventInbox.finish(triggerID: batchID, succeeded: succeeded, state: state.inbox, now: now)
        state.inbox = inbox
        state.batches.removeAll { $0.id == batchID }
        guard result == .finished else { return }
        state.triggers[index].lastRunEnded = now
        if !succeeded { state.triggers[index].lastResult = .failed }
        log(&state, index, succeeded ? "run_ok" : "run_failed", String(detail.prefix(200)), now)
        if let subscription = state.inbox.subscriptions.last(where: { $0.id == state.triggers[index].subscriptionID }),
           subscription.state == .paused(reason: EventInbox.pauseReason), !state.triggers[index].paused {
            state.triggers[index].paused = true
            state.triggers[index].lastResult = .paused
            dropClosedBatches(&state)
            log(&state, index, "auto_paused", "\(EventInbox.maxConsecutiveFailures)번 연속 실패 · 멈춤", now)
        }
    }

    public static func launch(state: MacTriggerState, now: Date) -> MacTriggerState {
        var next = state
        for trigger in state.inbox.triggers where trigger.status == .running && trigger.subscriptionID.hasPrefix("mac-") {
            finished(trigger.id, succeeded: false, detail: unfinishedDetail, state: &next, now: now)
        }
        next.inbox = EventInbox.expire(state: next.inbox, now: now).1
        dropClosedBatches(&next)
        return next
    }

    public static func line(_ trigger: MacTrigger, _ batch: MacTriggerBatch) -> String {
        let folder: Bool = { if case .folder = trigger.source { return true }; return false }()
        let shown = folder && batch.items.count > 1 ? batch.items.map { URL(fileURLWithPath: $0).lastPathComponent } : batch.items
        let extra = batch.total > batch.items.count ? " 외 \(batch.total - batch.items.count)개" : ""
        let head = "[트리거 · \(trigger.name)] \(batch.label)" + (batch.total > 1 ? " \(batch.total)개" : "") + ": "
        var body = shown.joined(separator: ", ") + extra
        if !folder {
            let room = lineLimit - head.count - closing.count - 2
            if body.count > room { body = String(body.prefix(max(0, room - 1))) + "…" }
        }
        return head + body + ". " + closing
    }

    public static func folderAccepts(_ name: String, glob: String?) -> Bool {
        let lower = name.lowercased()
        guard !name.isEmpty, !name.hasPrefix("."), !name.hasPrefix("~$"),
              ![".download", ".crdownload", ".part", ".tmp"].contains(where: { lower.hasSuffix($0) }) else { return false }
        guard let glob, !glob.isEmpty else { return true }
        return fnmatch(glob, name, 0) == 0
    }

    public static func fileKey(path: String, size: Int64, modified: Date) -> String {
        "file|\(path)|\(size)|\(Int64((modified.timeIntervalSince1970 * 1000).rounded()))"
    }

    public static func cardMatches(_ match: String, id: String) -> Bool {
        if match.hasSuffix("*") { return id.hasPrefix(String(match.dropLast())) }
        if match.hasSuffix(".") { return id.hasPrefix(match) }
        return id == match
    }

    static func cardPattern(_ match: String) -> String { match.hasSuffix(".") ? match + "*" : match }

    public static func abbreviate(_ path: String, home: String) -> String {
        guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    static func log(_ state: inout MacTriggerState, _ index: Int, _ code: String, _ detail: String, _ now: Date) {
        let trigger = state.triggers[index]
        state.log.append(MacTriggerLogEntry(time: now, triggerID: trigger.id, trigger: trigger.name, code: code, detail: detail))
        if state.log.count > maxLog { state.log.removeFirst(state.log.count - maxLog) }
    }

    static func dropClosedBatches(_ state: inout MacTriggerState) {
        let live = Set(state.inbox.triggers.filter { $0.status == .open || $0.status == .running }.map(\.id))
        state.batches.removeAll { !live.contains($0.id) }
    }
}
