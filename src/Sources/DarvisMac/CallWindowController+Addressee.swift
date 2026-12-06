import AppKit
import AVFoundation
import OSLog
import Carbon
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

extension CallWindowController {
    func momentLine() -> String? {
        guard let name = lastApp else { return nil }
        if Date().timeIntervalSince(titleReadAt) > 1, let pid = lastPID {
            titleReadAt = Date()
            lastTitle = nil
            if !MomentContext.isBlocked(MomentApp(name: name, bundleID: lastBundle, pid: pid)) {
                let app = AXUIElementCreateApplication(pid)
                var window: CFTypeRef?
                if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success, let window,
                   CFGetTypeID(window) == AXUIElementGetTypeID() {
                    var title: CFTypeRef?
                    if AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success,
                       let text = title as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty {
                        lastTitle = ConversationWork.redacted(text, limit: 40)
                    }
                }
            }
        }
        guard let title = lastTitle, title != name else { return name }
        return "\(name) · \(title)"
    }
}

extension CallWindowController {
    func loadAddressee() {
        state.agentMode = UserDefaults.standard.bool(forKey: AgentWork.enabledKey)
        state.onAgentMode = { [weak self] in self?.toggleAgentMode() }
        state.canvas = false
        state.canvasDetail = nil
        state.canvasMoves = [:]
        state.canvasPages = []
        state.appShots = [:]
        state.appPreviewsSeen = [:]
        loadLiveApp()
        CanvasDiagramBoard.shared.begin()
        state.canvasDiagram = nil
        state.onBoardOpen = { [weak self] id in self?.openBoard(id) }
        state.onBoardMake = { [weak self] in self?.makeBoard(nil) }
        state.onBoardPrevious = { [weak self] in self?.openPreviousBoard() }
        state.onBatchApprove = { [weak self] in self?.approveBatch() }
        state.onBatchDecline = { [weak self] in self?.declineBatch() }
        state.onOpenLink = { url in if url.scheme == "https" { NSWorkspace.shared.open(url) } }
        state.onCanvasPicked = { [weak self] line in self?.noteBriefDecision(line) }
        state.canvasRouteChips = []
        state.canvasContextNote = nil
        state.canvasBoardCards = []
        state.canvasBatchNote = nil
        boardCardsReadAt = .distantPast
        openBoardAtCallOpen()
        state.onCanvas = { [weak self] on in self?.setCanvas(on) }
        state.onCanvasPen = usesRealtime ? nil : { [weak self] on in
            guard let self, self.takesRedline else { return }
            self.setCanvasPen(on)
        }
        state.onRedline = { RedlineController.shared.callPen() }
        state.showsHeard = AddresseeSettings.isEnabled() && !usesRealtime
        state.showsIgnored = AddresseeSettings.showsIgnored()
        repliedTask = nil
        wasSpeaking = false
        if !usesRealtime { warmJudge() }
    }

    fileprivate func warmJudge() {
        guard state.showsHeard, let luna = judgeLuna else { return }
        Task { await luna.warmUp() }
    }

    func addresseeSettingsChanged() {
        state.showsIgnored = AddresseeSettings.showsIgnored()
        let on = AddresseeSettings.isEnabled() && realtime == nil
        guard on != state.showsHeard else { return }
        state.showsHeard = on
        if !on { gate?.clear(); utterances.removeAll() } else if isOpen { warmJudge() }
        guard let window, window.isVisible, !closing, state.layout == .call || state.layout == .work else { return }
        position(window, layout: state.layout, animate: true)
    }

    func makeGate() -> AddresseeGate {
        let desk = self.desk
        let stash = self.deskStash
        let judge: AddresseeGate.Judge = { line, context in
            let reply = await desk.judgeLine(line, context: context)
            if !Task.isCancelled { stash.store(text: line, reply: reply) }
            return reply.addressee
        }
        let gate = AddresseeGate(judge: judge, isSecret: { SecretText.containsCredentials($0) },
                                 send: { [weak self] id, text in
                                     guard let self, let heard = self.utterances.removeValue(forKey: id) else { return }
                                     let pressed = self.gate?.lines.first { $0.id == id }.map { AddresseeGate.wasPressed($0.state) } ?? false
                                     if !pressed, case .join = self.visible.lineOnCard(text, typed: false),
                                        self.handleCardLine(text, heard: heard, typed: false, gateLine: id) { return }
                                     self.deliver(text, heard: heard, line: id)
                                 })
        gate.canAsk = { [weak self] in (self?.state.showsHeardColumn ?? false) && !(self?.hiddenForRedline ?? false) }
        gate.judgesNamed = { _ in desk.hasRecap }
        gate.frontApp = { [weak self] in
            guard let self, self.state.sharesScreen, let name = self.lastApp,
                  !MomentContext.isBlocked(MomentApp(name: name, bundleID: self.lastBundle, pid: self.lastPID)) else { return nil }
            return name
        }
        gate.onChange = { [weak self, weak gate] in
            guard let self, let gate else { return }
            self.state.heard = gate.lines
            self.state.heardCount = gate.heardCount
            self.state.sentCount = gate.sentCount
            let retained = Set(gate.lines.map(\.id))
            self.utterances = self.utterances.filter { retained.contains($0.key) }
        }
        gate.onIgnored = { [weak self] _ in self?.glanceAside() }
        gate.onJudged = { [weak self] verdict, source, seconds in
            let kind: String, reason: String
            switch verdict {
            case .toDarvis: kind = "toDarvis"; reason = ""
            case .notForDarvis(let why): kind = "notForDarvis"; reason = why
            case .unsure(let why): kind = "unsure"; reason = why
            }
            self?.addresseeLog.notice("addressee \(kind, privacy: .public) \(reason, privacy: .public) via \(source.rawValue, privacy: .public) \(Int(seconds * 1000), privacy: .public) ms")
        }
        state.onHeardSend = { [weak gate] id in gate?.sendLine(id) }
        state.onHeardDismiss = { [weak gate] id in gate?.dismiss(id) }
        return gate
    }

    func heard(_ heard: HandsFreeUtterance) {
        ensureDesk()
        guard let model else { return }
        let heard = HandsFreeUtterance(text: heard.text, approvalID: heard.approvalID, approvalDigest: heard.approvalDigest,
                                       approvalTask: heard.approvalTask, startedAt: heard.startedAt,
                                       voiced: heard.voiced, endedAt: heard.endedAt,
                                       selection: heard.selection ?? model.captureCallJobSelection())
        if redlineStopsUnseenCard(startedAt: heard.startedAt) { return }
        if mergeIntoCountdown(heard.text, endedAt: heard.endedAt) { return }
        if handleCardLine(heard.text, heard: heard, typed: false) { return }
        let approval = model.pendingConversationApproval?.pendingApproval != nil
        guard let gate, AddresseeRouting.route(heard.text, gateOn: state.showsHeard, approvalPending: approval) == .gate else {
            let line = state.showsHeard ? gate?.recordSent(heard.text) : nil
            if approval, SpokenApprovalAnswer.looksLikeAnswer(heard.text) { model.sendHandsFree(heard.text, heard: heard, shown: shownApproval); return }
            deliver(heard.text, heard: heard, line: line)
            return
        }
        gate.policy = AddresseeSettings.unsure()
        utterances[gate.hear(heard.text)] = heard
    }

    func noteDarvis() {
        guard let gate, let model else { return }
        if let task = model.tasks.last(where: { $0.kind == .conversation && $0.createdAt >= state.since }), task.status.isTerminal,
           task.id != repliedTask {
            repliedTask = task.id
            if task.status == .completed, let text = task.result?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                gate.addReply(AgentNarration.leading(text, count: 2, limit: 160) ?? String(text.prefix(160)))
            }
            gate.darvisFinishedAt = Date()
        }
        let speaking = model.isSpeaking
        if wasSpeaking, !speaking { gate.darvisFinishedAt = Date() }
        wasSpeaking = speaking
    }

    fileprivate func glanceAside() {
        let token = UUID()
        asideToken = token
        state.asideAt = Date()
        state.aside = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.asideToken == token else { return }
                self.state.aside = false
            }
        }
    }
}
