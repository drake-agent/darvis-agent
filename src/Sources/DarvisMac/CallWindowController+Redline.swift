import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

extension CallWindowController {
    func hideForRedline(_ hide: Bool) {
        guard hiddenForRedline != hide else { return }
        hiddenForRedline = hide
        if let window {
            window.alphaValue = hide ? 0 : 1
            if !hide { redlineShownAt = Date() }
            window.ignoresMouseEvents = hide
            if !hide, window.isVisible { window.orderFrontRegardless() }
        }
        listener?.noteShown(shownApproval)
    }

    var takesRedline: Bool { isOpen && !closing && realtime == nil && listener != nil }

    var redlineBlocker: String? {
        if model?.pendingConversationApproval?.pendingApproval != nil { return "승인 카드 · 리드라인 끝" }
        if RedlineCall.needsEyes(visible.face) { return "확인 카드 · 리드라인 끝" }
        return nil
    }

    func checkRedlineCards() {
        if let blocker = redlineBlocker { RedlineController.shared.endCall(notice: blocker); return }
        if case .routing(let card) = visible.face {
            RedlineController.shared.showCallCard(card.say, countdown: card.countdown.isEmpty ? nil : card.countdown)
        } else {
            RedlineController.shared.showCallCard(nil)
        }
    }

    func redlineStopsUnseenCard(startedAt: Date) -> Bool {
        if hiddenForRedline, let blocker = redlineBlocker {
            RedlineController.shared.endCall(notice: blocker + " · 다시 말해 주세요")
            return true
        }
        if visible.blocksUtterance, let shown = redlineShownAt, startedAt < shown {
            model?.showCallNotice("카드가 뜨기 전 말 · 다시 말해 주세요")
            return true
        }
        return false
    }

    func startRedlineSend(_ words: String, job: String) {
        guard !redlinePictures.isEmpty else { return }
        let marks = redlinePictures
        redlinePictures = []
        if let older = redlineInFlight { cancelRedlineSend(older) }
        let line = RedlineController.shared.noteCallLine(words, outcome: .sending(job: job, pictures: marks.map(\.number)))
        redlineInFlight = (line, marks, job)
    }

    func settleRedlineSend(_ send: CallVisibleSend) {
        let refused = redlineSendRefused
        redlineSendRefused = false
        guard let flight = redlineInFlight, let first = flight.marks.first, Self.text(of: send).contains(first.path) else { return }
        if refused { cancelRedlineSend(flight); return }
        redlineInFlight = nil
        if let line = flight.line { RedlineController.shared.updateCallLine(line, outcome: .sent(job: flight.job, pictures: flight.marks.map(\.number))) }
    }

    func forgetRedlineSend() { redlineInFlight = nil }

    func checkRedlineInFlight() {
        guard let flight = redlineInFlight else { return }
        switch visible.face {
        case .routing, .picker: return
        case .none, .status, .sent, .closed: cancelRedlineSend(flight)
        }
    }

    private func cancelRedlineSend(_ flight: (line: UUID?, marks: [RedlineMark], job: String)) {
        redlineInFlight = nil
        RedlineController.shared.putBackCallPictures(flight.marks)
        if let line = flight.line { RedlineController.shared.updateCallLine(line, outcome: .cancelled(pictures: flight.marks.map(\.number))) }
    }

    nonisolated static func text(of send: CallVisibleSend) -> String {
        switch send.kind {
        case .newJob(let body): return body
        case .steer(_, let text): return text
        case .cancel: return ""
        }
    }
}

extension CallWindowController {
    func toggleCanvasPenIfShown() -> Bool {
        guard state.layout == .canvas, takesRedline, !hiddenForRedline, let window, window.isVisible, !window.isMiniaturized else { return false }
        setCanvasPen(!state.canvasPen.on)
        return true
    }

    func setCanvasPen(_ on: Bool) {
        let pen = state.canvasPen
        guard pen.on != on else { return }
        pen.on = on
        guard on else { return }
        pen.onStroke = { [weak self] box in self?.canvasStroke(box) }
        pen.onStrokePoints = { [weak self] points, box in self?.canvasStroke(points: points, box: box) ?? [] }
        pen.onTextStroke = { [weak self] node, gesture, lines in self?.canvasTextStroke(node, gesture: gesture, lines: lines) }
        pen.onSend = { [weak self] node in
            guard let self else { return }
            let aside = canvasMarks.setAside(except: node)
            _ = state.onTyped?(CanvasTextMark.sendWords)
            canvasMarks.putBack(aside)
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func dropCanvasPen() {
        canvasMarks.clear()
        state.canvasPen.reset()
    }

    private func canvasStroke(points: [CGPoint], box: CGRect) -> [UUID] {
        let targets = state.canvasPen.targets(points)
        guard !targets.isEmpty else { return [] }
        let at = Date()
        return targets.map { node in
            let mark = CanvasMark(kind: node.kind, nodeID: node.id, name: node.name, jobID: canvasJob(node.id), box: box)
            canvasMarks.add(mark, at: at)
            return mark.id
        }
    }

    private func canvasStroke(_ box: CGRect) -> UUID? {
        guard let node = state.canvasPen.target(box) else { return nil }
        let mark = CanvasMark(kind: node.kind, nodeID: node.id, name: node.name, jobID: canvasJob(node.id), box: box)
        canvasMarks.add(mark, at: Date())
        return mark.id
    }

    private func canvasTextStroke(_ nodeID: String, gesture: CanvasTextGesture, lines: [CanvasTextUnit]) -> UUID? {
        guard let node = state.canvasPen.nodes[nodeID] else { return nil }
        let mark = CanvasMark(kind: node.kind, nodeID: node.id, name: node.name, jobID: canvasJob(node.id),
                              note: CanvasTextMark.note(gesture, lines: lines))
        canvasMarks.add(mark, at: Date())
        return mark.id
    }

    func canvasJob(_ nodeID: String) -> String? {
        guard let model, let record = canvasTask(nodeID) else { return nil }
        return model.callJobs.job(for: record)?.id
    }

    func canvasTask(_ nodeID: String) -> TaskRecord? {
        guard let model, let kind = CanvasNodeKind(nodeID: nodeID) else { return nil }
        switch kind {
        case .agent, .app:
            guard let task = UUID(uuidString: String(nodeID.dropFirst("\(kind.rawValue)-".count))) else { return nil }
            return model.tasks.first { $0.id == task }
        case .box:
            let box = String(nodeID.dropFirst("box-".count))
            return model.tasks.filter { $0.canvasBox == box && $0.kind.isCodingAgent }.max { $0.createdAt < $1.createdAt }
        default:
            return nil
        }
    }

    func takeCanvasLine(_ words: String, upTo end: Date) -> (outcome: CanvasLineOutcome, marks: [CanvasMark]) {
        let marks = canvasMarks.take(upTo: end)
        if !marks.isEmpty { state.canvasPen.rode(marks.map(\.id), at: Date()) }
        return (decideCanvasLine(words, marks: marks), marks)
    }

    func decideCanvasLine(_ words: String, marks: [CanvasMark]) -> CanvasLineOutcome {
        var jobs: [String: String] = [:], gone: [String: String] = [:]
        for mark in marks where [.agent, .app, .box].contains(mark.kind) {
            if let job = canvasJob(mark.nodeID) { jobs[mark.nodeID] = job; continue }
            guard mark.kind == .app, let task = UUID(uuidString: String(mark.nodeID.dropFirst("app-".count))) else { continue }
            gone[mark.nodeID] = model?.tasks.first { $0.id == task }?.title ?? state.canvasBoard?.pictures[task] ?? state.appPreviewsSeen[task]?.absoluteString
        }
        return CanvasLineRoute.decide(words, marks: marks, liveNodes: state.canvasPen.liveNodes, liveJobs: jobs,
                                      cards: Set(state.canvasBoardCards.map { "card-\($0.id)" }), goneFrames: gone)
    }

    func canvasCrop(_ mark: CanvasMark) -> PointingAttachment? {
        guard let task = UUID(uuidString: String(mark.nodeID.dropFirst("app-".count))),
              let image = state.appShots[task]?.image ?? state.canvasBoardPictures[task], let box = mark.box,
              let node = state.canvasPen.nodes[mark.nodeID]?.frame,
              let crop = CodeTrace.crop(mark: box, node: node, bar: CallCanvasAppFrame.bar, imageSize: CGSize(width: image.width, height: image.height)),
              let base = RedlineController.shared.pointingBase else { return nil }
        do { return try CodeTracePicture.save(image, crop: crop, base: base) }
        catch { model?.showCallNotice(error.localizedDescription); return nil }
    }
}
