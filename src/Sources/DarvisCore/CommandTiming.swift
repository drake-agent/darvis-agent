import Foundation
import OSLog

package enum CommandTimingStage: String, Codable, Sendable {
    case speechPreparation, speechFinalization, interpretation, submission
    case hostAcceptance, appLaunch, calculation, browserOpen, resultObservation
    case firstToken, firstSound, answerSound
}

package enum CommandTimingOutcome: String, Codable, Sendable {
    case succeeded, failed, cancelled, abandoned, reused
}

package struct CommandTimingEvent: Codable, Sendable {
    package let requestID: UUID
    package let stage: CommandTimingStage
    package let outcome: CommandTimingOutcome
    package let milliseconds: Double
}

package final class CommandTiming: @unchecked Sendable {
    package static let shared = CommandTiming()
    private let lock = NSLock()
    private var events: [CommandTimingEvent] = []
    private let logger = Logger(subsystem: "app.darvis", category: "command-timing")

    package func begin(_ stage: CommandTimingStage, requestID: UUID) -> Span {
        Span(stage: stage, requestID: requestID, recorder: self, start: .now)
    }

    package func begin(_ stage: CommandTimingStage, requestID: UUID, since start: ContinuousClock.Instant) -> Span {
        Span(stage: stage, requestID: requestID, recorder: self, start: start)
    }

    package func snapshot() -> [CommandTimingEvent] {
        lock.withLock { events }
    }

    private func record(_ event: CommandTimingEvent) {
        lock.withLock {
            events.append(event)
            if events.count > 256 { events.removeFirst(events.count - 256) }
        }
        logger.notice("request=\(event.requestID.uuidString, privacy: .public) stage=\(event.stage.rawValue, privacy: .public) outcome=\(event.outcome.rawValue, privacy: .public) ms=\(event.milliseconds, privacy: .public)")
    }

    package final class Span: @unchecked Sendable {
        private let lock = NSLock()
        private let start: ContinuousClock.Instant
        private let stage: CommandTimingStage
        package let requestID: UUID
        private let recorder: CommandTiming
        private var finished = false

        fileprivate init(stage: CommandTimingStage, requestID: UUID, recorder: CommandTiming, start: ContinuousClock.Instant) {
            self.stage = stage; self.requestID = requestID; self.recorder = recorder; self.start = start
        }

        package func finish(_ outcome: CommandTimingOutcome) {
            lock.withLock {
                guard !finished else { return }
                finished = true
                let duration = start.duration(to: .now).components
                let milliseconds = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
                recorder.record(.init(requestID: requestID, stage: stage, outcome: outcome, milliseconds: milliseconds))
            }
        }
    }
}
