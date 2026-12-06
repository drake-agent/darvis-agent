import AppKit
import AVFoundation
import OSLog
import Carbon
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

extension CallWindowController {
    func configureColumn() {
        state.onTyped = { [weak self] text in self?.typed(text) ?? false }
        state.liveShownApproval = { [weak self] in self?.shownApproval }
        state.onVisibleSendNow = { [weak self] token in self?.visibleSendNow(token: token) }
        state.onVisibleCancel = { [weak self] in self?.visibleCancel() }
        state.onVisibleConfirm = { [weak self] token in self?.visibleConfirm(token: token) }
        state.onVisiblePick = { [weak self] index, token in self?.visiblePick(index, token: token) }
        state.onVisibleOpen = { [weak self] in self?.visibleOpen() }
        state.onVisibleContinue = { [weak self] in self?.visibleContinue() }
    }

    func deliver(_ spoken: String, heard: HandsFreeUtterance, line: UUID?) {
        guard let selection = heard.selection else { return }
        routingHeard = heard.endedAt
        defer { routingHeard = nil }
        if CanvasBoardCommand.parse(spoken) != nil || CanvasLineRoute.asksGrouping(spoken) || CanvasBoardBrief.asksClear(spoken) {
            _ = canvasMarks.take(upTo: heard.endedAt)
            if CanvasBoardBrief.asksClear(spoken) { clearBrief() }
            else if !handleBoardLine(spoken) { groupDrafts() }
            return
        }
        let text = spoken
        let canvas = takeCanvasLine(spoken, upTo: heard.endedAt)
        defer { noteBrief(spoken, target: canvas.marks.first?.nodeID) }
        canvasRiding = []
        defer { canvasRiding = []; canvasChipNode = nil }
        if applyCanvasLine(canvas.outcome, marks: canvas.marks, spoken: spoken, heardAt: heard.endedAt) { return }
        if case .desk = canvas.outcome { canvasRiding = canvas.marks }
        let pictures = RedlineController.shared.takeCallPictures(upTo: heard.endedAt)
        guard !pictures.isEmpty else {
            route(text, selection: selection, addressedText: heard.text)
            RedlineController.shared.noteCallLine(text, outcome: .heard)
            return
        }
        redlinePictures = pictures
        route(text, selection: selection, addressedText: heard.text)
        if !redlinePictures.isEmpty {
            RedlineController.shared.putBackCallPictures(redlinePictures)
            RedlineController.shared.noteCallLine(text, outcome: .kept(pictures: redlinePictures.map(\.number)))
            redlinePictures = []
        }
    }

    private func withRedlinePictures(_ text: String) -> String {
        RedlineCall.withPictures(withLayout(CanvasMark.text(text, marks: canvasRiding), marks: canvasRiding), marks: redlinePictures, english: ReplyLanguage.isEnglish(text))
    }

    private func sentRedline(_ words: String, job: String) { startRedlineSend(words, job: job) }

    func sendMarked(_ words: String, text: String, to jobID: String, pictures: [RedlineMark]) {
        recap?.add(.user, text)
        ensureDesk()
        let jobs = model?.callJobs.snapshots(activeOnly: false) ?? []
        redlinePictures = pictures
        var send = CallVisible.makeSend(kind: .steer(jobID: jobID, text: words), jobs: jobs, nextID: jobID, say: CanvasMark.say(job: jobID))
        send.kind = .steer(jobID: jobID, text: withBrief(withRedlinePictures(text)))
        sentRedline(words, job: jobID)
        presentRoute(send, riskyHeld: true, jobs: jobs, decided: Date())
    }

    fileprivate func typed(_ text: String) -> Bool {
        guard let selection = model?.captureCallJobSelection() else { return false }
        if mergeIntoCountdown(text, endedAt: Date().addingTimeInterval(VoiceActivityDetector.Config.callEndSilence)) { return true } // pattern-ok:
        let now = Date()
        let line = HandsFreeUtterance(text: text, approvalID: nil, startedAt: now, voiced: 0, endedAt: now, selection: selection)
        if handleCardLine(text, heard: line, typed: true) { return true }
        if state.showsHeardColumn { _ = gate?.recordSent(text) }
        if state.layout == .canvas {
            let now = Date()
            deliver(text, heard: HandsFreeUtterance(text: text, approvalID: nil, startedAt: now, voiced: 0,
                                                    endedAt: now.addingTimeInterval(VoiceActivityDetector.Config.callEndSilence),
                                                    selection: selection), line: nil)
            return true
        }
        route(text, selection: selection, addressedText: text)
        return true
    }

    func route(_ text: String, selection: CallJobSelection, addressedText: String) {
        recap?.add(.user, CanvasMark.text(text, marks: canvasRiding))
        if handleBoardLine(text) { return }
        if let model, model.callLineNeedsRouting(text) {
            noteChip("새 작업")
            _ = model.sendRoutedCallLine(withLayout(CanvasMark.text(text, marks: canvasRiding), marks: canvasRiding), heardAt: routingHeard, brief: boardBlock())
            return
        }
        applyDesk(text, selection: selection, addressedText: addressedText)
    }

    func beginRecap(model: DarvisViewModel) {
        let now = Date()
        recapBlock = CallRecap.isEnabled()
            ? CallRecap.block(record: CallRecapStore().load(now: now), recentChat: model.messages, now: now) : nil
        recap = usesRealtime ? nil : CallRecapRecorder(startedAt: now)
        desk.setRecap(recapBlock)
    }

    func endRecap() {
        if let recap, CallRecap.isEnabled() { CallRecapStore().save(recap.record()) }
        recap = nil
        recapBlock = nil
        desk.setRecap(nil)
    }

    func ensureDesk() {
        let baseWriter = judgeLuna?.writer ?? judgeWriter
        desk.setWriter(CortexRouterClient.shared.frontDeskWriter(fallback: baseWriter))
        desk.setJobs(model?.callJobs.snapshots(activeOnly: false) ?? [])
    }

    private func applyDesk(_ text: String, selection: CallJobSelection, addressedText: String) {
        ensureDesk()
        let jobs = model?.callJobs.snapshots(activeOnly: false) ?? []
        if !visible.blocksUtterance, let jobID = visible.takeContinue() {
            var send = CallVisible.makeSend(
                kind: .steer(jobID: jobID, text: text),
                jobs: jobs,
                nextID: jobID,
                say: CallVisible.continueTitle
            )
            send.kind = .steer(jobID: jobID, text: withBrief(withRedlinePictures(text)))
            sentRedline(text, job: jobID)
            presentRoute(send, riskyHeld: true, jobs: jobs, decided: Date())
            return
        }
        let reply = deskStash.take(text: text) ?? desk.ask(text)
        let action = CallFrontDesk.decide(reply, jobs: jobs)
        let decided = Date()
        switch action {
        case .newJob(let body, let say):
            guard let model else { return }
            let words = body
            let body = withBrief(withRedlinePictures(body))
            let draft: CallJobDraft
            do { draft = try model.prepareCallJob(body, selection: selection, addressedText: addressedText) }
            catch {
                model.showCallNotice(error.localizedDescription)
                return
            }
            var send = CallVisible.makeSend(
                kind: .newJob(words),
                jobs: jobs,
                nextID: model.callJobs.nextSpokenID,
                say: say,
                draft: draft
            )
            send.kind = .newJob(body)
            noteChip(CanvasLineRoute.chip(.desk(words), newJob: model.callJobs.nextSpokenID))
            sentRedline(words, job: model.callJobs.nextSpokenID)
            presentRoute(send, riskyHeld: false, jobs: jobs, decided: decided)
        case .steer(let jobID, let steerText, let say):
            var send = CallVisible.makeSend(
                kind: .steer(jobID: jobID, text: steerText),
                jobs: jobs,
                nextID: jobID,
                say: say
            )
            send.kind = .steer(jobID: jobID, text: withBrief(withRedlinePictures(steerText)))
            sentRedline(steerText, job: jobID)
            noteChip("\(jobID)번에 이어서")
            presentRoute(send, riskyHeld: true, jobs: jobs, decided: decided)
        case .cancel(let jobID, let say):
            let send = CallVisible.makeSend(
                kind: .cancel(jobID: jobID),
                jobs: jobs,
                nextID: jobID,
                say: say
            )
            presentRoute(send, riskyHeld: true, jobs: jobs, decided: decided)
        case .status(let jobID, let say):
            dropCountdown()
            visible.present(.status(jobID: jobID, say: say), jobs: jobs, decidedAt: decided, now: Date())
            noteCard(decided)
            if let spoken = CallVisible.caption(visible.face) { sayLine(spoken) }
            state.visible = visible.face
        case .ask(let say):
            dropCountdown()
            if say.contains("어느") || say.contains("번호") || say.contains("몇 번") {
                let picks = !say.contains("멈")
                let kind: CallVisibleKind = picks ? .steer(jobID: "", text: withRedlinePictures(text)) : .cancel(jobID: "")
                if picks { sentRedline(text, job: "") }
                visible.present(.picker(kind: kind, say: say), jobs: jobs, decidedAt: decided, now: Date())
                noteCard(decided)
                if case .picker = visible.face {
                    sayLine(CallVisible.pickerHead)
                } else if let line = CallVisible.caption(visible.face) {
                    sayLine(line)
                }
            } else {
                visible.present(.chat(say), jobs: jobs, decidedAt: decided, now: Date())
                sayLine(say)
            }
            state.visible = visible.face
        case .chat(let say):
            noteChip(CanvasLineRoute.chatChip)
            dropCountdown()
            visible.present(.chat(say), jobs: jobs, decidedAt: decided, now: Date())
            liveCheckTrace?("desk answer", say)
            sayLine(say)
            state.visible = visible.face
        }
    }
}

extension CallWindowController {
    fileprivate func applyCanvasLine(_ outcome: CanvasLineOutcome, marks: [CanvasMark], spoken: String, heardAt: Date) -> Bool {
        let first = marks.first?.nodeID
        switch outcome {
        case .unchanged:
            if state.layout == .canvas { canvasChipNode = .some(nil) }
            return false
        case .desk:
            canvasChipNode = .some(first)
            return false
        case .gone:
            model?.showCallNotice(CanvasMark.goneLine)
            return true
        case .trace(let mark):
            startCodeTrace(spoken, mark: mark)
            addChip(mark.nodeID, CanvasLineRoute.chip(outcome))
            return true
        case .draft(let words, let marks):
            if addDraft(words, marks: marks) { addChip(first, CanvasLineRoute.chip(outcome)) }
            return true
        case .continueJob(let jobID, let text, let appMark):
            var pictures = RedlineController.shared.takeCallPictures(upTo: heardAt)
            if let appMark, let picture = canvasCrop(appMark) {
                pictures.append(RedlineMark(number: (pictures.map(\.number).max() ?? 0) + 1,
                                            wordIndex: spoken.split(whereSeparator: \.isWhitespace).count, path: picture.path))
            }
            addChip(first, CanvasLineRoute.chip(outcome))
            sendMarked(spoken, text: withLayout(text, marks: marks), to: jobID, pictures: pictures)
            return true
        case .continueCard(let cardID, let text):
            addChip(first, CanvasLineRoute.chip(outcome))
            startCardFix(cardID, text: withLayout(text, marks: marks), words: spoken)
            return true
        }
    }

    fileprivate func noteChip(_ text: String?) {
        guard case .some(let node) = canvasChipNode else { return }
        addChip(node, text)
        canvasChipNode = nil
    }

    func addChip(_ node: String?, _ text: String?) {
        guard let text else { return }
        let now = Date()
        state.canvasRouteChips.removeAll { now.timeIntervalSince($0.at) >= CanvasMark.fadeSeconds }
        let frame = node.flatMap { state.canvasPen.nodes[$0] }?.frame
            ?? state.canvasPen.nodes.values.filter { $0.kind == .turn }.max { $0.frame.minX < $1.frame.minX }?.frame
        state.canvasRouteChips.append(CanvasRouteChip(nodeID: node, text: text, at: now, anchor: frame.map { CGPoint(x: $0.maxX, y: $0.minY) }))
    }

    func mergeIntoCountdown(_ words: String, endedAt: Date) -> Bool {
        guard CanvasBoardCommand.parse(words) == nil, !CanvasLineRoute.asksGrouping(words), !CanvasBoardBrief.asksClear(words) else { return false }
        guard let pending = visible.countdownSend, case .steer(let jobID, let earlier) = pending.kind else { return false }
        guard earlier != liveFrame.elementSendText else { return false }
        var peek = canvasMarks
        let marks = peek.take(upTo: endedAt)
        guard !marks.isEmpty, case .continueJob(let target, var text, let appMark) = decideCanvasLine(words, marks: marks), target == jobID else { return false }
        canvasMarks = peek
        state.canvasPen.rode(marks.map(\.id), at: Date())
        if let appMark, let picture = canvasCrop(appMark) {
            text = RedlineCall.withPictures(text, marks: [RedlineMark(number: 1, wordIndex: words.split(whereSeparator: \.isWhitespace).count, path: picture.path)],
                                            english: ReplyLanguage.isEnglish(words))
        }
        let jobs = model?.callJobs.snapshots(activeOnly: false) ?? []
        var send = CallVisible.makeSend(kind: .steer(jobID: jobID, text: earlier + "\n" + text), jobs: jobs, nextID: jobID, say: pending.say)
        send.kind = .steer(jobID: jobID, text: earlier + "\n" + text)
        addChip(marks.first?.nodeID, "\(jobID)번에 이어서")
        presentRoute(send, riskyHeld: true, jobs: jobs, decided: Date())
        return true
    }
}
