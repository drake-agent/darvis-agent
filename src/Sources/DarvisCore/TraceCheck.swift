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
            case interruptWithoutCause = "interrupt-without-cause"
            case unrecordedAutoAllow = "unrecorded-auto-allow"
            case sentWithoutDispatch = "sent-without-dispatch"
            case wholeDraftOnly = "whole-draft-only"
            case standingNotOffered = "standing-not-offered"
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
    private static let endsSettled: Set<String> = Set([TaskStatus.completed, .cancelled, .failed].map(\.rawValue))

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
                let previous = event.text.flatMap(Self.statusBefore) ?? state.status
                let bump = state.bump
                state.bump = nil
                if let previous, let next = event.status, previous != next {
                    if previous == TaskStatus.cancelling.rawValue {
                        if !afterCancelling.contains(next) { flag(.afterTerminal, "status cancelling → \(next); the cancel has to finish first") }
                    } else if stopped.contains(previous) {
                        let resumed = next == TaskStatus.queued.rawValue && event.name == TaskKind.workPlan.rawValue
                            && previous != TaskStatus.completed.rawValue
                            && bump.map { $0.to == $0.from + 1 && $0.to == event.generation } == true
                        let settled = previous == TaskStatus.unknown.rawValue && endsSettled.contains(next)
                        if resumed {
                            state.cancelRequested = false; state.stopIndex = nil
                        } else if !settled {
                            flag(.afterTerminal, "status \(previous) → \(next) after the task ended")
                        }
                    }
                }
                if let next = event.status, stopped.contains(next), state.stopIndex == nil { state.stopIndex = index }
                state.absorb(event)
            case .generation:
                if let next = event.generation, let from = event.text.flatMap(Self.generationBefore) ?? state.generation {
                    state.bump = (from, next)
                }
                if let previous = state.generation, let next = event.generation, next < previous {
                    flag(.afterTerminal, "generation went back from \(previous) to \(next)")
                }
                if state.status == TaskStatus.completed.rawValue {
                    flag(.afterTerminal, "generation changed after task completed")
                }
                state.absorb(event, keepStatus: true)
            case .cancel:
                state.cancelRequested = true
                if state.stopIndex == nil { state.stopIndex = index }
                state.interruptCause = true
            case .timerFired:
                state.interruptCause = true
            case .wireOut where event.name == "turn/interrupt" && event.source == "codex":
                if !state.interruptCause, state.complete {
                    flag(.interruptWithoutCause, "turn/interrupt sent with no cancel and no timer.fired line before it")
                }
                state.interruptCause = false
            case .toolCall:
                if state.cancelRequested { flag(.toolAfterStop, "tool \(event.name ?? "?") started after a cancel") }
                else if let status = state.status, stopped.contains(status) {
                    flag(.toolAfterStop, "tool \(event.name ?? "?") started after status \(status)")
                }
            case .agentStep:
                guard let stop = state.stopIndex, let call = event.call, !call.isEmpty,
                      let started = Self.wireLine(naming: call, in: events, before: index, trace: event.trace), started > stop else { break }
                flag(.toolAfterStop, "agent step \(event.name ?? "?") (\(call)) started after \(state.cancelRequested ? "a cancel" : "status \(state.status ?? "?")")")
            case .approvalAwait:
                if let approval = event.approval {
                    state.shown[approval] = Shown(digest: event.digest, generation: event.generation, expires: event.expires,
                                                  stamp: event.stamp, wholeDraftOnly: event.wholeDraft == true, standing: event.standing)
                    state.pending.insert(approval)
                }
                state.absorb(event)
            case .approvalCleared:
                if let approval = event.approval { state.pending.remove(approval); state.closed.insert(approval) }
                state.absorb(event)
            case .approvalClaim:
                guard let approval = event.approval else { break }
                let before = violations.count
                if let request = event.request {
                    state.claims.insert(request)
                    if let early = state.unclaimed.removeValue(forKey: request) {
                        flag(.sentBeforeClaim, "decision \(request) reached the agent before the store had the claim", at: early.index, seq: early.seq)
                    }
                }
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
                if violations.count == before, let shown = state.shown[approval] { Self.checkClaimForm(event, shown: shown, flag: { flag($0, $1) }) }
                if violations.count == before, let status = state.status, stopped.contains(status) {
                    flag(.approvalAfterStop, "decision claimed after status \(status)")
                }
                state.pending.remove(approval)
                state.absorb(event, keepStatus: true)
            case .approvalDispatch:
                guard let request = event.request else { break }
                if !state.claims.contains(request), state.complete {
                    state.unclaimed[request] = Unclaimed(index: index, seq: event.seq, generation: state.generation, decision: event.text)
                }
                if !state.dispatched.insert(request).inserted { flag(.approvalReused, "decision \(request) dispatched a second time") }
                if state.cancelRequested { flag(.approvalAfterStop, "decision dispatched after a cancel") }
                else if let status = state.status, stopped.contains(status) {
                    flag(.approvalAfterStop, "decision dispatched after status \(status)")
                }
            case .approvalSent:
                guard let request = event.request else { break }
                if !state.claims.contains(request), state.complete { flag(.sentBeforeClaim, "decision \(request) marked sent without a stored claim") }
                else if event.v >= 2, state.complete, !state.dispatched.contains(request) {
                    flag(.sentWithoutDispatch, "decision \(request) marked sent with no approval.dispatch line before it")
                }
                if !state.sent.insert(request).inserted { flag(.approvalReused, "decision \(request) sent a second time") }
            case .approvalAuto:
                guard let request = event.request else { break }
                if !state.claims.insert(request).inserted { flag(.approvalReused, "decision \(request) recorded a second time") }
                if let dispatch = state.unclaimed.removeValue(forKey: request) {
                    if let decided = dispatch.decision, let recorded = event.text, decided != recorded {
                        flag(.approvalMismatch, "automatic decision \(request) recorded as \(recorded), the agent was sent \(decided)")
                    } else if let sentIn = dispatch.generation, let recordedIn = event.generation, sentIn != recordedIn {
                        flag(.approvalMismatch, "automatic decision \(request) sent in generation \(sentIn), recorded in \(recordedIn)")
                    }
                }
                state.absorb(event, keepStatus: true)
            case .wireIn, .wireOut, .toolResult, .truncated, .launch, .steerClaim, .inputAnswer:
                break
            }
            if event.source.hasPrefix("store") { state.lastStore = index }
            states[event.trace] = state
        }
        for state in states.values {
            for (request, dispatch) in state.unclaimed where state.lastStore.map({ $0 > dispatch.index }) == true {
                violations.append(.init(rule: .unrecordedAutoAllow, index: dispatch.index, seq: dispatch.seq,
                                        message: "decision \(request) reached the agent and was never recorded as claimed or automatic"))
            }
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

    static func statusBefore(_ text: String) -> String? {
        let parts = text.components(separatedBy: "→")
        return parts.count == 2 && !parts[0].isEmpty ? parts[0] : nil
    }
    static func generationBefore(_ text: String) -> Int? { statusBefore(text).flatMap { Int($0) } }

    private static func wireLine(naming call: String, in events: [TraceEvent], before limit: Int, trace: UUID) -> Int? {
        let needle = "\"\(call)\""
        return events[..<limit].firstIndex { $0.trace == trace && $0.kind == .wireIn && $0.text?.contains(needle) == true }
    }

    private struct Unclaimed {
        var index: Int
        var seq: Int
        var generation: Int?
        var decision: String?
    }

    private struct Shown {
        var digest: String?
        var generation: Int?
        var expires: Date?
        var stamp: String?
        var wholeDraftOnly = false
        var standing: [String]?
    }

    private static func checkClaimForm(_ claim: TraceEvent, shown: Shown, flag: (Violation.Rule, String) -> Void) {
        let decision = claim.text ?? ""
        if let decided = claim.stamp, let stamp = shown.stamp, decided != stamp {
            flag(.approvalMismatch, "decision made on proposal stamp \(decided.prefix(12)), the card shown has \(stamp.prefix(12))")
        } else if shown.wholeDraftOnly, decision != CodexApprovalDecision.decline.rawValue,
                  claim.origin != nil, claim.wholeDraft != true || claim.spoken == true || claim.origin == "phone" {
            let how = claim.origin == "phone" ? "from the phone" : claim.spoken == true ? "by voice" : "outside the whole-draft form"
            flag(.wholeDraftOnly, "\(decision) \(how) on a card that takes an accept only in the Mac's whole-draft form")
        } else if [CodexApprovalDecision.acceptForSession.rawValue, CodexApprovalDecision.acceptAlways.rawValue].contains(decision),
                  let offered = shown.standing, !offered.contains(decision) {
            flag(.standingNotOffered, "\(decision) claimed on a card that offers \(offered.isEmpty ? "no standing decision" : offered.joined(separator: ", "))")
        }
    }

    private struct State {
        var status: String?
        var generation: Int?
        var cancelRequested = false
        var interruptCause = false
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
        var unclaimed: [UUID: Unclaimed] = [:]
        var lastStore: Int?
        var stopIndex: Int?
        var bump: (from: Int, to: Int)?

        mutating func absorb(_ event: TraceEvent, keepStatus: Bool = false) {
            if let next = event.generation {
                if let previous = generation, next > previous { pending.removeAll() }
                generation = next
            }
            if !keepStatus, let status = event.status { self.status = status }
        }
    }
}
