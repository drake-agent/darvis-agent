import Foundation
import DarvisCore

@MainActor
package final class TurnGraceJoiner {
    package var emit: (HandsFreeUtterance) -> Void = { _ in }
    package var now: () -> Date = { Date() }
    package var schedule: (Date, @escaping @MainActor () -> Void) -> Void = { date, work in
        let wait = Deadline(seconds: max(0, date.timeIntervalSinceNow)) // pattern-ok:
        Task { @MainActor in
            try? await Task.sleep(for: wait.remaining)
            work()
        }
    }
    package var onTrace: ((String, String?) -> Void)?
    package var endSilence: TimeInterval = VoiceActivityDetector.Config.callEndSilence

    private var held: HandsFreeUtterance?
    private var waitingForNext = false
    private var epoch = 0
    private var starts: [Date] = []

    package init() {}

    package var heldText: String? { held?.text }
    package var heldStartedAt: Date? { held?.startedAt }

    package func segmentStarted(at date: Date) {
        starts.append(date)
        if starts.count > 16 { starts.removeFirst(starts.count - 16) }
        guard let held, !waitingForNext else { return }
        reconsider(held)
    }

    package func segmentEndedEmpty(startedAt: Date?) {
        if let startedAt, let index = starts.firstIndex(of: startedAt) { starts.remove(at: index) }
        guard let held, waitingForNext else { return }
        if !starts.contains(where: { inWindow($0, after: held) }) { flush(reason: "next empty") }
    }

    package func utterance(_ line: HandsFreeUtterance) {
        if let index = starts.firstIndex(of: line.startedAt) { starts.remove(at: index) }
        var line = line
        if let first = held {
            held = nil
            waitingForNext = false
            epoch += 1
            if line.approvalID == nil, inWindow(line.startedAt, after: first) {
                line = Self.join(first, line)
                onTrace?("grace join", nil)
            } else {
                emit(first)
            }
        }
        reconsider(line)
    }

    package func flush(reason: String = "flush") {
        guard let line = held else { return }
        held = nil
        waitingForNext = false
        epoch += 1
        onTrace?("grace release", reason)
        emit(line)
    }

    package func discard(reason: String) {
        starts.removeAll()
        guard held != nil else { return }
        held = nil
        waitingForNext = false
        epoch += 1
        onTrace?("grace dropped", reason)
    }

    private func inWindow(_ start: Date, after line: HandsFreeUtterance) -> Bool {
        start > line.endedAt && start <= line.endedAt.addingTimeInterval(max(0, CallTurnJoin.graceEndSilence - endSilence))
    }

    private func reconsider(_ line: HandsFreeUtterance) {
        let next = starts.first { $0 > line.endedAt }
        switch CallTurnJoin.step(text: line.text, endedAt: line.endedAt, nextStartedAt: next, now: now(),
                                 answering: line.approvalID != nil, endSilence: endSilence) {
        case .deliver:
            held = nil
            waitingForNext = false
            epoch += 1
            emit(line)
        case .holdForNext:
            hold(line, waiting: true)
            arm(at: now().addingTimeInterval(CallTurnJoin.holdCap), reason: "cap")
        case .waitUntil(let deadline):
            hold(line, waiting: false)
            arm(at: deadline, reason: "grace over")
        }
    }

    private func hold(_ line: HandsFreeUtterance, waiting: Bool) {
        held = line
        waitingForNext = waiting
        epoch += 1
        onTrace?("grace hold", waiting ? "next began" : nil)
    }

    private func arm(at date: Date, reason: String) {
        let mine = epoch
        schedule(date) { [weak self] in
            guard let self, self.epoch == mine, let held = self.held else { return }
            if reason == "grace over" { self.reconsider(held) } else { self.flush(reason: reason) }
        }
    }

    static func join(_ first: HandsFreeUtterance, _ second: HandsFreeUtterance) -> HandsFreeUtterance {
        HandsFreeUtterance(text: CallTurnJoin.joined(first.text, second.text), approvalID: first.approvalID,
                           approvalDigest: first.approvalDigest, approvalTask: first.approvalTask, startedAt: first.startedAt,
                           voiced: first.voiced + second.voiced, endedAt: second.endedAt, selection: first.selection ?? second.selection)
    }
}
