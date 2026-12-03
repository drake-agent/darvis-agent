import Foundation

public func withDeadline<T: Sendable>(_ limit: Duration, fallback: T, _ work: @escaping @Sendable () async -> T) async -> T {
    let once = OnceClaim()
    return await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
        Task { let value = await work(); if once.claim() { continuation.resume(returning: value) } }
        Task {
            try? await Task.sleep(for: max(limit, .zero))
            if once.claim() { continuation.resume(returning: fallback) }
        }
    }
}

public final class OnceClaim: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    public init() {}
    public func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

public struct Deadline: Sendable {
    public private(set) var instant: ContinuousClock.Instant
    private let now: @Sendable () -> ContinuousClock.Instant

    public init(after interval: Duration) { self.init(after: interval, now: { ContinuousClock.now }) }
    public init(seconds: TimeInterval) { self.init(after: .seconds(seconds)) }
    public init(after interval: Duration, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.now = now; instant = now().advanced(by: interval)
    }

    public var expired: Bool { now() >= instant }
    public var remaining: Duration { max(.zero, now().duration(to: instant)) }
    public var remainingSeconds: TimeInterval { remaining.inSeconds }
    public func capped(at interval: Duration) -> Deadline {
        var capped = self
        capped.instant = min(instant, now().advanced(by: interval))
        return capped
    }
}
