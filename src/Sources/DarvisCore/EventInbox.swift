import Foundation

public enum EventInbox {
    public static let seenKeyLifetime: TimeInterval = 30 * 24 * 3600
    public static let maxSeenKeys = 50_000
    public static let maxClosedTriggers = 200
    public static let maxHistory = 500
    public static let hourlyStarts = 6
    public static let dailyStarts = 24
    public static let maxConsecutiveFailures = 3
    public static let backoff: [TimeInterval] = [60, 300]
    public static let runTimeCap: TimeInterval = 1800
    public static let pauseReason = "too_many_failures"
    public static let timeoutReason = "timeout"

    public static func decideLocal(_ event: LocalEvent, state: EventInboxState, now: Date, maxSeen: Int = maxSeenKeys) -> (EventVerdict, EventInboxState) {
        var next = state
        next.seen = next.seen.filter { now.timeIntervalSince($0.value) < seenKeyLifetime }
        if let replaced = event.replaces, replaced != event.key {
            next.seen[hashKey("local|\(event.subscriptionID)|\(replaced)")] = nil
        }
        if next.seen.count >= maxSeen { return (EventVerdict(.inboxFull), state) }
        let key = hashKey("local|\(event.subscriptionID)|\(event.key)")
        func record(_ reason: EventReason, trigger: String? = nil) -> (EventVerdict, EventInboxState) {
            if reason != .duplicate, next.seen[key] == nil { next.seen[key] = now }
            next.history.append(EventHistoryEntry(time: now, source: localSource, deliveryID: nil, reason: reason, subscriptionID: event.subscriptionID))
            if next.history.count > maxHistory { next.history.removeFirst(next.history.count - maxHistory) }
            return (EventVerdict(reason, subscriptionID: event.subscriptionID, triggerID: trigger), next)
        }
        if next.seen[key] != nil { return record(.duplicate) }
        if event.refused { return record(.badPayload) }
        guard let index = next.subscriptions.lastIndex(where: { $0.id == event.subscriptionID && $0.source == localSource }) else {
            return record(.noSubscription)
        }
        let subscription = next.subscriptions[index]
        if subscription.state == .ended { return record(.ended) }
        if event.isSelf { return record(.selfEvent) }
        if case .paused = subscription.state { return record(.paused) }
        if event.held { return record(.paused) }
        if !event.separate, let open = next.triggers.indices.last(where: {
            next.triggers[$0].subscriptionID == subscription.id && next.triggers[$0].status == .open
                && now.timeIntervalSince(next.triggers[$0].createdAt) < subscription.debounce
        }) {
            next.triggers[open].count += 1
            return record(.coalesced, trigger: next.triggers[open].id)
        }
        next.triggerSerial += 1
        let trigger = EventTrigger(id: "\(subscription.id)-\(next.triggerSerial)", subscriptionID: subscription.id,
                                   firstDeliveryID: "local", count: 1, createdAt: now)
        next.triggers.append(trigger)
        return record(.accepted, trigger: trigger.id)
    }

    public static func markSeenLocal(subscriptionID: String, keys: [String], state: EventInboxState, now: Date) -> EventInboxState {
        var next = state
        for key in keys {
            let hashed = hashKey("local|\(subscriptionID)|\(key)")
            if next.seen[hashed] == nil { next.seen[hashed] = now }
        }
        return next
    }

    public static func isSeenLocal(subscriptionID: String, key: String, state: EventInboxState, now: Date) -> Bool {
        guard let seen = state.seen[hashKey("local|\(subscriptionID)|\(key)")] else { return false }
        return now.timeIntervalSince(seen) < seenKeyLifetime
    }

    public static let localSource = "mac"

    public static func consume(triggerID: String, reason: String, state: EventInboxState, now: Date) -> EventInboxState {
        var next = state
        guard let index = next.triggers.firstIndex(where: { $0.id == triggerID }), next.triggers[index].status == .open else { return state }
        next.triggers[index].status = .cancelled
        next.triggers[index].failureReason = reason
        next.triggers[index].closedAt = now
        pruneTriggers(&next)
        return next
    }

    public static func setState(subscriptionID: String, to target: EventSubscriptionState, state: EventInboxState, now: Date) -> EventInboxState {
        var next = state
        guard let index = next.subscriptions.lastIndex(where: { $0.id == subscriptionID }) else { return state }
        next.subscriptions[index].state = target
        if target != .active {
            for trigger in next.triggers.indices where next.triggers[trigger].subscriptionID == subscriptionID && next.triggers[trigger].status == .open {
                next.triggers[trigger].status = .cancelled
                next.triggers[trigger].closedAt = now
            }
            pruneTriggers(&next)
        } else if var guardState = next.runGuards[subscriptionID] {
            guardState.consecutiveFailures = 0
            guardState.lastFailureAt = nil
            next.runGuards[subscriptionID] = guardState
        }
        return next
    }

    static func hashKey(_ key: String) -> String {
        Data(key.utf8).sha256Hex
    }

    public static func mayStart(triggerID: String, state: EventInboxState, now: Date, calendar: Calendar) -> (EventRunDecision, EventInboxState) {
        guard let index = state.triggers.firstIndex(where: { $0.id == triggerID }) else { return (.unknownTrigger, state) }
        let trigger = state.triggers[index]
        if let subscription = state.subscriptions.first(where: { $0.id == trigger.subscriptionID }) {
            if subscription.state == .ended { return (.ended, state) }
            if case .paused = subscription.state, trigger.status == .open { return (.paused, state) }
        }
        guard trigger.status == .open else { return (.notOpen, state) }
        var guardState = state.runGuards[trigger.subscriptionID] ?? EventRunGuard()
        guardState.starts = guardState.starts.filter { now.timeIntervalSince($0) < 48 * 3600 }
        if guardState.consecutiveFailures > 0, let failedAt = guardState.lastFailureAt {
            let wait = backoff[min(guardState.consecutiveFailures, backoff.count) - 1]
            if now < failedAt.addingTimeInterval(wait) { return (.backoff(retryAt: failedAt.addingTimeInterval(wait)), state) }
        }
        if guardState.starts.filter({ now.timeIntervalSince($0) < 3600 }).count >= hourlyStarts { return (.rateLimited, state) }
        if guardState.starts.filter({ calendar.isDate($0, inSameDayAs: now) }).count >= dailyStarts { return (.dailyCap, state) }
        var next = state
        guardState.starts.append(now)
        next.runGuards[trigger.subscriptionID] = guardState
        next.triggers[index].status = .running
        next.triggers[index].startedAt = now
        return (.allowed, next)
    }

    public static func finish(triggerID: String, succeeded: Bool, state: EventInboxState, now: Date) -> (EventFinishResult, EventInboxState) {
        guard let index = state.triggers.firstIndex(where: { $0.id == triggerID }), state.triggers[index].status == .running else {
            return (.notRunning, state)
        }
        var next = state
        close(index, succeeded: succeeded, reason: nil, &next, now: now)
        return (.finished, next)
    }

    public static func expire(state: EventInboxState, now: Date) -> ([String], EventInboxState) {
        var next = state
        var expired: [String] = []
        for index in next.triggers.indices where next.triggers[index].status == .running {
            guard let started = next.triggers[index].startedAt, now.timeIntervalSince(started) > runTimeCap else { continue }
            expired.append(next.triggers[index].id)
            close(index, succeeded: false, reason: timeoutReason, &next, now: now, prune: false)
        }
        pruneTriggers(&next)
        return (expired, next)
    }

    private static func close(_ index: Int, succeeded: Bool, reason: String?, _ state: inout EventInboxState, now: Date, prune: Bool = true) {
        state.triggers[index].status = succeeded ? .succeeded : .failed
        state.triggers[index].failureReason = reason
        state.triggers[index].closedAt = now
        let subscriptionID = state.triggers[index].subscriptionID
        var guardState = state.runGuards[subscriptionID] ?? EventRunGuard()
        if succeeded {
            guardState.consecutiveFailures = 0
            guardState.lastFailureAt = nil
        } else {
            guardState.consecutiveFailures += 1
            guardState.lastFailureAt = now
            if guardState.consecutiveFailures >= maxConsecutiveFailures,
               let subscription = state.subscriptions.firstIndex(where: { $0.id == subscriptionID }),
               state.subscriptions[subscription].state == .active {
                state.subscriptions[subscription].state = .paused(reason: pauseReason)
            }
        }
        state.runGuards[subscriptionID] = guardState
        if prune { pruneTriggers(&state) }
    }

    private static func pruneTriggers(_ state: inout EventInboxState) {
        let closed = state.triggers.filter { $0.status.isClosed }
        guard closed.count > maxClosedTriggers else { return }
        let keep = Set(closed.sorted { ($0.closedAt ?? $0.createdAt) > ($1.closedAt ?? $1.createdAt) }.prefix(maxClosedTriggers).map(\.id))
        state.triggers.removeAll { $0.status.isClosed && !keep.contains($0.id) }
    }
}

public struct LocalEvent: Sendable, Equatable {
    public var subscriptionID: String
    public var key: String
    public var isSelf: Bool
    public var held: Bool
    public var refused: Bool
    public var separate: Bool
    public var replaces: String?

    public init(subscriptionID: String, key: String, isSelf: Bool = false, held: Bool = false, refused: Bool = false, separate: Bool = false,
                replaces: String? = nil) {
        self.subscriptionID = subscriptionID; self.key = key; self.isSelf = isSelf; self.held = held
        self.refused = refused; self.separate = separate; self.replaces = replaces
    }
}

public enum EventSubscriptionState: Codable, Equatable, Sendable {
    case active
    case ended
    case paused(reason: String)
}

public struct EventSubscription: Codable, Equatable, Sendable {
    public var id: String
    public var source: String
    public var targetID: String
    public var eventTypes: Set<String>
    public var selfActors: Set<String>
    public var debounce: TimeInterval
    public var enabled: Bool
    public var state: EventSubscriptionState

    public init(id: String, source: String, targetID: String, eventTypes: Set<String>, selfActors: Set<String>,
                debounce: TimeInterval = 30, enabled: Bool, state: EventSubscriptionState = .active) {
        self.id = id
        self.source = source
        self.targetID = targetID
        self.eventTypes = eventTypes
        self.selfActors = selfActors
        self.debounce = debounce
        self.enabled = enabled
        self.state = state
    }
}

public enum EventTriggerStatus: String, Codable, Sendable {
    case open, running, succeeded, failed, cancelled
    var isClosed: Bool { self == .succeeded || self == .failed || self == .cancelled }
}

public struct EventTrigger: Codable, Equatable, Sendable {
    public var id: String
    public var subscriptionID: String
    public var firstDeliveryID: String
    public var count: Int
    public var createdAt: Date
    public var startedAt: Date?
    public var status: EventTriggerStatus
    public var failureReason: String?
    public var closedAt: Date?

    public init(id: String, subscriptionID: String, firstDeliveryID: String, count: Int, createdAt: Date, startedAt: Date? = nil,
                status: EventTriggerStatus = .open, failureReason: String? = nil, closedAt: Date? = nil) {
        self.id = id
        self.subscriptionID = subscriptionID
        self.firstDeliveryID = firstDeliveryID
        self.count = count
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.status = status
        self.failureReason = failureReason
        self.closedAt = closedAt
    }
}

public enum EventReason: String, Codable, Sendable {
    case inboxFull = "inbox_full"
    case unknownSource = "unknown_source"
    case tooLarge = "too_large"
    case badSignature = "bad_signature"
    case noDeliveryID = "no_delivery_id"
    case stale
    case duplicate
    case badPayload = "bad_payload"
    case noSubscription = "no_subscription"
    case ended
    case selfEvent = "self_event"
    case paused
    case coalesced
    case accepted
}

public struct EventVerdict: Equatable, Sendable {
    public var reason: EventReason
    public var subscriptionID: String?
    public var triggerID: String?

    public init(_ reason: EventReason, subscriptionID: String? = nil, triggerID: String? = nil) {
        self.reason = reason
        self.subscriptionID = subscriptionID
        self.triggerID = triggerID
    }
}

public enum EventRunDecision: Equatable, Sendable {
    case allowed
    case rateLimited
    case dailyCap
    case backoff(retryAt: Date)
    case paused
    case ended
    case unknownTrigger
    case notOpen

    public var code: String {
        switch self {
        case .allowed: return "allowed"
        case .rateLimited: return "rate_limited"
        case .dailyCap: return "daily_cap"
        case .backoff: return "backoff"
        case .paused: return "paused"
        case .ended: return "ended"
        case .unknownTrigger: return "unknown_trigger"
        case .notOpen: return "not_open"
        }
    }
}

public enum EventFinishResult: String, Sendable {
    case finished
    case notRunning = "not_running"
}

public struct EventRunGuard: Codable, Equatable, Sendable {
    public var starts: [Date] = []
    public var consecutiveFailures = 0
    public var lastFailureAt: Date?
    public init() {}
}

public struct EventHistoryEntry: Codable, Equatable, Sendable {
    public var time: Date
    public var source: String
    public var deliveryID: String?
    public var reason: EventReason
    public var subscriptionID: String?

    public init(time: Date, source: String, deliveryID: String?, reason: EventReason, subscriptionID: String?) {
        self.time = time; self.source = source; self.deliveryID = deliveryID; self.reason = reason; self.subscriptionID = subscriptionID
    }
}

public struct EventInboxState: Codable, Equatable, Sendable {
    public var seen: [String: Date] = [:]
    public var subscriptions: [EventSubscription] = []
    public var triggers: [EventTrigger] = []
    public var history: [EventHistoryEntry] = []
    public var runGuards: [String: EventRunGuard] = [:]
    public var triggerSerial = 0
    public init() {}
}
