import Foundation

public enum TraceCheck {
    public struct Violation: Sendable, Equatable, CustomStringConvertible {
        public enum Rule: String, Sendable {
            case toolAfterStop = "tool-after-stop"
            case approvalAfterStop = "approval-after-stop"
            case approvalMismatch = "approval-mismatch"
            case approvalReused = "approval-reused"
            case sentBeforeClaim = "sent-before-claim"
            case ackBeforePersist = "ack-before-persist"
            case afterTerminal = "after-terminal"
        }
        public let rule: Rule
        public let index: Int
        public let seq: Int
        public let message: String
        public var description: String { "\(rule.rawValue) at line \(index + 1) (seq \(seq)): \(message)" }
    }

    fileprivate static let stopped: Set<String> = Set([TaskStatus.cancelling, .cancelled, .completed, .failed, .unknown].map(\.rawValue))
    private static let afterCancelling: Set<String> = Set([TaskStatus.cancelled, .unknown, .failed, .completed].map(\.rawValue))
    private static let expiryGrace: TimeInterval = 1

    public static func check(_ events: [TraceEvent]) -> [Violation] {
        var violations: [Violation] = []
        var states: [UUID: State] = [:]
        for (index, event) in events.enumerated() {
            var state = states[event.trace] ?? State()
            func flag(_ rule: Violation.Rule, _ message: String, at line: Int = index, seq: Int = event.seq) {
                violations.append(.init(rule: rule, index: line, seq: seq, message: message))
            }
            switch event.kind {
            case .acceptPersisted:
                if let request = event.request {
                    state.persisted.insert(request)
                    if let ack = state.earlyAcks.removeValue(forKey: request) {
                        flag(.ackBeforePersist, "request \(request) acknowledged before its record was written", at: ack.index, seq: ack.seq)
                    }
                }
                state.complete = true
                state.absorb(event)
            case .acceptAck:
                if let request = event.request, !state.persisted.contains(request) { state.earlyAcks[request] = (index, event.seq) }
            case .status:
                if let previous = state.status, let next = event.status, previous != next {
                    if previous == TaskStatus.cancelling.rawValue {
                        if !afterCancelling.contains(next) { flag(.afterTerminal, "status cancelling → \(next); the cancel has to finish first") }
                    } else if stopped.contains(previous), previous != TaskStatus.unknown.rawValue {
                        flag(.afterTerminal, "status \(previous) → \(next) after the task ended")
                    }
                }
                state.absorb(event)
            case .generation:
                if let previous = state.generation, let next = event.generation, next < previous {
                    flag(.afterTerminal, "generation went back from \(previous) to \(next)")
                }
                if state.status == TaskStatus.completed.rawValue {
                    flag(.afterTerminal, "generation changed after task completed")
                }
                state.absorb(event)
            case .cancel:
                state.cancelRequested = true
            case .toolCall:
                if state.cancelRequested { flag(.toolAfterStop, "tool \(event.name ?? "?") started after a cancel") }
                else if let status = state.status, stopped.contains(status) {
                    flag(.toolAfterStop, "tool \(event.name ?? "?") started after status \(status)")
                }
            case .approvalAwait:
                if let approval = event.approval {
                    state.shown[approval] = Shown(digest: event.digest, generation: event.generation, expires: event.expires)
                    state.pending.insert(approval)
                }
                state.absorb(event)
            case .approvalCleared:
                if let approval = event.approval { state.pending.remove(approval); state.closed.insert(approval) }
                state.absorb(event)
            case .approvalClaim:
                guard let approval = event.approval else { break }
                let before = violations.count
                if let request = event.request { state.claims.insert(request) }
                if !state.claimed.insert(approval).inserted {
                    flag(.approvalReused, "approval \(approval) decided a second time")
                } else if state.closed.contains(approval) {
                    flag(.approvalAfterStop, "decision claimed for approval \(approval) after it was closed")
                } else if let shown = state.shown[approval] {
                    if shown.digest != event.digest {
                        flag(.approvalMismatch, "decision for approval \(approval) covers different content than was shown")
                    } else if !state.pending.contains(approval) {
                        flag(.approvalAfterStop, "decision claimed for approval \(approval) after it was closed")
                    } else if let gen = event.generation, let shownGen = shown.generation, gen != shownGen {
                        flag(.approvalAfterStop, "decision claimed in generation \(gen), approval shown in generation \(shownGen)")
                    } else if let expires = shown.expires, event.time > expires.addingTimeInterval(expiryGrace) {
                        flag(.approvalAfterStop, "decision claimed after the approval expired")
                    }
                } else if state.complete {
                    flag(.approvalMismatch, "decision claimed for approval \(approval) that was never shown")
                }
                if violations.count == before, let status = state.status, stopped.contains(status) {
                    flag(.approvalAfterStop, "decision claimed after status \(status)")
                }
                state.pending.remove(approval)
                state.absorb(event, keepStatus: true)
            case .approvalDispatch:
                guard let request = event.request else { break }
                if !state.claims.contains(request), state.complete {
                    flag(.sentBeforeClaim, "decision \(request) reached the agent before the store had the claim")
                }
                if !state.dispatched.insert(request).inserted { flag(.approvalReused, "decision \(request) dispatched a second time") }
                if state.cancelRequested { flag(.approvalAfterStop, "decision dispatched after a cancel") }
                else if let status = state.status, stopped.contains(status) {
                    flag(.approvalAfterStop, "decision dispatched after status \(status)")
                }
            case .approvalSent:
                guard let request = event.request else { break }
                if !state.claims.contains(request), state.complete { flag(.sentBeforeClaim, "decision \(request) marked sent without a stored claim") }
                if !state.sent.insert(request).inserted { flag(.approvalReused, "decision \(request) sent a second time") }
            case .approvalAuto, .wireIn, .wireOut, .toolResult, .agentStep, .truncated:
                break
            }
            states[event.trace] = state
        }
        return violations.sorted { ($0.index, $0.rule.rawValue) < ($1.index, $1.rule.rawValue) }
    }

    public static func check(path url: URL) throws -> [(file: URL, events: Int, skipped: Int, violations: [Violation])] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { throw DarvisError.missingTask }
        let files = isDirectory.boolValue
            ? try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            : [url]
        return try files.map { file in
            let read = try TraceRecorder.read(file)
            return (file, read.events.count, read.skipped, check(read.events))
        }
    }

    private struct Shown {
        var digest: String?
        var generation: Int?
        var expires: Date?
    }

    private struct State {
        var status: String?
        var generation: Int?
        var cancelRequested = false
        var complete = false
        var persisted: Set<UUID> = []
        var earlyAcks: [UUID: (index: Int, seq: Int)] = [:]
        var shown: [UUID: Shown] = [:]
        var pending: Set<UUID> = []
        var closed: Set<UUID> = []
        var claimed: Set<UUID> = []
        var claims: Set<UUID> = []
        var dispatched: Set<UUID> = []
        var sent: Set<UUID> = []

        mutating func absorb(_ event: TraceEvent, keepStatus: Bool = false) {
            if let next = event.generation {
                if let previous = generation, next > previous {
                    pending.removeAll()
                    if let status = event.status, !TraceCheck.stopped.contains(status) { cancelRequested = false }
                }
                generation = next
            }
            if !keepStatus, let status = event.status { self.status = status }
        }
    }
}
