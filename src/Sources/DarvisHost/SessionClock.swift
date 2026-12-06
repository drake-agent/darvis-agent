import Foundation

public final class SessionClock: @unchecked Sendable {
    public static let live = SessionClock(manual: false)

    public let isManual: Bool
    private let lock = NSLock()
    private var armed: [String: [Armed]] = [:]
    private var stopped = false
    private var offset: TimeInterval = 0

    private final class Armed: @unchecked Sendable {
        var task: Task<Void, Never>?
        var fired = false
        var dropped = false
        var waiter: CheckedContinuation<Bool, Never>?
    }

    public init(manual: Bool) { isManual = manual }

    public func now() -> Date { Date().addingTimeInterval(lock.withLock { offset }) } // pattern-ok:

    public func shift(to target: Date) {
        guard isManual else { return }
        lock.withLock { offset = target.timeIntervalSinceNow } // pattern-ok:
    }

    @discardableResult
    public func after(_ name: String, seconds: Double, _ action: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        guard isManual else {
            return Task {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                await action()
            }
        }
        let entry = Armed()
        lock.withLock { if stopped { entry.dropped = true } else { armed[name, default: []].append(entry) } }
        let task = Task { [weak self] in
            let fired = await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    guard let self else { continuation.resume(returning: false); return }
                    let settled: Bool? = self.lock.withLock {
                        if entry.fired { return true }
                        if entry.dropped || Task.isCancelled { return false }
                        entry.waiter = continuation
                        return nil
                    }
                    if let settled { continuation.resume(returning: settled) }
                }
            } onCancel: { [weak self] in
                let waiter = self?.lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                    defer { entry.waiter = nil }
                    return entry.waiter
                }
                waiter?.resume(returning: false)
            }
            self?.lock.withLock { self?.armed[name]?.removeAll { $0 === entry } }
            guard fired, !Task.isCancelled else { return }
            await action()
        }
        lock.withLock { entry.task = task }
        return task
    }

    @discardableResult
    public func fire(_ name: String) -> Bool {
        let waiters: [CheckedContinuation<Bool, Never>?]? = lock.withLock {
            let live = (armed[name] ?? []).filter { !$0.fired && $0.task?.isCancelled != true }
            guard !live.isEmpty else { return nil }
            return live.map { entry in
                entry.fired = true
                defer { entry.waiter = nil }
                return entry.waiter
            }
        }
        guard let waiters else { return false }
        waiters.forEach { $0?.resume(returning: true) }
        return true
    }

    public func stopAll() {
        let waiters = lock.withLock { () -> [CheckedContinuation<Bool, Never>] in
            let all = armed.values.flatMap { $0 }
            armed.removeAll()
            stopped = true
            return all.compactMap { entry in
                entry.fired = false
                entry.dropped = true
                defer { entry.waiter = nil }
                return entry.waiter
            }
        }
        waiters.forEach { $0.resume(returning: false) }
    }

    deinit { stopAll() }

    public func armedNames() -> Set<String> {
        lock.withLock { Set(armed.filter { !$0.value.filter { !$0.fired && $0.task?.isCancelled != true }.isEmpty }.keys) }
    }
}
