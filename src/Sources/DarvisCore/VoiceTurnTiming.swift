import Foundation

package final class VoiceTurnTiming {
    private struct Turn {
        let token: CommandTiming.Span
        let sound: CommandTiming.Span
        let answer: CommandTiming.Span
    }

    private let recorder: CommandTiming
    private var turns: [UUID: Turn] = [:]
    private var order: [UUID] = []

    package init(recorder: CommandTiming = .shared) {
        self.recorder = recorder
    }

    package func begin(_ requestID: UUID, since start: ContinuousClock.Instant) {
        end(requestID, .abandoned)
        if order.count >= 64 { end(order[0], .abandoned) }
        turns[requestID] = Turn(token: recorder.begin(.firstToken, requestID: requestID, since: start),
                                sound: recorder.begin(.firstSound, requestID: requestID, since: start),
                                answer: recorder.begin(.answerSound, requestID: requestID, since: start))
        order.append(requestID)
    }

    package func contains(_ requestID: UUID) -> Bool { turns[requestID] != nil }

    package func noteText(_ requestID: UUID) {
        turns[requestID]?.token.finish(.succeeded)
    }

    package func noteFinished(_ requestID: UUID, _ outcome: CommandTimingOutcome) {
        turns[requestID]?.token.finish(outcome)
    }

    package func noteSound(_ requestID: UUID, answer: Bool) {
        guard let turn = turns[requestID] else { return }
        turn.sound.finish(.succeeded)
        guard answer else { return }
        turn.token.finish(.succeeded)
        turn.answer.finish(.succeeded)
        forget(requestID)
    }

    package func end(_ requestID: UUID, _ outcome: CommandTimingOutcome) {
        guard let turn = turns[requestID] else { return }
        [turn.token, turn.sound, turn.answer].forEach { $0.finish(outcome) }
        forget(requestID)
    }

    package func endAll(_ outcome: CommandTimingOutcome) {
        order.forEach { id in turns[id].map { turn in [turn.token, turn.sound, turn.answer].forEach { $0.finish(outcome) } } }
        turns.removeAll()
        order.removeAll()
    }

    private func forget(_ requestID: UUID) {
        turns.removeValue(forKey: requestID)
        order.removeAll { $0 == requestID }
    }
}
