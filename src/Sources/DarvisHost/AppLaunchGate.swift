import Foundation
import DarvisCore

public final class AppLaunchGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var dispatched = false
    package var isCancelled: Bool { lock.withLock { cancelled } }
    package let trace: UUID?
    public init(trace: UUID? = nil) { self.trace = trace }

    package func recordDispatch(_ submission: CodexApprovalSubmission, source: String) {
        guard let trace else { return }
        TraceRecorder.shared.record(.init(trace: trace, kind: .approvalDispatch, source: source, approval: submission.approvalID,
                                          request: submission.requestID, text: submission.decision.rawValue))
    }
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
    package func claim(recording submission: CodexApprovalSubmission, source: String) -> Claim {
        lock.lock(); defer { lock.unlock() }
        if cancelled { return .cancelled }
        let result: Claim = dispatched ? .alreadyDispatched : .won
        dispatched = true
        recordDispatch(submission, source: source)
        return result
    }
}
