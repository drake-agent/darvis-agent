import Foundation
import DarvisHost

extension SelfTest {
    static func screenLeaseReentryCheck() async throws {
        let lease = ScreenInputLease(waitLimit: .seconds(3), idleRelease: .seconds(2))
        let x = leaseOwner("X"), o = leaseOwner("O")
        guard case .granted = await lease.acquire(x) else { throw CheckError.failed("X takes the free lease") }
        let started = ContinuousClock.now
        async let first = lease.acquire(o)
        async let second = lease.acquire(o)
        try await Task.sleep(for: .milliseconds(100))
        lease.end(x.id)
        let results = await [first, second]
        let waited = LeaseRun.seconds(ContinuousClock.now - started)
        try require(results.allSatisfy { if case .granted = $0 { return true } else { return false } } && waited < 1,
                    "two queued calls of one owner are both granted when X ends, without waiting for idle release (got \(results), \(waited)s)")
    }
}
