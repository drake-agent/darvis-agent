import Foundation
import DarvisCore

package struct TurnDeadline: Equatable, Sendable {
    package enum State: Equatable, Sendable {
        case none
        case running(end: ContinuousClock.Instant)
        case paused(remaining: TimeInterval)
    }

    package private(set) var state = State.none

    package init() {}

    package mutating func start(_ seconds: TimeInterval, now: ContinuousClock.Instant = .now) -> TimeInterval {
        state = .running(end: now.advanced(by: .seconds(seconds)))
        return seconds
    }

    package mutating func extend(to wanted: TimeInterval, now: ContinuousClock.Instant = .now) -> TimeInterval? {
        switch state {
        case .paused(let remaining):
            state = .paused(remaining: max(remaining, wanted)); return nil
        case .running(let end):
            return wanted > now.duration(to: end).inSeconds ? start(wanted, now: now) : nil
        case .none:
            return start(wanted, now: now)
        }
    }

    package mutating func pause(now: ContinuousClock.Instant = .now) -> Bool {
        guard case .running(let end) = state else { return false }
        state = .paused(remaining: max(0, now.duration(to: end).inSeconds))
        return true
    }

    package mutating func resume(floor: TimeInterval = 20, now: ContinuousClock.Instant = .now) -> TimeInterval? {
        guard case .paused(let remaining) = state else { return nil }
        return start(max(remaining, floor), now: now)
    }

    package mutating func clear() { state = .none }
}
