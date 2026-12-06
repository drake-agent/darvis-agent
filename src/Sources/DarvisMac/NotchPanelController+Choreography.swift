import AppKit
import SwiftUI
import Observation
import DarvisCore
import DarvisUI

extension NotchPanelController {

    func play(expanding: Bool) {
        if choreoStage != .rest { choreoStage = .rest }
        if isExpanded != expanding {
            motionDeadline = CACurrentMediaTime() + Self.motionLimit
            isExpanded = expanding
        }
        if !expanding { isPeeking = false }
        position()
    }

    func resetChoreo() {
        if choreoStage != .rest { choreoStage = .rest }
    }

    func pressBegan(at point: CGPoint) {
        guard isVisible, !isExpanded, !choreographing, choreoStage == .rest, !reducesMotion, !isTuckedAway,
              bar == nil, !showsSpeakRow, hosting?.isOnShell(point) == true else { return }
        choreoStage = .press
        position()
    }

    func pressEnded() {
        guard choreoStage == .press else { return }
        choreoStage = .rest
        position()
    }

    func pullPressed(at point: CGPoint) {
        switch pull {
        case .pressed(_, _, let watch): watch.cancel(); pull = .idle
        case .pulling(_, _, let watch): watch.cancel(); pull = .stranded
        case .idle, .stranded, .springing: break
        }
        pullOwesMouseUp = false
        guard isVisible, !isExpanded, !choreographing, !isTuckedAway, !isBreathing, !isPulling, bar == nil, !showsSpeakRow,
              !coveredByCall, panel?.attachedSheet == nil, let hosting, hosting.isOnShell(point) else { return }
        let shell = hosting.clickRegion.shellRect
        if !isMinimal {
            let talk = CGPoint(x: shell.minX + DarvisPanelHeader.characterCenter.x,
                               y: shell.minY + headerTop + headerRowHeight / 2)
            guard abs(point.x - talk.x) > 26 || abs(point.y - talk.y) > 26 else { return }
        }
        let x = min(max(point.x, shell.minX + NotchGoo.anchorRadius), shell.maxX - NotchGoo.anchorRadius)
        pull = .pressed(start: point, anchor: CGPoint(x: x, y: shell.maxY - NotchGoo.anchorRadius), watch: watchPullButton())
    }

    private func watchPullButton() -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, self.pullPress != nil else { return }
                if NSEvent.pressedMouseButtons & 1 == 0 { self.pullOwesMouseUp = self.pullReleased(); return }
            }
        }
    }

    func pullDragged() {
        guard let press = pullPress, let panel, let hosting else { return }
        let pointer = Self.globalPoint(NSEvent.mouseLocation)
        if case .pressed(let start, let anchorPoint, let watch) = pull {
            let local = hosting.convert(panel.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            guard NotchGoo.startsDrag(from: press.start, to: local) else { return }
            pull = .pulling(start: start, anchor: anchorPoint, watch: watch)
            hoverExit?.cancel()
            pressEnded()
            let anchor = Self.globalPoint(panel.convertPoint(toScreen: hosting.convert(press.anchor, to: nil)))
            goo.begin(anchor: anchor, sharing: Self.hidesFromCapture ? .none : .readOnly, reduceMotion: reducesMotion)
        }
        goo.move(cursor: pointer)
    }

    func pullReleased() -> Bool {
        let pulled: Bool
        switch pull {
        case .pressed(_, _, let watch): watch.cancel(); pull = .idle; pulled = false
        case .pulling(_, _, let watch): watch.cancel(); pull = .springing; pulled = true
        case .stranded: pull = .springing; pulled = true
        case .idle, .springing: pulled = false
        }
        updateMouseAccess()
        guard pulled else { return false }
        goo.end(reduceMotion: reducesMotion) { [weak self] in
            guard let self else { return }
            if case .springing = self.pull { self.pull = .idle }
            self.pointerMoved()
        }
        return true
    }

    private static func globalPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
    }

    static func swipeSample(_ event: NSEvent) -> TaskSwipe.Sample {
        func phase(_ phase: NSEvent.Phase) -> TaskSwipe.Phase {
            if phase.contains(.began) { return .began }
            if phase.contains(.changed) { return .changed }
            if phase.contains(.ended) { return .ended }
            if phase.contains(.cancelled) { return .cancelled }
            return .other
        }
        let momentum = !event.momentumPhase.isEmpty
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        return TaskSwipe.Sample(dx: event.scrollingDeltaX * sign, dy: event.scrollingDeltaY * sign,
                                phase: phase(momentum ? event.momentumPhase : event.phase), momentum: momentum,
                                precise: event.hasPreciseScrollingDeltas)
    }

    var currentTaskID: UUID? { model.flatMap { DarvisNotchWorkspace.currentTaskID(model: $0, selected: selectedTaskID) } }

    @discardableResult
    func swipe(_ sample: TaskSwipe.Sample, at point: CGPoint? = nil) -> Bool {
        guard let model, isVisible, isExpanded, !choreographing, !showsOverview, !model.showSettings, !model.showMemos, !model.showWorkPlan, !model.showCodexPrompt,
              point.map({ $0.y > headerBottom }) ?? true, !overWorkerChips(point, model: model) else {
            swipeTracker = TaskSwipe.Tracker()
            if swipeStretch != 0 { swipeSettling = true; swipeStretch = 0 }
            return false
        }
        let output = swipeTracker.feed(sample)
        if let release = output.release {
            if release != 0, let next = TaskHistory.neighbor(of: currentTaskID, offset: release, in: model.tasks) {
                selectedTaskID = next
                swipeSwitches += 1
            }
            swipeSettling = true
            if swipeStretch != 0 { swipeStretch = 0 }
        } else if let stretch = output.stretch {
            let value = reducesMotion ? 0 : stretch
            swipeSettling = false
            if value != 0 { swipeLeftEdge = value < 0 }
            if swipeStretch != value { swipeStretch = value }
        }
        return output.consumed
    }

    private func overWorkerChips(_ point: CGPoint?, model: DarvisViewModel) -> Bool {
        guard let point, let band = DarvisNotchWorkspace.chipsBand(model: model, chipsOn: WorkerChips.setting.value(),
                                                                         inboxShown: AgentInboxModel.shared.summary.line != nil,
                                                                         askHeight: AgentInboxModel.shared.askRowHeight,
                                                                         trayHeight: decisionTrayHeight) else { return false }
        return band.contains(point.y - headerBottom)
    }

    var choreographing: Bool {
        isVisible && abs(drawnProgress - (isExpanded ? 1 : 0)) > 0.001 && CACurrentMediaTime() < motionDeadline
    }

    static let motionLimit: CFTimeInterval = 1.5

    var contentBlurred: Bool { drawnLook.blur > 0.1 || drawnLook.opacity < 0.99 }

    var drawnLook: NotchChoreo.Look {
        choreographyEnabled && !reducesMotion ? NotchChoreo.look(drawnProgress) : .sharp
    }

    func hide(cancelDraft: Bool = true) {
        guard model?.isSendingCodexPrompt != true, model?.isSendingWorkPlan != true else { return }
        model?.stopListening(reason: "panel closed")
        if cancelDraft, model?.showCodexPrompt == true || model?.isPreparingCodexPrompt == true { model?.cancelCodexDraft() }
        if cancelDraft, model?.showWorkPlan == true { model?.closeWorkPlan() }
        showsOverview = false
        isVisible = false
        resetChoreo()
        fullscreenPoll?.cancel(); fullscreenPoll = nil
        endStrip()
        clearBar()
        endSpeakHover()
        hoverExit?.cancel(); isPeeking = false
        panel?.orderOut(nil)
        syncApprovalAlert()
    }

    func syncApprovalAlert() {
        guard let model else { return }
        let screen = panel?.screen ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        approvalAlert.sync(model: model, panelShowsDecision: isVisible && isExpanded && model.showSettings == false || barShowsPendingApproval,
                           screen: screen, onOpen: { [weak self] in self?.openConversation() })
    }

    private var barShowsPendingApproval: Bool {
        guard let bar, case .approve(_, let approvalID, _) = bar.content, let model,
              let pending = DarvisApprovalAlert.pendingTask(in: model) else { return false }
        return pending.id == bar.taskID && pending.pendingApproval?.id == approvalID
    }

    func openConversation() {
        showsOverview = false
        model?.showSettings = false
        expand()
    }

    nonisolated static let hideFromCaptureKey = "darvis.notch.hideFromCapture"
    nonisolated static let hideFromCapture = Setting(hideFromCaptureKey, default: false)
    static var hidesFromCapture: Bool { UserDefaults.standard.bool(forKey: hideFromCaptureKey) }
    func applyCaptureVisibility() {
        panel?.sharingType = Self.hidesFromCapture ? .none : .readOnly
        MeetingHUDController.shared.applyCaptureVisibility()
    }

    func showSettings() {
        guard model?.showCodexPrompt != true, model?.isSendingWorkPlan != true, model?.isSendingCodexPrompt != true else { return }
        if model?.showWorkPlan == true { model?.closeWorkPlan() }
        showsOverview = false
        model?.showMemos = false
        model?.showSettings = true
        expand()
    }

    func showMemos() {
        guard model?.showCodexPrompt != true, model?.isSendingWorkPlan != true, model?.isSendingCodexPrompt != true else { return }
        showsOverview = false
        model?.openMemos()
        expand()
    }

    func updateWorkspaceHeight(_ height: CGFloat) {
        guard height.isFinite, height > 0, abs((workspaceHeight ?? 0) - height) >= 1 else { return }
        workspaceHeight = ceil(height)
        refreshContentSize()
    }

    func refreshContentSize() {
        if isExpanded { position() }
    }

    func position() {
        if !isMinimal { endStrip(); clearBar(); endSpeakHover() }
        guard isVisible, let panel, let screen = NotchScreenInputs.owningScreen(of: panel) else { return }
        let reading = NotchScreenReading(NotchScreenInputs(screen: screen), preview: previewNotch)
        let layout = NotchPanelLayout(reading: reading, expanded: isExpanded, minimal: isMinimal, breathing: isBreathing,
                                      decision: model?.hasPendingDecision == true,
                                      stripWidth: foldedLineWidth(hardwareWidth: reading.hardwareWidth))
        topClearance = layout.topClearance
        if layout.blackBandHeight != blackBandHeight { blackBandHeight = layout.blackBandHeight }
        minimalTopClearance = 0
        hardwareNotchWidth = layout.hardwareWidth
        if layout.display != displayKind { displayKind = layout.display }
        expandedSize = layout.hostFrame.size
        func other(expanded: Bool) -> NotchPanelLayout {
            NotchPanelLayout(reading: reading, expanded: expanded, minimal: !expanded && minimizesWhenIdle && !isPeeking,
                             breathing: isBreathing, decision: model?.hasPendingDecision == true,
                             stripWidth: foldedLineWidth(hardwareWidth: reading.hardwareWidth))
        }
        var open = (isExpanded ? layout : other(expanded: true)).shellSize
        open.height = expandedHeight
        var folded = (isExpanded ? other(expanded: false) : layout).shellSize
        if choreoStage == .press { folded = NotchChoreo.pressed(folded) }
        if openShellSize != open { openShellSize = open }
        if foldedShellSize != folded { foldedShellSize = folded }
        size = isExpanded ? open : folded
        foldedHeight = layout.foldedHeight
        if panel.frame != layout.hostFrame { panel.setFrame(layout.hostFrame, display: true) }
        hosting?.frame = CGRect(origin: .zero, size: layout.hostFrame.size)
        if visibleRect == .zero {
            updateVisibleRect(NotchShellGeometry.seedRect(hostSize: layout.hostFrame.size, shellSize: size))
        }
        updateKeyRefusal()
        syncVisibility()
        syncApprovalAlert()
    }

    private var use: NotchVisibility.Use {
        NotchVisibility.Use(
            listening: model?.isListening == true || model?.isPreparingSpeech == true || model?.isFinishingSpeech == true,
            speaking: model?.isSpeaking == true, agentLive: live != nil, decision: model?.hasPendingDecision == true,
            strip: strip != nil, bar: bar != nil, expanded: isExpanded || isPeeking)
    }

    var notchShowsStrip: Bool {
        var withStrip = use
        withStrip.strip = true
        return NotchVisibility.shows(fullscreen: fullscreenOverride ?? fullscreenNow, external: displayKind == .external,
                                     hideInFullscreen: NotchVisibility.hidesInFullscreen, mode: NotchVisibility.external, use: withStrip)
    }

    func syncVisibility() {
        let shows = NotchVisibility.shows(fullscreen: fullscreenOverride ?? fullscreenNow, external: displayKind == .external,
                                          hideInFullscreen: NotchVisibility.hidesInFullscreen, mode: NotchVisibility.external,
                                          use: use)
        defer { syncFullscreenPoll() }
        guard shows == isTuckedAway else { return }
        isTuckedAway = !shows
        if isTuckedAway { hoverExit?.cancel(); endSpeakHover() }
        updateMouseAccess()
    }

    func refreshFullscreen() {
        updateFullscreen()
        fullscreenRecheck?.cancel()
        fullscreenRecheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.updateFullscreen()
        }
    }

    private func syncFullscreenPoll() {
        let hiddenForFullscreen = isVisible && isTuckedAway && fullscreenOverride == nil && fullscreenNow
            && NotchVisibility.hidesInFullscreen
        guard hiddenForFullscreen else { fullscreenPoll?.cancel(); fullscreenPoll = nil; return }
        guard fullscreenPoll == nil else { return }
        fullscreenPoll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.fullscreenPollInterval)
                guard !Task.isCancelled, let self else { return }
                self.updateFullscreen()
            }
        }
    }

    var pollsFullscreen: Bool { fullscreenPoll != nil }

    private func updateFullscreen() {
        guard isVisible, let screen = panel?.screen else { return }
        let now = fullscreenProbe?() ?? Self.frontAppIsFullscreen(on: screen)
        guard now != fullscreenNow else { return }
        fullscreenNow = now
        syncVisibility()
    }

    static func frontAppIsFullscreen(on screen: NSScreen) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let primary = NSScreen.screens.first?.frame ?? screen.frame
        let target = CGRect(x: screen.frame.minX, y: primary.maxY - screen.frame.maxY,
                            width: screen.frame.width, height: screen.frame.height).insetBy(dx: 1, dy: 1)
        return windows.contains { window in
            guard (window[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == app.processIdentifier,
                  (window[kCGWindowLayer as String] as? Int ?? -1) >= 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String].flatMap({ CGRect(dictionaryRepresentation: $0 as! CFDictionary) })
            else { return false }
            return bounds.contains(target)
        }
    }

    var characterAnimates: Bool { isVisible && !isTuckedAway }

    func acceptsClick(at point: CGPoint) -> Bool {
        hosting?.clickRegion.acceptsClick(at: point, tuckedAway: isTuckedAway) ?? false
    }

    func updateKeyRefusal() {
        guard let panel else { return }
        let refuse = (shownBar != nil || bar != nil) && !replyTyping || showsSpeakRow
        guard panel.refusesKey != refuse else { return }
        panel.refusesKey = refuse
        if refuse { panel.giveBackKey() }
    }

    static let expandedHeight = NotchShellGeometry.expandedHeight
    static let decisionHeight = NotchShellGeometry.decisionHeight

    static func menuBarHeight(on screen: NSScreen) -> CGFloat {
        NotchScreenReading(NotchScreenInputs(screen: screen)).menuBarHeight
    }

    static let bareWidth = NotchShellGeometry.bareWidth

    static func frame(screenFrame: CGRect, safeTopInset: CGFloat, hardwareWidth: CGFloat = 0, expanded: Bool, minimal: Bool = false,
                      breathing: Bool = false, stripWidth: CGFloat? = nil, decision: Bool = false, menuBarHeight: CGFloat = 24) -> CGRect {
        NotchShellGeometry.frame(screenFrame: screenFrame, safeTopInset: safeTopInset, hardwareWidth: hardwareWidth,
                                 expanded: expanded, minimal: minimal, breathing: breathing, stripWidth: stripWidth,
                                 decision: decision, menuBarHeight: menuBarHeight)
    }
}
