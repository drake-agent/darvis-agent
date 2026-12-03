import Foundation

@MainActor
package final class ConfigurationChangeWait {
    package static let warmUp: TimeInterval = 1
    package static let settle: TimeInterval = 0.1

    package enum Arrival: Equatable { case restartNow, deferred, joined }
    package enum Verdict: Equatable { case restart, ignoredStillRunning }

    package private(set) var pending: Task<Void, Never>?
    private let now: () -> Date

    package init(now: @escaping () -> Date = Date.init) { self.now = now }

    @discardableResult
    package func changed(startedAt: Date, isRunning: @escaping () -> Bool, act: @escaping (Verdict) -> Void) -> Arrival {
        let remaining = Self.warmUp - now().timeIntervalSince(startedAt)
        guard remaining > 0 else {
            cancel()
            act(.restart)
            return .restartNow
        }
        guard pending == nil else { return .joined }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining + Self.settle))
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            act(isRunning() ? .ignoredStillRunning : .restart)
        }
        return .deferred
    }

    package func cancel() {
        pending?.cancel()
        pending = nil
    }
}
