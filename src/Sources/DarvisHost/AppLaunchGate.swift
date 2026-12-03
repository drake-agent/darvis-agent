import Foundation

public final class AppLaunchGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var dispatched = false
    package var isCancelled: Bool { lock.withLock { cancelled } }
    public init() {}
    public func cancel() -> Bool {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        return !dispatched
    }
    public func dispatch(_ action: () -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, !dispatched else { return false }
        dispatched = true
        action()
        return true
    }

    package func step(_ action: () -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { return false }
        dispatched = true
        action()
        return true
    }

    package enum Claim: Sendable { case won, alreadyDispatched, cancelled }
    package func claim() -> Claim {
        lock.lock(); defer { lock.unlock() }
        if cancelled { return .cancelled }
        if dispatched { return .alreadyDispatched }
        dispatched = true
        return .won
    }
}
