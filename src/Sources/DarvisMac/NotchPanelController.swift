import AppKit
import SwiftUI
import Observation
import DarvisCore
import DarvisUI
import DarvisHost

@MainActor @Observable
final class NotchPanelController {
    @ObservationIgnored var boardNote: (id: UUID, open: () -> Void)?
    @ObservationIgnored var onOpenDasks: ((String) -> Void)?
    @ObservationIgnored var onOpenGoals: ((UUID?) -> Void)?
    var isVisible = false
    var isExpanded = false
    var isPeeking = false
    var showsOverview = false
    var selectedTaskID: UUID?
    static let minimizeIdle = Setting("darvis.notch.minimizeIdle", default: true)
    var minimizesWhenIdle = NotchPanelController.minimizeIdle.value()
    var isMinimal: Bool { minimizesWhenIdle && !isExpanded && !isPeeking }
    @ObservationIgnored var hoverExit: Task<Void, Never>?
    var size = CGSize(width: 380, height: 76)
    var expandedSize = CGSize(width: 700, height: 580)
    var workspaceHeight: CGFloat?
    @ObservationIgnored var decisionTrayHeight: CGFloat = 0
    var expandedHeight: CGFloat {
        guard !showsOverview, model?.showSettings != true, model?.showMemos != true, model?.showCodexPrompt != true, model?.showWorkPlan != true, let workspaceHeight else {
            return expandedSize.height
        }
        return min(expandedSize.height, max(300, headerBottom + 24 + workspaceHeight + (plugins?.shown == nil ? 0 : HaloPluginNotchRow.rowHeight)))
    }
    var topClearance: CGFloat = 12
    var blackBandHeight: CGFloat = 12
    var headerInBand: Bool { isExpanded && hardwareNotchWidth > 0 }
    var headerTop: CGFloat { headerInBand ? 0 : topClearance }
    var headerRowHeight: CGFloat { headerInBand ? max(blackBandHeight, 44) : 56 }
    var headerBottom: CGFloat { headerTop + headerRowHeight }
    var shownBandHeight: CGFloat { headerInBand ? headerBottom : blackBandHeight }
    var headerTitleMaxWidth: CGFloat? {
        headerInBand ? max(0, (size.width - hardwareNotchWidth) / 2 - DarvisSpace.gutter.value - 44 - 2 * DarvisSpace.compact.value) : nil
    }
    var minimalTopClearance: CGFloat = 0
    var hardwareNotchWidth: CGFloat = 0
    var displayKind: DarvisNotchLookTiles.Display = .plain
    @ObservationIgnored var visibleRect: CGRect = .zero
    var satelliteNotchRect: CGRect = .zero
    @ObservationIgnored var satellitesFollowShell = false
    @ObservationIgnored var hosting: NotchShellHostingView<NotchPanelContent>?
    @ObservationIgnored var mouseMonitor: Any?
    @ObservationIgnored var localMonitor: Any?
    @ObservationIgnored var motionFrames: [CGRect]?
    @ObservationIgnored var drawnFrames: [NotchDrawnFrame]?
    @ObservationIgnored var costProbe: ((NotchMotionCost) -> Void)?
    @ObservationIgnored var forceReduceMotion = false
    @ObservationIgnored var panel: VoicePanel?
    @ObservationIgnored var model: DarvisViewModel?
    @ObservationIgnored var plugins: HaloPlugins?
    @ObservationIgnored var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var windowObservers: [NSObjectProtocol] = []
    @ObservationIgnored var previewNotch: CGSize?
    var pointerMovedAt = Date.distantPast
    @ObservationIgnored let approvalAlert = ApprovalAlertController()
    @ObservationIgnored var pointer: CGPoint?
    @ObservationIgnored var pointerPublishedAt = Date.distantPast
    @ObservationIgnored var pointerPublish: Task<Void, Never>?
    enum Pull {
        case idle
        case pressed(start: CGPoint, anchor: CGPoint, watch: Task<Void, Never>)
        case pulling(start: CGPoint, anchor: CGPoint, watch: Task<Void, Never>)
        case stranded
        case springing
    }
    var pull = Pull.idle
    var isPulling: Bool {
        switch pull {
        case .pulling, .stranded, .springing: true
        case .idle, .pressed: false
        }
    }
    var pullPress: (start: CGPoint, anchor: CGPoint)? {
        switch pull {
        case .pressed(let start, let anchor, _), .pulling(let start, let anchor, _): (start, anchor)
        default: nil
        }
    }
    @ObservationIgnored let goo = NotchGooOverlay()
    @ObservationIgnored var pullOwesMouseUp = false
    struct Breath {
        let heldFace: DarvisCharacterState
        let timer: Task<Void, Never>
    }
    var breath: Breath?
    var isBreathing: Bool { breath != nil }
    var heldCharacterState: DarvisCharacterState? { breath?.heldFace }
    @ObservationIgnored var lastStateChange = Date.distantPast
    @ObservationIgnored var breathCount = 0
    var strip: AnswerStrip.Line?
    @ObservationIgnored var stripShown: Set<UUID> = []
    @ObservationIgnored var stripTaken: Set<UUID> = []
    @ObservationIgnored var stripWaiting: UUID?
    @ObservationIgnored var stripTask: Task<Void, Never>?
    var live: AgentLiveLine.Line?
    var thoughtLine: AgentLiveLine.Line?
    var thoughtIsMeeting = false
    @ObservationIgnored var onStopThought: (() -> Void)?
    @ObservationIgnored var onOpenThought: ((UUID) -> Void)?
    @ObservationIgnored var thoughtNoteTimer: Task<Void, Never>?
    @ObservationIgnored var liveTimer: Task<Void, Never>?
    @ObservationIgnored var liveFloor: (taskID: UUID, width: CGFloat)?
    var foldedHeight: CGFloat = 32
    @ObservationIgnored var satelliteFrames: [CGFloat: CGRect] = [:]
    var bar: BubbleBar.Bar?
    @ObservationIgnored var autoPeekedKeys: Set<String> = []
    @ObservationIgnored var barCustomIdleTimeout: Duration?
    @ObservationIgnored var barIdle: Task<Void, Never>?
    @ObservationIgnored var barLeave: Task<Void, Never>?
    @ObservationIgnored var barDone: Task<Void, Never>?
    @ObservationIgnored var barTouchedAt = Date.distantPast
    @ObservationIgnored var barFloor: (taskID: UUID, width: CGFloat)?
    @ObservationIgnored var clickMonitor: Any?
    @ObservationIgnored var barKeyMonitor: Any?
    @ObservationIgnored var barLocalKeyMonitor: Any?
    var isTuckedAway = false
    @ObservationIgnored var fullscreenOverride: Bool? { didSet { syncVisibility() } }
    @ObservationIgnored var fullscreenNow = false
    @ObservationIgnored var spaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored var fullscreenRecheck: Task<Void, Never>?
    @ObservationIgnored var fullscreenPoll: Task<Void, Never>?
    static let fullscreenPollInterval: Duration = .milliseconds(1500)
    @ObservationIgnored var fullscreenProbe: (() -> Bool)?
    var speakHover = false
    @ObservationIgnored var speakLeave: Task<Void, Never>?
    @ObservationIgnored var speakHook: ((SpeakingRow.Action) -> Void)?
    @ObservationIgnored var decisionHook: ((TaskRecord, CodexApprovalDecision) -> Bool)?
    @ObservationIgnored var cancelHook: ((TaskRecord) -> Bool)?
    @ObservationIgnored var answerHook: ((TaskRecord, [String: String]) -> Bool)?
    var replyTyping = false
    var replyText = ""
    var holdsReturnKey: Bool { panel?.holdsReturn ?? false }
    @ObservationIgnored var replyFlights = 0
    var choreoStage: NotchChoreo.Stage = .rest
    var foldedShellSize = CGSize(width: 380, height: 76)
    var openShellSize = CGSize(width: 700, height: 580)
    @ObservationIgnored var drawnProgress: CGFloat = 0
    @ObservationIgnored var motionDeadline: CFTimeInterval = 0
    @ObservationIgnored var choreographyEnabled = true
    var swipeStretch: CGFloat = 0
    var swipeLeftEdge = true
    var swipeSettling = false
    @ObservationIgnored var swipeTracker = TaskSwipe.Tracker()
    @ObservationIgnored var detached: DetachedConversationController?
    @ObservationIgnored var tearStart: CGPoint?
    @ObservationIgnored var handedTaskID: UUID?
    @ObservationIgnored let resultCard = ResultCardController()
    @ObservationIgnored var seenAgentStatuses: [UUID: TaskStatus]?
    @ObservationIgnored var seenReviewStates: [UUID: CrossReviewState.State] = [:]
    @ObservationIgnored var seenUnjudged: Set<UUID> = []
    @ObservationIgnored var spotWaiting: Set<UUID> = []
    @ObservationIgnored var onSpotAnswer: ((UUID, AttentionVerdict.Answer) -> Void)?
    @ObservationIgnored var onFanInShown: ((UUID) -> Void)?
    @ObservationIgnored var fanInHandled: Set<UUID> = []
    @ObservationIgnored var fanInRetry: Task<Void, Never>?
    @ObservationIgnored var onCompareShown: ((UUID) -> Void)?
    @ObservationIgnored var compareHandled: Set<UUID> = []
    @ObservationIgnored var swipeSwitches = 0
    var reducesMotion: Bool { forceReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    func configure(model: DarvisViewModel, forceReduceMotion: Bool = false,
                   previewNotch: CGSize? = nil,
                   settings: @escaping () -> AnyView = { AnyView(EmptyView()) }) {
        guard panel == nil else { return }
        self.model = model
        self.previewNotch = previewNotch
        self.forceReduceMotion = forceReduceMotion
        let window = VoicePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "Darvis 패널"
        window.isReleasedWhenClosed = false
        window.isOpaque = false; window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.acceptsMouseMovedEvents = true
        window.hasShadow = false
        window.hidesOnDeactivate = false; window.isFloatingPanel = true
        window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onEscape = { [weak self] in
            guard let self else { return }
            if self.bar != nil { self.barEscape() }
            else if self.showsOverview { self.showsOverview = false; self.refreshContentSize() }
            else { self.hide() }
        }
        window.onReturn = { [weak self] in
            guard let self, self.bar?.phase == .asking else { return false }
            if self.replyTyping, let editor = self.panel?.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
            self.barPrimary()
            return true
        }
        window.onScroll = { [weak self] event in
            guard let self, let hosting = self.hosting else { return false }
            return self.swipe(Self.swipeSample(event), at: hosting.convert(event.locationInWindow, from: nil))
        }
        window.onMouseDown = { [weak self] location in
            guard let self, let hosting = self.hosting else { return }
            let point = hosting.convert(location, from: nil)
            self.pullPressed(at: point)
            self.pressBegan(at: point)
            self.tearPressed(at: point)
        }
        window.onMouseDragged = { [weak self] _ in
            self?.pullDragged()
            self?.tearDragged()
        }
        window.endsPull = { [weak self] in
            guard let self else { return false }
            if self.pullReleased() { return true }
            defer { self.pullOwesMouseUp = false }
            return self.pullOwesMouseUp
        }
        window.onMouseUp = { [weak self] in
            self?.tearStart = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self?.pressEnded() }
        }
        window.sharingType = Self.hidesFromCapture ? .none : .readOnly
        let host = NotchShellHostingView(rootView: NotchPanelContent(model: model, controller: self, forceReduceMotion: forceReduceMotion, settings: settings))
        host.sizingOptions = []
        let container = NSView()
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container
        hosting = host
        panel = window
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.pointerMoved()
                if event.type == .leftMouseDown, let self, event.window !== self.panel {
                    self.clickedElsewhere(windowNumber: event.window?.windowNumber ?? -1)
                }
            }
            return event
        }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.clickedElsewhere(windowNumber: event.windowNumber) }
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.position(); self?.refreshFullscreen() }
        }
        for name in [UsageGuideWindowController.willShow, AgentChatWindowController.willShow, DasksDecisionWindowController.willShow] {
            windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.model?.showSettings = false; if self.isExpanded { self.collapse() }; if self.isDetached { self.detached?.close() }
                }
            })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            spaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshFullscreen() }
            })
        }
    }

    func show(expanded: Bool = false, activate: Bool = true) {
        guard let panel else { return }
        if expanded, routesToDetached() {
            if !isVisible { show(expanded: false, activate: false) }
            return
        }
        resetChoreo()
        let open = expanded || model?.showCodexPrompt == true || model?.showWorkPlan == true || model?.showSettings == true || model?.showMemos == true
        if open != isExpanded { motionDeadline = CACurrentMediaTime() + Self.motionLimit }
        isExpanded = open
        isVisible = true
        position()
        refreshFullscreen()
        if activate { panel.makeKeyAndOrderFront(nil) }
        else { panel.orderFrontRegardless() }
    }

    func expand() {
        hoverExit?.cancel()
        if routesToDetached() { return }
        guard isVisible else { show(expanded: true); return }
        clearBar(); endSpeakHover(); updateKeyRefusal()
        panel?.makeKeyAndOrderFront(nil)
        play(expanding: true)
    }

    func collapse() {
        guard model?.showCodexPrompt != true, model?.showWorkPlan != true, model?.isSendingCodexPrompt != true else { return }
        showsOverview = false
        model?.stopListening(reason: "panel collapsed")
        play(expanding: false)
    }

    @ObservationIgnored var ignoresSystemPointer = false

    var coveredByCall = false

    deinit {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let barKeyMonitor { NSEvent.removeMonitor(barKeyMonitor) }
        if let barLocalKeyMonitor { NSEvent.removeMonitor(barLocalKeyMonitor) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        spaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }
}

@MainActor final class VoicePanel: NSPanel {
    var onEscape: (() -> Void)?
    var onMouseDown: ((NSPoint) -> Void)?
    var onMouseUp: (() -> Void)?
    var onMouseDragged: ((NSPoint) -> Void)?
    var endsPull: (() -> Bool)?
    private var keyBeforePress = false
    var onScroll: ((NSEvent) -> Bool)?
    var onReturn: (() -> Bool)?
    var refusesKey = false
    override var canBecomeKey: Bool { !refusesKey }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    private var owesKeyAfterClick = false
    private var keepsKeyForOpen = false
    var clicksTakeKey = false
    func keepsKeyAfterClick() { if owesKeyAfterClick { keepsKeyForOpen = true } }
    private var handlingReturn = false
    private var returnHold = BubbleBar.ReturnHold()
    private var returnHoldWatch: Task<Void, Never>?
    var holdsReturn: Bool { returnHold.holding }
    override func sendEvent(_ event: NSEvent) {
        if returnHold.holding, event.type == .keyDown || event.type == .keyUp {
            let isReturn = [36, 76].contains(event.keyCode)
            let kind: BubbleBar.ReturnHold.Event = event.type == .keyDown ? (isReturn ? .returnDown : .otherKeyDown)
                : (isReturn ? .returnUp : .otherKeyUp)
            if kind == .otherKeyDown, !Self.returnIsDown {
                endReturnHold(); giveBackKey()
                event.cgEvent?.post(tap: .cgSessionEventTap)
                return
            }
            switch returnHold.feed(kind) {
            case .swallow: return
            case .swallowAndHandBack: endReturnHold(); giveBackKey(); return
            case .pass: break
            }
        }
        if event.type == .keyDown && event.keyCode == 53 && attachedSheet == nil { onEscape?() }
        else if event.type == .keyDown && [36, 76].contains(event.keyCode) && attachedSheet == nil && takeReturn() {}
        else if event.type == .scrollWheel && attachedSheet == nil && onScroll?(event) == true {}
        else {
            let wasKey = isKeyWindow
            if event.type == .leftMouseDown { owesKeyAfterClick = false; keepsKeyForOpen = false; keyBeforePress = wasKey }
            if event.type == .leftMouseDragged { onMouseDragged?(event.locationInWindow) }
            if event.type == .leftMouseUp, endsPull?() == true {
                if let away = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000),
                                                 modifierFlags: event.modifierFlags, timestamp: event.timestamp,
                                                 windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
                                                 clickCount: event.clickCount, pressure: 0) {
                    super.sendEvent(away)
                }
                onMouseUp?()
                owesKeyAfterClick = false; keepsKeyForOpen = false
                if !keyBeforePress { DispatchQueue.main.async { [weak self] in self?.giveBackKey() } }
                return
            }
            if event.type == .leftMouseDown, clicksTakeKey, refusesKey, !wasKey {
                refusesKey = false; makeKey(); refusesKey = true
            }
            let refusing = refusesKey
            if event.type == .leftMouseDown { onMouseDown?(event.locationInWindow) }
            super.sendEvent(event)
            if event.type == .leftMouseUp { onMouseUp?() }
            if event.type == .leftMouseDown, refusing, !wasKey, isKeyWindow { owesKeyAfterClick = true }
            if event.type == .leftMouseUp, owesKeyAfterClick {
                owesKeyAfterClick = false
                let keeps = keepsKeyForOpen
                keepsKeyForOpen = false
                if !keeps { DispatchQueue.main.async { [weak self] in self?.giveBackKey() } }
            }
        }
    }

    private func takeReturn() -> Bool {
        handlingReturn = true
        defer { handlingReturn = false }
        return onReturn?() == true
    }

    private func beginReturnHold() {
        returnHold.begin()
        returnHoldWatch?.cancel()
        returnHoldWatch = Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, self.returnHold.holding else { return }
                if !Self.returnIsDown { break }
            }
            guard !Task.isCancelled, let self, self.returnHold.holding else { return }
            self.endReturnHold()
            self.giveBackKey()
        }
    }

    static var returnIsDown: Bool {
        if let returnDownForChecks { return returnDownForChecks }
        return CGEventSource.keyState(.combinedSessionState, key: 36) || CGEventSource.keyState(.combinedSessionState, key: 76)
    }
    static var returnDownForChecks: Bool?

    private func endReturnHold() {
        returnHold.end()
        returnHoldWatch?.cancel(); returnHoldWatch = nil
    }

    override func resignKey() {
        super.resignKey()
        if returnHold.holding { endReturnHold() }
    }

    func giveBackKey() {
        guard isKeyWindow, isVisible, attachedSheet == nil else { return }
        if handlingReturn { if !returnHold.holding { beginReturnHold() }; return }
        if returnHold.holding { return }
        let animation = animationBehavior
        animationBehavior = .none
        orderOut(nil)
        orderFrontRegardless()
        animationBehavior = animation
    }
}

struct NotchPanelContent: View {
    @AppStorage(NotchPanelController.minimizeIdle) private var minimizeIdle: Bool
    @AppStorage(NotchPanelController.hideFromCapture) private var hideFromCapture: Bool
    @AppStorage(AgentLiveLine.setting) private var agentLiveMode: String
    @Bindable var model: DarvisViewModel
    @Bindable var controller: NotchPanelController
    var forceReduceMotion = false
    var settings: () -> AnyView
    @State private var characterPressedAt: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var motionReduced: Bool { reduceMotion || forceReduceMotion }
    private var looksFollowMotion: Bool { !motionReduced && controller.choreographyEnabled }

    /// The header row with what the small notch shows over it (control bar, speaking row or the miniature).
    private var headerStack: some View {
        ZStack {
            DarvisPanelHeader(model: model, expanded: controller.isExpanded,
                              onExpand: { controller.expand() }, onConversation: { controller.showsOverview = false; controller.openConversation() },
                              onCollapse: { controller.collapse() }, onClose: { controller.hide() },
                              onCharacterPress: { characterPressedAt = Date() },
                              rowHeight: controller.headerRowHeight, titleMaxWidth: controller.headerTitleMaxWidth,
                              onDetach: controller.conversationPageShown && !controller.showsOverview ? { controller.detach() } : nil,
                              showingOverview: controller.showsOverview,
                              overviewHasWaiting: NotchFoldedWaitingDot.snapshot(model: model).hasWaiting,
                              onToggleOverview: { controller.toggleOverview() })
                .opacity(NotchStage.headerOpacity(minimal: controller.isMinimal))
                .allowsHitTesting(!controller.isMinimal)
                .accessibilityHidden(controller.isMinimal)
                .animation(NotchStage.headerAnimation(expanded: controller.isExpanded, reduced: motionReduced), value: controller.isMinimal)
            if controller.isMinimal {
                if let bar = controller.shownBar {
                    NotchControlBar(bar: bar, controller: controller, reduceMotion: motionReduced)
                        .id(bar.taskID)
                        .transition(DarvisNotchMotion.swap(reduceMotion: motionReduced))
                } else if controller.showsSpeakRow {
                    NotchSpeakingRow(model: model, controller: controller)
                        .transition(DarvisNotchMotion.swap(reduceMotion: motionReduced))
                } else {
                    miniatureButton
                        .transition(.opacity)
                }
            }
        }.frame(height: NotchStage.headerHeight(minimal: controller.isMinimal, shellHeight: controller.size.height,
                                              minimalTopClearance: controller.minimalTopClearance, open: controller.headerRowHeight))
        .modifier(ChoreoBlur(active: looksFollowMotion))
        .contextMenu { Button("설정…") { controller.showSettings() } }
    }

    /// The open page under the header; it fades and slides with the shell's progress.
    private var pageStack: some View {
        ZStack { page }
            .animation(NotchStage.pageSwapAnimation(reduced: motionReduced), value: pageKey)
            .frame(width: pageSize.width, height: pageSize.height)
            .opacity(looksFollowMotion ? 1 : NotchStage.pageOpacity(expanded: controller.isExpanded))
            .offset(y: NotchStage.pageOffset(expanded: controller.isExpanded, reduced: motionReduced))
            .animation(NotchStage.pageAnimation(expanded: controller.isExpanded, reduced: motionReduced), value: controller.isExpanded)
            .allowsHitTesting(controller.isExpanded)
            .accessibilityHidden(!controller.isExpanded)
            .modifier(ChoreoBlur(active: looksFollowMotion, blurs: false, page: true))
    }

    /// The shell with the header and the page, sized and animated.
    private var shellStack: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: NotchStage.topSpacerHeight(minimal: controller.isMinimal, topClearance: controller.headerTop,
                                                                minimalTopClearance: controller.minimalTopClearance))
            headerStack
            pageStack
        }
        .modifier(NotchShell(folded: controller.foldedShellSize, open: controller.openShellSize,
                             progress: controller.isExpanded ? 1 : 0, model: model, controller: controller, characterPressedAt: characterPressedAt))
        .animation(NotchStage.shellResizeAnimation(.expansion(expanded: controller.isExpanded), reduced: motionReduced),
                   value: controller.isExpanded)
        .animation(NotchStage.shellResizeAnimation(.peek, reduced: motionReduced), value: controller.isMinimal)
        .animation(NotchStage.shellResizeAnimation(.breath(breathing: controller.isBreathing), reduced: motionReduced),
                   value: controller.isBreathing)
        .animation(stripAnimation, value: controller.strip)
        .animation(liveAnimation, value: controller.shownLive)
        .animation(barAnimation, value: controller.bar)
        .animation(speakRowAnimation, value: controller.showsSpeakRow)
        .animation(motionReduced || !model.draft.isEmpty || model.responsePhase == .thinking ? nil : .easeOut(duration: 0.22),
                   value: controller.expandedHeight)
        .animation(motionReduced ? nil : NotchChoreo.pressAnimation(pressed: controller.choreoStage == .press), value: controller.choreoStage)
        .frame(width: controller.expandedSize.width, height: controller.expandedSize.height, alignment: .top)
    }

    /// The shell with the glow, dictation pill and satellites around it, in the notch's environment.
    private var decoratedShell: some View {
        shellStack
        .overlay(alignment: .top) {
            NotchListeningGlow(listening: model.isListening && model.answerSpeechTarget == nil && !controller.isExpanded,
                               width: max(280, controller.size.width * 1.7))
                .offset(y: controller.size.height)
        }
        .overlay(alignment: .top) {
            ZStack {
                if let line = model.liveDictation, !line.words.isEmpty, !controller.isExpanded {
                    LiveDictationPill(line: line).transition(.opacity)
                }
            }
            .darvisPadding(.horizontal, .regular)
            .offset(y: controller.size.height + 8)
            .animation(motionReduced ? nil : .easeOut(duration: 0.18), value: model.liveDictation == nil)
        }
        .overlay(alignment: .topLeading) {
            NotchSatellites(model: model, controller: controller, reduceMotion: motionReduced)
        }
        .background {
            if CommandLine.arguments.contains("--notch-preview") && CommandLine.arguments.contains("--glass-evidence") {
                GlassEvidenceBackground().allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .coordinateSpace(name: "notch-host")
        .modifier(NotchTuck(model: model, controller: controller, reduceMotion: motionReduced))
        .modifier(ResultCardSync(model: model, controller: controller))
        .modifier(MemoPageSync(model: model, controller: controller))
        .environment(\.colorScheme, .dark)
        .environment(\.darvisNotch, true)
        .environment(\.darvisNotchReducedMotion, forceReduceMotion)
        .environment(\.darvisReducedTransparency, CommandLine.arguments.contains("--reduce-transparency"))
    }

    /// The decorated shell following the settings, the answer and the live line.
    private var syncedShell: some View {
        decoratedShell
        .onChange(of: minimizeIdle) { _, value in controller.setMinimizesWhenIdle(value) }
        .onChange(of: hideFromCapture) { _, _ in controller.applyCaptureVisibility() }
        .onChange(of: model.responsePhase) { _, _ in controller.responsePhaseChanged() }
        .onChange(of: model.isSpeaking) { _, _ in controller.speakingChanged() }
        .onChange(of: model.characterState) { old, _ in controller.breathe(from: old) }
        .onChange(of: lastFinishedAt) { _, _ in
            controller.offerAnswerStrip()
        }
        .onChange(of: liveKey) { _, _ in controller.syncLiveLine() }
        .onChange(of: agentLiveMode) { _, _ in controller.syncLiveLine() }
        .onChange(of: barTaskKey) { _, _ in controller.syncBar() }
        .onAppear { controller.syncLiveLine() }
    }

    /// The synced shell following decisions and approvals.
    private var decidingShell: some View {
        syncedShell
        .onChange(of: model.hasPendingDecision) { _, _ in
            controller.refreshContentSize()
            controller.syncApprovalAlert()
            controller.offerDecisionAutoPeek()
        }
        .onChange(of: AgentInboxModel.shared.asks.map(\.id)) { _, _ in
            controller.syncBar()
            controller.offerDecisionAutoPeek()
        }
        .onChange(of: DarvisApprovalAlert.pendingTask(in: model)?.pendingApproval?.id) { _, _ in controller.syncApprovalAlert() }
        .onChange(of: model.decidingTaskID) { _, _ in controller.syncApprovalAlert() }
        .onChange(of: model.showSettings) { _, _ in controller.syncApprovalAlert() }
    }

    var body: some View {
        decidingShell
        .onChange(of: model.showCodexPrompt) { _, visible in
            if visible { controller.showsOverview = false }
            if visible && controller.isVisible { controller.expand() }
            else { controller.refreshContentSize() }
        }
        .onChange(of: model.showWorkPlan) { _, visible in
            if visible { controller.showsOverview = false }
            if visible && controller.isVisible { controller.expand() }
            else { controller.refreshContentSize() }
        }

        .onChange(of: model.showSettings) { _, visible in
            if visible && controller.isVisible { controller.showSettings() }
            else { controller.refreshContentSize() }
        }
    }

    @ViewBuilder private var page: some View {
        if model.showWorkPlan {
            WorkPlanScreen(model: model)
                .transition(DarvisNotchMotion.swap(reduceMotion: motionReduced))
        } else if model.showMemos {
            ThoughtMemoScreen(center: ThoughtCenter.shared, onClose: { model.showMemos = false })
                .transition(DarvisNotchMotion.swap(reduceMotion: motionReduced))
        } else if model.showSettings {
            settings()
                .transition(DarvisNotchMotion.swap(reduceMotion: motionReduced))
        } else if controller.showsOverview {
            NotchOverviewPage(model: model, controller: controller)
                .transition(DarvisNotchMotion.swap(reduceMotion: motionReduced))
        } else {
            VStack(spacing: 0) {
            if let plugins = controller.plugins { HaloPluginNotchRow(plugins: plugins) }
            DarvisNotchWorkspace(
                model: model,
                expanded: controller.isExpanded,
                presentsPrompts: controller.isVisible && controller.isExpanded,
                selectedTaskID: $controller.selectedTaskID,
                onContentHeightChange: controller.updateWorkspaceHeight,
                onTrayHeightChange: { controller.decisionTrayHeight = $0 },
                dasks: LaunchMode.isPlain ? DasksTurnsModel.shared : nil,
                goals: LaunchMode.isPlain ? GoalCenter.shared.waitingGoals : [],
                offers: LaunchMode.isPlain ? PlateOfferDesk.shared : nil,
                onOpenDasks: { id in controller.onOpenDasks?(id) },
                onOpenGoal: { controller.onOpenGoals?($0) },
                onOpenSession: { session in
                    if controller.isExpanded { controller.collapse() }
                    AgentInboxModel.shared.open?(session)
                }
            )
            .onChange(of: controller.isExpanded) { _, expanded in
                if expanded && LaunchMode.isPlain { GoalCenter.shared.refresh() }
            }
                .scaleEffect(x: 1 + (controller.swipeLeftEdge ? -controller.swipeStretch : controller.swipeStretch), y: 1,
                             anchor: controller.swipeLeftEdge ? .trailing : .leading)
                .animation(controller.swipeSettling && !motionReduced ? TaskSwipe.snap : nil, value: controller.swipeStretch)
            }
            .transition(DarvisNotchMotion.swap(reduceMotion: motionReduced))
        }
    }

    private var pageKey: Int {
        model.showWorkPlan ? 1 : model.showMemos ? 2 : model.showSettings ? 3 : controller.showsOverview ? 4 : 0
    }

    private var miniatureButton: some View {
        Button { controller.openStrip() } label: {
            ZStack(alignment: .leading) {
                Color.clear
                if let live = controller.shownLive {
                    NotchLiveLine(line: live, width: max(0, controller.liveContentWidth), hardwareWidth: controller.hardwareNotchWidth,
                                  reduceMotion: motionReduced)
                        .padding(.leading, controller.liveLeading)
                        .id(live.taskID)
                        .transition(DarvisNotchMotion.swap(reduceMotion: motionReduced))
                }
                if let strip = controller.shownStrip {
                    stripText(strip)
                        .font(Font(NotchPanelController.stripFont))
                        .foregroundStyle(.white)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(width: controller.stripTextWidth, alignment: .leading)
                        .padding(.leading, controller.stripTextLeading)
                        .id(strip.taskID)
                        .transition(DarvisNotchMotion.swap(reduceMotion: motionReduced))
                }
            }
                .frame(width: controller.size.width, height: controller.size.height, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(miniatureLabel)
            .accessibilityValue(miniatureAccessibilityValue)
            .help(controller.shownLive?.recording == true ? miniatureLabel : "")
    }

    private var miniatureAccessibilityValue: String {
        let base = controller.shownStrip?.text ?? miniatureLiveText ?? miniatureStatus
        let waiting = NotchFoldedWaitingDot.snapshot(model: model).count
        guard waiting > 0 else { return base }
        return base.isEmpty ? "결재함 \(waiting)건 대기" : "\(base) · 결재함 \(waiting)건 대기"
    }

    private var miniatureLiveText: String? {
        guard let live = controller.shownLive else { return nil }
        if live.recording, controller.thoughtIsMeeting { return "회의 녹음 중 · 누르면 멈추고 정리" }
        return live.accessibilityText
    }

    @ViewBuilder private func stripText(_ strip: AnswerStrip.Line) -> some View {
        let isolated = AnswerStrip.isolated(strip.text)
        if strip.failed {
            HStack(spacing: DarvisSpace.tight.value) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(DarvisTheme.attention(for: .dark))
                Text(verbatim: isolated)
            }
        } else {
            Text(verbatim: isolated)
        }
    }

    private var miniatureLabel: String {
        if controller.shownStrip != nil { return "답 열기" }
        if controller.shownLive?.recording == true { return controller.thoughtIsMeeting ? "회의 녹음 멈추기" : "생각 녹음 멈추기" }
        return controller.shownLive == nil ? "Darvis 패널 펼치기" : "작업 열기"
    }

    private var stripAnimation: Animation? {
        if motionReduced { return nil }
        return controller.strip != nil ? DarvisNotchMotion.appear : DarvisNotchMotion.collapse
    }

    private var liveAnimation: Animation? {
        if motionReduced { return nil }
        return controller.shownLive != nil ? DarvisNotchMotion.appear : DarvisNotchMotion.collapse
    }

    private var barAnimation: Animation? {
        if motionReduced { return nil }
        return controller.bar != nil ? DarvisNotchMotion.appear : DarvisNotchMotion.collapse
    }

    private var speakRowAnimation: Animation? {
        if motionReduced { return nil }
        return controller.showsSpeakRow ? DarvisNotchMotion.appear : DarvisNotchMotion.collapse
    }

    private var barTaskKey: String? {
        guard let id = controller.bar?.taskID else { return nil }
        let task = model.tasks.first(where: { $0.id == id })
        return BubbleBar.watchKey(for: task, stopping: task.map(model.isStopping) ?? false)
    }

    private var liveKey: AgentLiveLine.Line? { AgentLiveLine.line(in: model.tasks, mode: .always) }

    private var lastFinishedAt: [Date] {
        model.tasks.compactMap { $0.status == .completed || $0.status == .failed ? $0.updatedAt : nil }
    }

    private var pageSize: CGSize {
        NotchStage.pageSize(expandedWidth: controller.expandedSize.width, expandedHeight: controller.expandedHeight,
                            headerBottom: controller.headerBottom)
    }

    private var miniatureStatus: String {
        if let error = model.errorMessage { return "오류: \(error)" }
        if model.taskFlags.contains(where: { $0.contains(.awaitingApproval) }) { return StatusWord.awaitingApproval }
        if model.taskFlags.contains(where: { $0.contains(.awaitingInput) }) { return StatusWord.awaitingAnswer }
        if model.showsDisconnected { return "Mac 끊김" }
        switch model.responsePhase {
        case .listening: return "듣는 중"
        case .thinking: return model.lastTask(where: { !$0.isDisjoint(with: [.running, .queued]) })?.missionStatusLine ?? "답변 만드는 중"
        case .speaking: return "말하는 중"
        case .idle: return "대기 중"
        }
    }
}

private struct ChoreoBlur: ViewModifier {
    let active: Bool
    var blurs = true
    var page = false
    @Environment(\.notchMotionProgress) private var progress
    func body(content: Content) -> some View {
        let look = active ? NotchChoreo.look(progress) : .sharp
        content
            .blur(radius: blurs ? look.blur : 0)
            .opacity(active && page ? NotchChoreo.pageOpacity(progress) : look.opacity)
    }
}

private struct NotchMotionProgressKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }

extension EnvironmentValues {
    var notchMotionProgress: CGFloat {
        get { self[NotchMotionProgressKey.self] }
        set { self[NotchMotionProgressKey.self] = newValue }
    }
}

private struct DrawnShell: Equatable {
    let rect: CGRect
    let progress: CGFloat
}

private struct NotchTuck: ViewModifier {
    @AppStorage(NotchVisibility.hideInFullscreenSetting) private var hideInFullscreen: Bool
    @AppStorage(NotchVisibility.externalSetting) private var externalMode: String
    var model: DarvisViewModel
    var controller: NotchPanelController
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let tucked = controller.isTuckedAway
        let lift: CGFloat = tucked && !reduceMotion ? -(controller.size.height + 16) : 0
        content
            .offset(y: lift)
            .opacity(tucked && reduceMotion ? 0 : 1)
            .animation(reduceMotion ? DarvisNotchMotion.reducedFade : .timingCurve(0.77, 0, 0.175, 1, duration: 0.25), value: tucked)
            .onChange(of: model.isSpeaking) { _, _ in controller.syncVisibility() }
            .onChange(of: model.canMuteSpeech) { _, _ in controller.speakButtonsChanged() }
            .onChange(of: model.isListening) { _, _ in controller.syncVisibility() }
            .onChange(of: model.isPreparingSpeech) { _, _ in controller.syncVisibility() }
            .onChange(of: model.isFinishingSpeech) { _, _ in controller.syncVisibility() }
            .onChange(of: model.hasPendingDecision) { _, _ in controller.syncVisibility() }
            .onChange(of: hideInFullscreen) { _, _ in controller.syncVisibility() }
            .onChange(of: externalMode) { _, _ in controller.syncVisibility() }
    }
}

private struct NotchShell: AnimatableModifier {
    @AppStorage(DarvisNotchLook.glassIntensity) private var glassIntensity: Double
    @AppStorage(DarvisNotchLookTiles.Display.notched.setting) private var lookNotched: String
    @AppStorage(DarvisNotchLookTiles.Display.plain.setting) private var lookPlain: String
    @AppStorage(DarvisNotchLookTiles.Display.external.setting) private var lookExternal: String
    private var solidBlack: Bool {
        let raw: String
        switch controller.displayKind { case .notched: raw = lookNotched; case .plain: raw = lookPlain; case .external: raw = lookExternal }
        return DarvisNotchLook(rawValue: raw) == .black
    }
    @Environment(\.darvisSolidSurface) private var reduceTransparency
    var folded: CGSize
    var open: CGSize
    var progress: CGFloat
    var model: DarvisViewModel
    var controller: NotchPanelController
    var characterPressedAt: Date?
    private var width: CGFloat { NotchChoreo.size(folded: folded, open: open, progress: progress).width }
    private var height: CGFloat { NotchChoreo.size(folded: folded, open: open, progress: progress).height }
    private var shellOpacity: Double {
        1 - (1 - DarvisNotchStyle.shellOpacity(glassIntensity)) * 0.38
    }
    var animatableData: AnimatablePair<AnimatablePair<CGSize.AnimatableData, CGSize.AnimatableData>, CGFloat> {
        get { AnimatablePair(AnimatablePair(folded.animatableData, open.animatableData), progress) }
        set {
            folded.animatableData = newValue.first.first
            open.animatableData = newValue.first.second
            progress = newValue.second
        }
    }

    func body(content: Content) -> some View {
        let width = width, height = height, progress = progress
        return content.frame(width: width, height: height, alignment: .top)
            .environment(\.notchMotionProgress, progress)
            .overlay(alignment: .topLeading) {
                NotchCharacter(model: model, controller: controller, pressedAt: characterPressedAt, shellWidth: width)
            }
            .clipShape(DarvisNotchShape())
            .background {
                if controller.isMinimal || solidBlack {
                    DarvisNotchShape().fill(.black)
                } else if reduceTransparency {
                    DarvisNotchShape().fill(DarvisNotchStyle.surface)
                } else {
                    DarvisNotchShape()
                        .fill(.clear)
                        .glassEffect(.regular, in: DarvisNotchShape())
                        .background {
                            DarvisNotchShape()
                                .fill(DarvisNotchStyle.canvas.opacity(shellOpacity))
                        }
                        .overlay(alignment: .top) {
                            LinearGradient(stops: [.init(color: .black, location: 0),
                                                   .init(color: .black, location: 0.72),
                                                   .init(color: .clear, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                                .frame(height: max(controller.shownBandHeight + DarvisSpace.section.value, height))
                                .mask(alignment: .top) {
                                    DarvisNotchShape().frame(width: width, height: height)
                                }
                        }
                        .overlay {
                            NotchVoiceLight(listening: controller.isExpanded && model.isListening
                                            && model.answerSpeechTarget == nil)
                        }
                }
            }
            .overlay {
                if !controller.isMinimal, !reduceTransparency {
                    DarvisNotchShape.edge.stroke(.white.opacity(DarvisOpacity.edge.value), lineWidth: 1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onGeometryChange(for: DrawnShell.self) { DrawnShell(rect: $0.frame(in: .named("notch-host")), progress: progress) } action: {
                controller.drawnProgress = $0.progress
                controller.updateVisibleRect($0.rect)
            }
    }
}

@MainActor enum VoicePanelKeys {
    static func returnDown(_ down: Bool?) { VoicePanel.returnDownForChecks = down }
}

private struct MemoPageSync: ViewModifier {
    var model: DarvisViewModel
    var controller: NotchPanelController
    func body(content: Content) -> some View {
        content.onChange(of: model.showMemos) { _, visible in
            if visible && controller.isVisible { controller.expand() }
            else { controller.refreshContentSize() }
        }
    }
}
