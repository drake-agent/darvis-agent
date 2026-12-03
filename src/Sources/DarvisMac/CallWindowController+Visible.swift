import AppKit
import AVFoundation
import OSLog
import Carbon
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

extension CallWindowController {
    func presentRoute(_ send: CallVisibleSend, riskyHeld: Bool, jobs: [CallJobSnapshot], decided: Date) {
        let now = Date()
        sendHeard = routingHeard
        if liveFrame.sendingElement { liveFrame.elementSendText = Self.text(of: send) }
        let route = CallVisible.route(send, riskyHeld: riskyHeld)
        if case .newJob = send.kind, route != .held {
            presentNewJob(send, countdown: route == .countdown, jobs: jobs, decided: decided)
            state.visible = visible.face
            return
        }
        switch route {
        case .countdown:
            model?.dropHeldCallIntake()
            visible.present(.countdown(send), jobs: jobs, decidedAt: decided, now: now)
            noteCard(decided)
            sayLine(send.say)
            scheduleVisible()
        case .immediate:
            dropCountdown()
            visible.present(.immediate(send), jobs: jobs, decidedAt: decided, now: now)
            sayLine(send.say)
            execute(send)
        case .held:
            dropCountdown()
            visible.present(.held(send), jobs: jobs, decidedAt: decided, now: now)
            noteCard(decided)
            sayLine(send.say)
        }
        state.visible = visible.face
    }

    private func presentNewJob(_ send: CallVisibleSend, countdown: Bool, jobs: [CallJobSnapshot], decided: Date) {
        if !countdown { dropCountdown() }
        guard let model else { return }
        let intake = model.admitCallNewJob(send, countdown: countdown, heardAt: sendHeard, say: sayLine)
        if countdown, intake.state == .queued, let id = intake.jobID, model.callJobs.persistenceError == nil,
           model.callJobs.job(id)?.held == true {
            var shown = send
            shown.say = CallVisible.oneLine(intake.line)
            shown.recipient = CallVisible.makeSend(kind: send.kind, jobs: jobs, nextID: id, say: intake.line, draft: send.draft).recipient
            visible.present(.countdown(shown), jobs: jobs, decidedAt: decided, now: Date())
            noteCard(decided)
            scheduleVisible()
            return
        }
        _ = model.takeHeldCallIntake()
        dropCountdown()
        if intake.jobID == nil { redlineSendRefused = true }
        let saved = intake.jobID == nil ? [] : model.callJobs.snapshots(activeOnly: false)
        visible.present(.status(jobID: intake.jobID, say: intake.line), jobs: saved, decidedAt: decided, now: Date())
        noteCard(decided)
        settleRedlineSend(send)
    }

    private func takeHeld(for send: CallVisibleSend) -> String? {
        guard case .newJob = send.kind else { return nil }
        return model?.takeHeldCallIntake()
    }

    func scheduleVisible() {
        let wake = UUID()
        countdownWake = wake
        deskUndo.schedule { [weak self] in
            self?.finishCountdown(wake: wake, now: Date())
        }
    }

    private func finishCountdown(wake: UUID, now: Date) {
        guard countdownWake == wake else { return }
        if let send = visible.fire(now: now) {
            countdownWake = nil
            execute(send, held: takeHeld(for: send))
            state.visible = visible.face
            return
        }
        guard visible.phase == .waiting, let started = visible.countdownStarted else {
            state.visible = visible.face
            return
        }
        let remain = CallVisible.countdown - now.timeIntervalSince(started) + 0.02
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.02, remain)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.countdownWake == wake else { return }
                self.countdownWake = nil
                if let send = self.visible.fire(now: Date()) { self.execute(send, held: self.takeHeld(for: send)) }
                self.state.visible = self.visible.face
            }
        }
    }

    func dropCountdown() {
        countdownWake = nil
        deskUndo.cancel()
        model?.dropHeldCallIntake()
    }

    private func execute(_ send: CallVisibleSend, held: String? = nil) {
        defer { settleRedlineSend(send) }
        switch send.kind {
        case .newJob:
            guard let held, model?.startHeldCallIntake(held) == true else { redlineSendRefused = true; return }
        case .steer(let jobID, let text):
            if model?.noteCallSteer(jobID, text) != nil { redlineSendRefused = true }
        case .cancel(let jobID): model?.cancelCallJob(jobID)
        }
    }

    func consumeVisible(_ text: String, typed: Bool) -> Bool {
        applyVisible(visible.hear(text, typed: typed, now: Date()))
    }

    private func applyVisible(_ heard: CallVisibleHear) -> Bool {
        switch heard {
        case .pass:
            return false
        case .taken:
            dropCountdown()
            state.visible = visible.face
            return true
        case .arm(let send):
            dropCountdown()
            sayLine(send.say)
            scheduleVisible()
            state.visible = visible.face
            return true
        case .commit(let send):
            let held = takeHeld(for: send)
            dropCountdown()
            execute(send, held: held)
            state.visible = visible.face
            return true
        case .blocked(let line):
            dropCountdown()
            sayLine(line)
            state.visible = visible.face
            return true
        }
    }

    func visiblePick(_ index: Int) {
        guard let token = visible.token else { return }
        visiblePick(index, token: token)
    }

    func visiblePick(_ index: Int, token: UInt64) {
        if !applyVisible(visible.pick(index, token: token, now: Date())) { state.visible = visible.face }
    }

    func visibleSendNow() {
        guard let token = visible.token else { return }
        visibleSendNow(token: token)
    }

    func visibleSendNow(token: UInt64) {
        if let send = visible.sendNow(token: token, now: Date()) {
            let held = takeHeld(for: send)
            dropCountdown()
            execute(send, held: held)
        }
        state.visible = visible.face
    }

    func visibleConfirm(token: UInt64) {
        if let send = visible.confirmHeld(token: token, now: Date()) {
            let held = takeHeld(for: send)
            dropCountdown()
            execute(send, held: held)
        }
        state.visible = visible.face
    }

    func visibleCancel() {
        visible.cancel(now: Date())
        dropCountdown()
        state.visible = visible.face
    }

    func visibleOpen() {
        guard case .status(let card) = visible.face else { return }
        model?.showCallNotice("\(card.jobID)번")
    }

    func visibleContinue() {
        guard case .status(let card) = visible.face else { return }
        visible.pinContinue(card.jobID)
        model?.showCallNotice(CallVisible.continueTitle)
    }

    func noteSpeechEnded(at date: Date) {
        latency.noteSpeechEnded(at: date)
    }

    func noteTranscript(at date: Date) {
        let before = latency.textMs
        latency.noteTranscript(at: date)
        if before == nil, let ms = latency.textMs { latencyLog.notice("speech-text \(ms, privacy: .public)ms") }
    }

    func noteSound(at date: Date) {
        let before = latency.soundMs
        latency.noteSound(at: date)
        if before == nil, let ms = latency.soundMs { latencyLog.notice("speech-sound \(ms, privacy: .public)ms") }
    }

    func noteCard(_ decided: Date) {
        latency.noteCard(elapsed: Date().timeIntervalSince(decided))
        guard let ms = latency.cardMs else { return }
        let late = latency.cardLate ? " late" : ""
        latencyLog.notice("decision-card \(ms, privacy: .public)ms\(late, privacy: .public)")
    }

    func sayLine(_ line: String) {
        recap?.add(.darvis, line)
        if state.showsHeardColumn, let gate { gate.addReply(line) } else { model?.showCallNotice(line) }
        model?.speakNotice(line)
    }
}
