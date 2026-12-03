import Foundation
import DarvisCore

public final class CourierDesk: @unchecked Sendable {
    public static let shared = CourierDesk()
    public static let maxOpen = 6
    public static let keepFinished: TimeInterval = 10 * 60
    public static let keepFinishedEnroll: TimeInterval = 24 * 60 * 60
    public static let resultGrace: TimeInterval = 30 * 60
    public static let maxFinished = 20
    public static let maxWait: TimeInterval = 55

    public enum Opened: Equatable { case opened, invalid, duplicate, full }
    public enum Waited: Equatable { case answer(Data), none, gone }

    private struct Entry {
        var ask: CourierPhone.Ask
        var state: CourierPhone.State = .open
        var code: String?
        var answer: Data?
        var delivered = false
        var finishedAt: Date?
        let signal = DispatchSemaphore(value: 0)
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var listeners: [UUID: @Sendable (CourierPhone.Ask) -> Void] = [:]
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    @discardableResult
    public func listen(_ body: @escaping @Sendable (CourierPhone.Ask) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { listeners[id] = body }
        return id
    }

    public func stopListening(_ id: UUID) { _ = lock.withLock { listeners.removeValue(forKey: id) } }

    public func open(_ body: Data) -> Opened {
        guard body.count <= AgentInbox.maxBodyBytes,
              let ask = (try? JSONDecoder().decode(CourierPhone.Ask.self, from: body))?.validated(now: now()) else { return .invalid }
        let (result, told) = lock.withLock { () -> (Opened, [@Sendable (CourierPhone.Ask) -> Void]) in
            prune()
            guard entries[ask.id] == nil else { return (.duplicate, []) }
            guard entries.values.filter({ $0.state == .open }).count < Self.maxOpen else { return (.full, []) }
            entries[ask.id] = Entry(ask: ask)
            return (.opened, Array(listeners.values))
        }
        for listener in told { listener(ask) }
        return result
    }

    public func wait(_ id: String, deadline: Deadline) -> Waited {
        let end = deadline.capped(at: .seconds(Self.maxWait))
        while true {
            let (taken, signal) = lock.withLock { () -> (Waited?, DispatchSemaphore?) in
                prune()
                guard var entry = entries[id], !entry.delivered else { return (.gone, nil) }
                if let answer = entry.answer {
                    entry.answer = nil
                    entry.delivered = true
                    entries[id] = entry
                    return (.answer(answer), nil)
                }
                return (nil, entry.signal)
            }
            if let taken { return taken }
            let left = end.remainingSeconds
            guard left > 0, let signal else { return .none }
            _ = signal.wait(timeout: .now() + min(left, 1))
        }
    }

    public func answer(_ id: String, _ data: Data) -> Bool {
        guard data.count <= CourierPhone.maxAnswerBytes,
              let head = try? JSONDecoder().decode(CourierPhone.AnswerHead.self, from: data), head.v == 1, head.id == id else { return false }
        let signal = lock.withLock { () -> DispatchSemaphore? in
            prune()
            guard var entry = entries[id], entry.state == .open, entry.answer == nil, !entry.delivered else { return nil }
            entry.answer = data
            entry.state = .answered
            entries[id] = entry
            return entry.signal
        }
        signal?.signal()
        return signal != nil
    }

    public func result(_ id: String, outcome: String) -> Bool {
        let state: CourierPhone.State, code: String?
        if outcome == "stored" { (state, code) = (.stored, nil) }
        else if outcome.hasPrefix("failed:"), case let rest = String(outcome.dropFirst(7)), !rest.isEmpty, rest.count <= 64,
                rest.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_").contains($0) }) {
            (state, code) = (.failed, rest)
        } else { return false }
        return lock.withLock { () -> Bool in
            prune()
            guard var entry = entries[id], entry.state == .answered || entry.state == .open else { return false }
            entry.state = state
            entry.code = code
            entry.answer = nil
            entry.finishedAt = now()
            entries[id] = entry
            return true
        }
    }

    public func items() -> [CourierPhone.Item] {
        lock.withLock {
            prune()
            func order(_ entry: Entry) -> (Int, TimeInterval) {
                entry.state == .open ? (0, entry.ask.expires.timeIntervalSince1970)
                    : (entry.ask.kind == .enroll ? 1 : 2, -(entry.finishedAt ?? entry.ask.expires).timeIntervalSince1970)
            }
            let rows = entries.values.sorted { order($0) < order($1) }
            return rows.prefix(CourierPhone.Item.maxItems).map { CourierPhone.Item(ask: $0.ask, state: $0.state, code: $0.code) }
        }
    }

    public var openCount: Int { lock.withLock { entries.values.filter { $0.state == .open }.count } }

    private func prune() {
        let at = now()
        entries = entries.filter { _, entry in
            if let finished = entry.finishedAt {
                return at.timeIntervalSince(finished) < (entry.ask.kind == .enroll ? Self.keepFinishedEnroll : Self.keepFinished)
            }
            return at < entry.ask.expires.addingTimeInterval(entry.delivered ? Self.resultGrace : 0)
        }
        let finished = entries.filter { $0.value.finishedAt != nil }
        if finished.count > Self.maxFinished {
            let old = finished.sorted { $0.value.finishedAt! > $1.value.finishedAt! }.dropFirst(Self.maxFinished).map(\.key)
            for key in old { entries[key] = nil }
        }
    }
}
