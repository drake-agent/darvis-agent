import AppKit
import AVFoundation
import OSLog
import Carbon
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

extension CallWindowController {
    static let islandDuration: TimeInterval = 0.3

    func openPill(model: DarvisViewModel) {
        if let window, !(window is CallPillPanel) { window.orderOut(nil); self.window = liteParked as? CallPillPanel }
        liteParked = nil
        resetLadder()
        state.startedAt = Date(); state.since = Date()
        state.lite = true
        state.liteCard = .none
        state.answerSeen = [:]
        state.resetLiteAnswer()
        state.layout = .pill
        state.desktop = false
        state.mic = .live
        state.showsKeyboard = false
        state.sharesScreen = CallMode.sharesScreen() && MomentContext.settingEnabled()
        MomentContext.callOverride = state.sharesScreen
        loadAddressee()
        presentPill(model: model)
        startListening(model: model)
        startSync()
        DarvisAnnouncer.announce("통화를 시작했어요. 말하면 들어요.")
    }

    func presentPill(model: DarvisViewModel) {
        let screen = notchScreen()
        let reading = screen.map { NotchScreenReading(NotchScreenInputs(screen: $0)) }
        state.liteIsland = (reading?.hardwareWidth ?? 0) > 0 && (reading?.safeTop ?? 0) > 0
        if let reading, state.liteIsland { state.liteNotch = CGSize(width: reading.hardwareWidth, height: reading.safeTop) }
        let panel = (window as? CallPillPanel) ?? makePillPanel(model: model)
        window = panel
        morphTimer?.invalidate()
        panel.level = state.liteIsland ? NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3) : .floating
        positionPill(panel, card: .none, screen: screen)
        notch?.coverForCall(true)
        if state.liteIsland, !reduceMotion {
            state.morph = 0
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            panel.makeKey()
            animateMorph(to: 1, duration: CallWindowController.islandDuration) {}
        } else {
            state.morph = 1
            let target = panel.frame
            let drops = !reduceMotion && !state.liteIsland
            if drops { panel.setFrame(target.offsetBy(dx: 0, dy: 8), display: false) }
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            panel.makeKey()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0.15 : 0.22
                panel.animator().alphaValue = 1
                if drops { panel.animator().setFrame(target, display: true) }
            }
        }
    }

    @discardableResult
    func moveLite(toPill: Bool, layout: CallLayout) -> Bool {
        guard state.lite, let model, let current = window, current.isVisible, !closing else { return false }
        guard toPill != (current is CallPillPanel) else { return true }
        let next: NSWindow
        if toPill {
            next = (liteParked as? CallPillPanel) ?? makePillPanel(model: model)
            state.liteCard = .none
            state.liteAnswerTurn = nil
            state.layout = .pill
            state.morph = 1
            positionPill(next, card: .none)
            next.alphaValue = 1
            next.orderFrontRegardless()
        } else {
            next = liteParked.flatMap { $0 is CallPillPanel ? nil : $0 } ?? makeWindow(model: model)
            state.liteCard = .none
            state.morph = 1
            state.layout = layout
            position(next, layout: layout, animate: false)
            next.alphaValue = 1
            next.orderFront(nil)
        }
        current.ignoresMouseEvents = false
        current.orderOut(nil)
        liteParked = current
        window = next
        return true
    }

    private func makePillPanel(model: DarvisViewModel) -> CallPillPanel {
        let size = CallPillMetrics.panelSize(.none)
        let panel = CallPillPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        panel.title = "Darvis 통화"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        let hosting = ClickThroughHostingView(rootView: CallPillRoot(model: model, call: state, controller: self))
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        return panel
    }

    func positionPill(_ window: NSWindow, card: CallLiteCard, screen: NSScreen? = nil) {
        guard let screen = screen ?? window.screen ?? notchScreen() else { return }
        let shell = notch?.shellScreenRect.flatMap { screen.frame.intersects($0) ? $0 : nil }
        let frame = CallWindowController.pillFrame(card: card, screen: screen.frame, visible: screen.visibleFrame, answer: state.liteAnswerHeight,
                                                   island: state.liteIsland ? state.liteNotch : nil,
                                                   centerX: state.liteIsland ? nil : shell?.midX)
        window.setFrame(frame, display: true, animate: false)
    }

    nonisolated static func pillFrame(card: CallLiteCard, screen: CGRect, visible: CGRect, answer: CGFloat = CallPillMetrics.transcriptHeight,
                                      island: CGSize? = nil, centerX: CGFloat? = nil) -> CGRect {
        if let island {
            let size = CallPillMetrics.islandSize(card, notch: island, answer: answer)
            return CGRect(x: (screen.midX - size.width / 2).rounded(), y: screen.maxY - size.height, width: size.width, height: size.height)
        }
        let size = CallPillMetrics.panelSize(card, answer: answer)
        let menuBar = max(24, screen.maxY - visible.maxY)
        let cardTop = screen.maxY - menuBar - 6
        let x = ((centerX ?? screen.midX) - size.width / 2).rounded()
        let clampedX = min(max(x, screen.minX), screen.maxX - size.width)
        return CGRect(x: clampedX, y: cardTop + CallPillMetrics.margin - size.height, width: size.width, height: size.height)
    }

    func toggleLiteCard(_ card: CallLiteCard) {
        if card == .transcript { state.liteTranscriptClick = Date() }
        if state.liteCard == .answer, let model {
            state.liteAnswerOpener.closed(key: CallLiteAnswer.shownTurn(tasks: model.tasks, since: state.since, sticky: state.liteAnswerTurn)
                .flatMap(CallLiteAnswer.key))
        }
        setLiteCard(state.liteCard == card ? .none : card)
    }

    private func setLiteCard(_ next: CallLiteCard) {
        guard state.lite, let panel = window as? CallPillPanel, panel.isVisible, !closing, next != state.liteCard else { return }
        let answer = state.liteAnswerHeight
        if CallPillMetrics.cardHeight(next, answer: answer) >= CallPillMetrics.cardHeight(state.liteCard, answer: answer) {
            positionPill(panel, card: next)
            state.liteCard = next
            listener?.noteShown(shownApproval)
        } else {
            state.liteCard = next
            listener?.noteShown(shownApproval)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak panel] in
                guard let self, let panel, self.state.lite, self.state.liteCard == next, panel.isVisible, !self.closing else { return }
                self.positionPill(panel, card: next)
            }
        }
    }

    func refreshPill() {
        guard let model else { return }
        for task in model.tasks where task.kind == .conversation && task.createdAt >= state.since && state.answerSeen[task.id] == nil {
            if let result = task.result, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { state.answerSeen[task.id] = Date() }
        }
        guard window is CallPillPanel else { return }
        let sticky = state.liteCard == .answer ? state.liteAnswerTurn : nil
        let shown = CallLiteAnswer.shownTurn(tasks: model.tasks, since: state.since, sticky: sticky)
        let opens = state.liteAnswerOpener.tick(key: shown.flatMap(CallLiteAnswer.key), card: state.liteCard,
                                                transcriptClick: state.liteTranscriptClick, now: Date())
        guard opens || state.liteCard == .answer else { return }
        guard let shown else { setLiteCard(.none); return }
        let content = CallLiteAnswer.content(tasks: model.tasks, pages: state.canvasPages, since: state.since, sticky: shown.id)
        let height = CallLiteAnswer.height(content)
        if state.liteAnswerTurn != shown.id { state.liteAnswerTurn = shown.id }
        if opens, state.liteCard != .answer {
            state.liteAnswerHeight = height
            setLiteCard(.answer)
            DarvisAnnouncer.announce(content?.approval ?? content?.judgment ?? "답")
        } else if height != state.liteAnswerHeight {
            resizeAnswer(to: height)
        }
    }

    private func resizeAnswer(to height: CGFloat) {
        guard let panel = window as? CallPillPanel, panel.isVisible, !closing else { return }
        if height >= state.liteAnswerHeight {
            state.liteAnswerHeight = height
            positionPill(panel, card: .answer)
        } else {
            state.liteAnswerHeight = height
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak panel] in
                guard let self, let panel, self.state.lite, self.state.liteCard == .answer, self.state.liteAnswerHeight == height,
                      panel.isVisible, !self.closing else { return }
                self.positionPill(panel, card: .answer)
            }
        }
    }
}
