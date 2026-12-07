import AppKit
import AVFoundation
import OSLog
import Carbon
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
final class CallWindowController: NSObject, NSWindowDelegate {
    static let shared = CallWindowController()

    var window: NSWindow?
    var liteParked: NSWindow?
    var litePending: CallLiteLadder.Pending?
    var liteHand = CallLiteLadder.Hand()
    var liteSettleTimer: Timer?
    private(set) var listener: HandsFreeListener?
    let state = CallWindowState()
    weak var model: DarvisViewModel?
    let appPreviews = AppPreviewSnapshots()
    let liveFrame = AppLiveFrame()
    lazy var canvasBrowser = CanvasBrowserRuntime(workspace: state.canvasBrowser)
    private var sync: Timer?
    private var keyMonitor: Any?
    private var activation: NSObjectProtocol?
    var lastApp: String?
    var lastPID: pid_t?
    var lastBundle = ""
    var titleReadAt = Date.distantPast
    var lastTitle: String?
    var onStopWork: (() -> Void)?
    var judgeWriter: OneShotWriter?
    var judgeLuna: CallFrontDeskLuna?
    let desk = CallFrontDeskSession()
    var recap: CallRecapRecorder?
    var recapBlock: String?
    let deskStash = CallDeskStash()
    let deskUndo = CallDeskUndo()
    let visible = CallVisibleSession()
    var countdownWake: UUID?
    var latency = CallLatency()
    var routingHeard: Date?
    var sendHeard: Date?
    let latencyLog = Logger(subsystem: "app.darvis", category: "CallLatency")
    var gate: AddresseeGate?
    var utterances: [UUID: HandsFreeUtterance] = [:]
    var keptLines: [HandsFreeUtterance] = []
    var repliedTask: UUID?
    var wasSpeaking = false
    var asideToken = UUID()
    let addresseeLog = Logger(subsystem: "app.darvis", category: "Addressee")

    var isOpen: Bool { window?.isVisible == true }
    var hiddenForRedline = false
    var redlinePictures: [RedlineMark] = []
    var redlineInFlight: (line: UUID?, marks: [RedlineMark], job: String)?
    var redlineSendRefused = false
    var redlineShownAt: Date?
    var canvasMarks = CanvasMarkQueue()
    var boardStore = CanvasBoardStore()
    var boardOpenedAt = Date()
    var boardFlip = CanvasBoardFlip()
    var boardDirtySince: Date?
    var boardPendingShots: [UUID: CGImage] = [:]
    var boardSavedShots: [UUID: ObjectIdentifier] = [:]
    var boardOpenings: [(board: UUID, at: Date)] = []
    var boardLanded: Set<UUID> = []
    var boardUnsaved: [UUID: CanvasBoard] = [:]
    var boardRetriedAt = Date.distantPast
    var boardLooking = false
    var canvasChipNode: String?? = nil
    var boardDasks: DasksBoardClient {
        let saved = DasksBoardClient.savedBoard()
        if boardDasksClient.board != saved { boardDasksClient = DasksBoardClient(board: saved); boardGoals = nil }
        return boardDasksClient
    }
    var boardDasksClient = DasksBoardClient()
    var cardFixes: [String: CardFixRun] = [:]
    var cardFixWatch: Task<Void, Never>?
    var briefAnswered: Set<UUID> = []
    var boardCardsReadAt = Date.distantPast
    var boardGoals: (at: ContinuousClock.Instant, goals: [DasksGoal])?
    let boardNoteID = UUID()
    var boardAllowedFolders: () -> [String] = { ProjectSelection.restore().map { [CanvasBoard.folder($0.path)] } ?? [] }
    var canvasRiding: [CanvasMark] = []

    var liveCheckSource: HandsFreeFileSource?
    var liveCheckTrace: ((String, String?) -> Void)?
    var liveCheckRealtimeKey: (() -> String?)?
    var liveCheckRealtimeConnect: XAIRealtimeSession.Connect?
    var liveCheckReplyAudio: ((Data) -> Void)?
    private(set) var realtime: XAIRealtimeSession?
    private var realtimeTools: RealtimeCallTools?
    private lazy var xaiTranscriber: FallbackTranscriber = {
        let fallback = FallbackTranscriber.app()
        fallback.onNote = { [weak self] note in self?.speechNote = (note, Date()) }
        return fallback
    }()
    private var speechNote: (text: String, at: Date)?

    weak var notch: NotchPanelController?

    func configure(model: DarvisViewModel, notch: NotchPanelController? = nil) {
        self.model = model
        self.notch = notch
        _ = canvasBrowser
        canvasBrowser.workspace.existingCanvasMaxY = { [weak self] in
            self?.state.canvasNodeRects.values.map(\.maxY).max() ?? 0
        }
        model.onLineAudible = { [weak self] in
            let now = Date()
            MainActor.assumeIsolated {
                guard let self, self.window?.isVisible == true else { return }
                self.noteSound(at: now)
            }
        }
        setCallEntries(model)
        state.onMoveCall = { [weak self] style in self?.moveCall(to: style) }
        configureColumn()
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let model = self.model, (model.onCall != nil) != CallMode.isEnabled() { self.settingChanged() }
                self.themeSettingsChanged()
                self.state.agentMode = UserDefaults.standard.bool(forKey: AgentWork.enabledKey)
                self.addresseeSettingsChanged()
                self.screenContextSettingChanged()
            }
        }
    }
    private var defaultsObserver: NSObjectProtocol?
    var measurePlayer: VoiceAudioPlayer?

    func settingChanged() {
        guard let model else { return }
        setCallEntries(model)
        if !CallMode.isEnabled() { close() }
    }

    private func setCallEntries(_ model: DarvisViewModel) {
        let on = CallMode.isEnabled()
        model.onCall = on ? { [weak self] in self?.open() } : nil
        model.onNotchCall = on ? { [weak self] in self?.open(request: .notch) } : nil
    }

    func toggle() { if isOpen { close() } else { open() } }

    func open(request: CallOpenRequest = .saved) {
        guard CallMode.isEnabled(), let model else { return }
        guard closePhase.requestOpen() else { reopenRequest = request; return }
        model.beginCall()
        if let window, window.isVisible {
            if state.lite { window.orderFrontRegardless(); window.makeKey() } else { window.makeKeyAndOrderFront(nil); NSApp.activate() }
            return
        }
        if CallLayout.opening(request: request, style: CallMode.style(), desktop: false) == .pill { openPill(model: model); return }
        if window is CallPillPanel { window = liteParked is CallPillPanel ? nil : liteParked }
        liteParked = nil
        resetLadder()
        state.lite = false
        state.startedAt = Date(); state.since = Date()
        state.layout = .call
        state.mic = .live
        state.showsKeyboard = false
        state.sharesScreen = CallMode.sharesScreen() && MomentContext.settingEnabled()
        MomentContext.callOverride = state.sharesScreen
        loadTheme()
        loadAddressee()
        presentWindow(model: model)
        startListening(model: model)
        startSync()
        DarvisAnnouncer.announce("통화를 시작했어요. 말하면 들어요.")
    }

    private func presentWindow(model: DarvisViewModel) {
        state.playing = true
        let window = window ?? makeWindow(model: model)
        self.window = window
        morphTimer?.invalidate()
        let screen = notchScreen()
        if state.desktop {
            presentOnDesktop(window, screen: screen)
            return
        }
        position(window, layout: .call, animate: false, screen: screen, band: true)
        captureNotch(in: window)
        state.morph = reduceMotion ? 1 : 0
        window.alphaValue = reduceMotion ? 0 : 1
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        notch?.coverForCall(true)
        if reduceMotion {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; window.animator().alphaValue = 1 }
            settle(window)
        } else {
            animateMorph(to: 1) { [weak self, weak window] in if let window { self?.settle(window) } }
        }
    }

    func moveCall(to style: CallMode.Style) {
        guard let model, let old = window, old.isVisible, !closing, !hiddenForRedline else { return }
        if style == .full { loadTheme() }
        let leavesCanvas = state.layout == .canvas
        guard state.move(to: style, desktop: state.desktop) else { return }
        if leavesCanvas { dropCanvasPen() }
        liteParked?.orderOut(nil); liteParked = nil
        resetLadder()
        morphTimer?.invalidate()
        old.orderOut(nil)
        window = nil
        if style == .lite {
            hideWallpaper()
            state.playing = false
            presentPill(model: model)
        } else {
            presentWindow(model: model)
        }
        listener?.noteShown(shownApproval)
        DarvisAnnouncer.announce(style == .lite ? "통화를 노치로 옮겼어요." : "통화를 큰 창으로 옮겼어요.")
    }

    var shownApproval: ShownApproval? {
        guard let model, let window else { return nil }
        return CallWindowState.shownApproval(tasks: model.tasks, since: state.since, lite: state.lite, liteCard: state.liteCard,
                                             layout: state.layout,
                                             visible: window.isVisible && !window.isMiniaturized && !closing && !hiddenForRedline,
                                             ladder: state.liteStep, detail: state.canvasDetail)
    }

    func close() {
        guard let window, window.isVisible, closePhase.beginClose() else { return }
        reopenRequest = .saved
        listener?.noteShown(nil)
        teardown()
        let finish = { [weak self, weak window] in
            window?.orderOut(nil)
            window?.alphaValue = 1
            self?.state.playing = false
            self?.notch?.coverForCall(false)
            if self?.closePhase.finishClose() == true, let self { self.open(request: self.reopenRequest) }
        }
        let pill = window is CallPillPanel
        if pill, state.liteIsland, !reduceMotion {
            animateMorph(to: 0, duration: CallWindowController.islandDuration) { finish() }
            return
        }
        if pill {
            let shrink = window.frame.insetBy(dx: window.frame.width * 0.04, dy: 0).offsetBy(dx: 0, dy: 8)
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = reduceMotion ? 0.15 : 0.2
                window.animator().alphaValue = 0
                if !reduceMotion { window.animator().setFrame(shrink, display: true) }
            }, completionHandler: { MainActor.assumeIsolated { finish() } })
            return
        }
        guard !reduceMotion, notch?.shellScreenRect != nil, !state.desktop, !state.lite else {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; window.animator().alphaValue = 0 }, completionHandler: { MainActor.assumeIsolated { finish() } })
            return
        }
        state.layout = .call
        position(window, layout: .call, animate: false, screen: notchScreen(), band: true)
        captureNotch(in: window)
        animateMorph(to: 0) { finish() }
    }
    private var closePhase = CallClosePhase()
    private var reopenRequest = CallOpenRequest.saved
    var closing: Bool { closePhase.isClosing }

    func windowWillClose(_ notification: Notification) {
        teardown()
        state.playing = false
        notch?.coverForCall(false)
    }

    var morphTimer: Timer?
    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let morphDuration: TimeInterval = CallMorphEasing.duration

    func animateMorph(to target: Double, duration: TimeInterval = CallWindowController.morphDuration, completion: @escaping () -> Void) {
        morphTimer?.invalidate()
        let from = state.morph, started = Date()
        morphTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                let linear = min(1, Date().timeIntervalSince(started) / duration)
                let t = CallMorphEasing.progress(linear)
                self.state.morph = from + (target - from) * t
                if linear >= 1 { timer.invalidate(); self.morphTimer = nil; completion() }
            }
        }
    }

    private func settle(_ window: NSWindow) {
        guard state.layout == .call, state.morph >= 1 else { return }
        position(window, layout: .call, animate: false, screen: window.screen, band: false)
    }

    func notchScreen() -> NSScreen? {
        if let shell = notch?.shellScreenRect, let screen = NSScreen.screens.first(where: { $0.frame.intersects(shell) }) { return screen }
        return NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func captureNotch(in window: NSWindow) {
        let frame = window.frame
        func local(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX - frame.minX, y: frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        state.notchRect = notch?.shellScreenRect.map(local) ?? .zero
        state.notchFaceRect = notch?.faceScreenRect.map(local) ?? .zero
    }

    private func teardown() {
        RedlineController.shared.callEnded()
        hideForRedline(false)
        dropCanvasPen()
        listener?.close()
        realtime?.stop(); realtime = nil
        realtimeTools = nil
        model?.callResultToRealtime = nil
        state.realtime = .off
        speechNote = nil
        sync?.invalidate(); sync = nil
        appPreviews.stop()
        liveFrame.close()
        canvasBrowser.stopAgent()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        MomentContext.callOverride = nil
        model?.stopSpeaking()
        CallVoiceRouting.active = false
        EchoReference.shared.enabled = false
        model?.endCall()
        closeBoard()
        CanvasDiagramBoard.shared.end()
        countdownWake = nil
        deskUndo.cancel()
        model?.dropHeldCallIntake()
        visible.reset()
        latency = CallLatency()
        state.visible = .none
        desk.setJobs([])
        deskStash.clear()
        endRecap()
        gate?.clear()
        utterances.removeAll()
        keptLines.removeAll()
        if let luna = judgeLuna { luna.reset(); Task { await luna.stop() } }
        state.aside = false
        state.micLive = false
        state.answerSeen = [:]
        state.resetLiteAnswer()
        resetLadder()
        frame.hide()
        hideWallpaper()
        window?.ignoresMouseEvents = false
        state.layout = .call
    }

    private let frame = CallScreenFrame()
    private var resumingApproval: (task: UUID, approval: UUID)?

    func stopAll() {
        guard isOpen else { return }
        state.mic = .stopped
        listener?.update { $0.mic = .stopped }
        if let realtime {
            realtime.stopListening()
            state.micLive = false
        }
        dropPending()
        refreshState()
    }

    private func dropPending() {
        keptLines.removeAll()
        dropCountdown()
        if visible.blocksUtterance { visible.cancel(now: Date()) }
        state.visible = visible.face
        gate?.dropJudging()
    }

    func hideWallpaper() {}
    func loadTheme() { state.desktop = false }
    private func themeSettingsChanged() {}
    private func presentOnDesktop(_ window: NSWindow, screen: NSScreen?) {}

    static let spaceBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

    func makeWindow(model: DarvisViewModel) -> NSWindow {
        let size = CallLayout.call.size
        let window = CallNSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = false
        window.title = "Darvis 통화"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = Self.spaceBehavior
        window.delegate = self
        let hosting = ClickThroughHostingView(rootView: CallRoot(model: model, call: state, controller: self))
        hosting.sizingOptions = []
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        let margin = CallShellMetrics.margin, side = CallResizeGrip.side, inset = CallResizeGrip.inset
        let grip = CallResizeGrip(frame: NSRect(x: size.width - margin - inset - side, y: margin + inset, width: side, height: side))
        grip.autoresizingMask = [.minXMargin, .maxYMargin]
        grip.setAccessibilityElement(true)
        grip.setAccessibilityRole(.handle)
        grip.setAccessibilityLabel("통화 창 크기 조절")
        grip.onResize = { [weak self] frame, ended in self?.userResized(to: frame, ended: ended) }
        container.addSubview(grip)
        resizeGrip = grip
        window.contentView = container
        return window
    }

    func position(_ window: NSWindow, layout: CallLayout, animate: Bool, screen: NSScreen? = nil, band: Bool = false) {
        if layout == .pill { positionPill(window, card: state.liteCard, screen: screen); return }
        guard let screen = screen ?? window.screen ?? notchScreen() else { return }
        let column = state.showsHeard && (layout == .call || layout == .work || layout == .canvas) ? CallWindowState.heardColumn : 0
        let scale = CallWindowSize.resizes(layout) || layout == .canvas ? CallWindowSize.stored() : CallWindowSize.one
        let card = CallWindowController.cardFrame(layout: layout, screen: screen.frame, visible: screen.visibleFrame, extra: column,
                                                  scale: scale)
        resizeGrip?.isHidden = !CallWindowSize.resizes(layout) || band
        state.faceScale = CallWindowSize.faceScale(scale)
        if column > 0, layout != .canvas { state.heardColumnWidth = CallWindowController.heardColumnWidth(layout: layout, cardWidth: card.width) }
        let margin = CallShellMetrics.margin
        let top = band ? screen.frame.maxY - card.maxY : margin
        state.cardTop = top
        let frame = NSRect(x: card.minX - margin, y: card.minY - margin, width: card.width + 2 * margin, height: card.height + margin + top)
        window.setFrame(frame, display: true, animate: animate && !reduceMotion)
    }

    nonisolated static func cardFrame(layout: CallLayout, screen: CGRect, visible: CGRect, extra: CGFloat = 0,
                                      scale: CGSize = CallWindowSize.one) -> CGRect {
        if layout == .bubble {
            let size = CallLayout.bubble.size
            return CGRect(x: visible.maxX - size.width - 24, y: visible.minY + 24, width: size.width, height: size.height)
        }
        let menuBar = max(24, screen.maxY - visible.maxY)
        let topGap: CGFloat = 10
        if layout == .column {
            let height = min(visible.height - 20, CallLayout.column.size.height)
            return CGRect(x: visible.maxX - 380 - 14, y: screen.maxY - menuBar - topGap - height, width: 380, height: height)
        }
        let base: CGFloat = layout == .canvas ? 0.85 : 0.7
        let work = CGSize(width: CallLayout.work.size.width * scale.width + extra, height: CallLayout.work.size.height * scale.height)
        let size = layout == .canvas ? CGSize(width: max(layout.size.width, work.width), height: max(layout.size.height, work.height))
            : CGSize(width: layout.size.width * scale.width + extra, height: layout.size.height * scale.height)
        let width = min(size.width, (screen.width * CallWindowSize.cap(scale.width, base: base)).rounded())
        let height = min(size.height, (visible.height * CallWindowSize.cap(scale.height, base: base)).rounded())
        return CGRect(x: screen.midX - width / 2, y: screen.maxY - menuBar - topGap - height, width: width, height: height)
    }

    nonisolated static func heardColumnWidth(layout: CallLayout, cardWidth: CGFloat) -> CGFloat {
        let full = CallWindowState.heardColumn
        if cardWidth >= layout.size.width + full { return full }
        return max(240, min(full, cardWidth - 420))
    }

    func startListening(model: DarvisViewModel) {
        EchoReference.shared.enabled = true
        CallVoiceRouting.active = true
        beginRecap(model: model)
        if usesRealtime {
            startRealtime(model: model)
            return
        }
        let transcriber: () -> any HandsFreeTranscribing = { [weak self] in
            if DarvisProfile.hearsOnThisMacOnly || ModelPreferences.current.speech == .mac { return OnDeviceFileTranscriber() }
            if ModelPreferences.current.speech == .xai, let self { return self.xaiTranscriber }
            return CortexSpeechTranscriber()
        }
        let listener = self.listener ?? (liveCheckSource == nil ? HandsFreeListener(transcriber: transcriber)
            : HandsFreeListener(transcriber: transcriber, inputAvailable: { true }, permission: { true }))
        listener.fileSource = liveCheckSource
        listener.liveShown = { [weak self] in self?.shownApproval }
        listener.detectorConfig = .call
        listener.onTrace = { [weak self, weak model] name, detail in
            let now = Date()
            if name == "segment end" { self?.noteSpeechEnded(at: now) }
            if name == "transcript" { self?.noteTranscript(at: now) }
            self?.liveCheckTrace?(name, detail)
        }
        CallShortReply.warm()
        if gate == nil { gate = makeGate() }
        listener.onUtterance = { [weak self] heard in self?.heard(heard) }
        listener.onBargeIn = { [weak model] in model?.bargeIn() }
        listener.onBargeInSettled = { [weak model] id, words in model?.settleBargeIn(id, words: words) }
        listener.onBargeInSustained = { [weak model] id in model?.cutBargeIn(id) }
        listener.isSpeaking = { [weak model] in model?.isSpeaking ?? false }
        listener.spokenDuring = { [weak model] start, end in model?.spoken(from: start, to: end) ?? [] }
        listener.lastSpokenQuestion = { [weak model] in model?.lastSpokenQuestion }
        listener.currentApproval = { [weak model] in model?.pendingConversationApproval?.pendingApproval?.id }
        listener.currentCallJobSelection = { [weak model] in model?.captureCallJobSelection() }
        listener.usesOnDeviceRecognition = { DarvisProfile.hearsOnThisMacOnly || ModelPreferences.current.speech == .mac }
        model.beforeApprovalDecision = { [weak self] task, decision in self?.approvalDecided(task, decision) }
        model.approvalDecisionFailed = { [weak self] task in self?.approvalFailed(task) }
        self.listener = listener
        listener.open()
        installKeyMonitor()
        if activation == nil {
            activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                           object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
                let name = app.localizedName, pid = app.processIdentifier, bundle = app.bundleIdentifier ?? ""
                MainActor.assumeIsolated { self?.lastApp = name; self?.lastPID = pid; self?.lastBundle = bundle }
            }
        }
        if lastApp == nil, let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastApp = front.localizedName; lastPID = front.processIdentifier; lastBundle = front.bundleIdentifier ?? ""
        }
    }

    var usesRealtime: Bool { !DarvisProfile.isGuest && (liveCheckRealtimeKey != nil || CallMode.usesXAIRealtime()) }

    private func startRealtime(model: DarvisViewModel) {
        realtime?.stop()
        let key = liveCheckRealtimeKey ?? XAIKey.keychain
        let tools = RealtimeCallTools(model: model)
        let instructions = XAIRealtimeAPI.instructions(base: RealtimeCallTools.instructions, recap: recapBlock)
        let definitions = RealtimeCallTools.definitions
        let session = liveCheckRealtimeConnect.map {
            XAIRealtimeSession(key: key, connect: $0, instructions: instructions, tools: definitions, fileSource: liveCheckSource)
        } ?? XAIRealtimeSession(key: key, instructions: instructions, tools: definitions, fileSource: liveCheckSource)
        session.onToolCall = { [weak tools] name, arguments in await tools?.run(name, arguments) ?? "Darvis가 지금 닫혀 있어요." } // copy:prompt
        realtimeTools = tools
        let toRealtime: (CallJob, String) -> Bool = { [weak session, weak tools] job, text in
            guard let session, let tools, session.state.isLive else { return false }
            guard let note = tools.finished(job, text) else { return true }
            return session.inform(note)
        }
        session.onUndeliveredToolOutput = { [weak model] output in model?.speakNotice(String(output.prefix(300))) }
        session.onState = { [weak self, weak session, weak model] value in
            guard let self, let session, self.realtime === session else { return }
            self.state.realtime = value
            self.state.micLive = value.isLive && !self.state.muted
            model?.callResultToRealtime = value.isLive ? toRealtime : nil
        }
        session.onTrace = { [weak self] name, detail in self?.liveCheckTrace?(name, detail) }
        session.onReplyAudio = { [weak self] pcm in self?.liveCheckReplyAudio?(pcm) }
        state.onOpenVoiceSettings = { [weak self, weak model] in
            self?.close()
            self?.notch?.coverForCall(false)
            model?.openSettings(page: .voice)
            self?.notch?.expand()
        }
        realtime = session
        session.start()
        state.realtime = session.state
        installKeyMonitor()
    }

    func escape() {
        if visible.blocksUtterance {
            visibleCancel()
            return
        }
        if state.layout == .canvas, state.closeDetail() { return }
        if escapeLiveApp() { return }
        if state.canvasPen.on { setCanvasPen(false); return }
        if workRunning { onStopWork?(); return }
        close()
    }

    func installKeyMonitor() {
        if keyMonitor != nil { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if event.keyCode == UInt16(kVK_Escape) {
                self.escape()
                return nil
            }
            if self.liveAppOwnsKeys() { return event }
            if self.sizeKey(event) { return nil }
            if self.visibleKey(event) { return nil }
            return event
        }
    }

    private(set) var resizeGrip: CallResizeGrip?

    func sizeKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.shift, .numericPad, .function])
        guard flags == .command, CallWindowSize.resizes(state.layout), let window, !closing else { return false }
        let current = CallWindowSize.stored()
        let next: CGSize
        switch Int(event.keyCode) {
        case kVK_ANSI_Equal, kVK_ANSI_KeypadPlus:
            next = CGSize(width: current.width * CallWindowSize.step, height: current.height * CallWindowSize.step)
        case kVK_ANSI_Minus, kVK_ANSI_KeypadMinus:
            next = CGSize(width: current.width / CallWindowSize.step, height: current.height / CallWindowSize.step)
        case kVK_ANSI_0, kVK_ANSI_Keypad0:
            next = CallWindowSize.one
        default:
            return false
        }
        CallWindowSize.store(next)
        resizeKeepingTop(window)
        return true
    }

    private func resizeKeepingTop(_ window: NSWindow) {
        let before = window.frame
        position(window, layout: state.layout, animate: false, screen: window.screen)
        var after = window.frame
        after.origin.x = (before.midX - after.width / 2).rounded()
        after.origin.y = before.maxY - after.height
        if let visible = window.screen?.visibleFrame {
            after.origin.x = min(max(after.origin.x, visible.minX - CallShellMetrics.margin), visible.maxX - after.width + CallShellMetrics.margin)
        }
        window.setFrame(after, display: true, animate: !reduceMotion)
    }

    private func userResized(to proposed: NSRect, ended: Bool) {
        guard let window, CallWindowSize.resizes(state.layout), !closing else { return }
        let layout = state.layout
        let margin = CallShellMetrics.margin, top = state.cardTop
        let base = layout.size
        let columnShown = state.showsHeard
        let column = columnShown ? CallWindowState.heardColumn : 0
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? proposed
        let maxCardWidth = screen.width * 0.95, maxCardHeight = screen.height * 0.95
        let cardWidth = min(maxCardWidth, max(base.width * CallWindowSize.range.lowerBound + column, proposed.width - 2 * margin))
        let cardHeight = min(maxCardHeight, max(base.height * CallWindowSize.range.lowerBound, proposed.height - margin - top))
        let scale = CGSize(width: CallWindowSize.clamp((cardWidth - column) / base.width), height: CallWindowSize.clamp(cardHeight / base.height))
        let width = (base.width * scale.width + column).rounded(), height = (base.height * scale.height).rounded()
        if columnShown { state.heardColumnWidth = CallWindowController.heardColumnWidth(layout: layout, cardWidth: width) }
        state.faceScale = CallWindowSize.faceScale(scale)
        let frame = NSRect(x: proposed.minX, y: proposed.maxY - (height + margin + top), width: width + 2 * margin, height: height + margin + top)
        window.setFrame(frame, display: true, animate: false)
        if ended { CallWindowSize.store(scale) }
    }

    private func visibleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.option) || flags.contains(.control) { return false }
        guard state.typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
            guard case .routing(let card) = visible.face, card.showsTimer else { return false }
            visibleSendNow()
            return true
        }
        if case .picker = visible.face, let raw = event.charactersIgnoringModifiers, raw.count == 1,
           let index = Int(raw), (1...CallVisible.maxPicks).contains(index) {
            visiblePick(index)
            return true
        }
        return false
    }

    var workRunning: Bool {
        guard let model else { return false }
        return model.tasks.contains { $0.kind == .conversation && $0.createdAt >= state.since && !$0.status.isTerminal }
    }

    func toggleMute() {
        state.mic = state.mic.toggled
        let mic = state.mic
        listener?.update { $0.mic = mic }
        listener?.refreshDevice()
        realtime?.setMuted(mic.isOff)
        if let realtime { state.micLive = realtime.state.isLive && !mic.isOff }
        refreshState()
    }

    func toggleAgentMode() {
        let on = !UserDefaults.standard.bool(forKey: AgentWork.enabledKey)
        UserDefaults.standard.set(on, forKey: AgentWork.enabledKey)
        state.agentMode = on
        model?.showCallNotice(on ? "에이전트 작업 모드 켰어요" : "에이전트 작업 모드 껐어요")
    }

    func toggleShareScreen() {
        if !state.sharesScreen, !MomentContext.settingEnabled() {
            model?.showCallNotice("설정에서 '지금 화면을 함께 보내기'가 꺼져 있어요")
            return
        }
        state.sharesScreen.toggle()
        MomentContext.callOverride = state.sharesScreen
    }

    private func screenContextSettingChanged() {
        guard state.sharesScreen, !MomentContext.settingEnabled() else { return }
        state.sharesScreen = false
        MomentContext.callOverride = false
    }

    func startSync() {
        sync?.invalidate()
        sync = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshState() }
        }
        refreshState()
    }

    func refreshState() {
        visible.tick(now: Date())
        if state.visible != visible.face { state.visible = visible.face }
        let diagrams = CanvasDiagramBoard.shared
        if let call = diagrams.call, diagrams.root == nil, let tasks = model?.tasks, let root = diagrams.callRoot(in: tasks, since: state.since) {
            diagrams.adopt(root: root.id, saved: root.canvasDiagram, call: call)
        }
        let diagram = diagrams.diagram; if diagram != state.canvasDiagram { state.canvasDiagram = diagram }
        followBoardLook()
        syncBoard()
        if realtime != nil { state.listenLine = nil; syncLayout(); return }
        guard let listener else { return }
        listener.noteShown(shownApproval)
        releaseKeptLines()
        state.hearing = listener.hearing
        state.micLive = listener.running && listener.pause == nil
        if let line = listener.stateLine { state.listenLine = line }
        else if let note = speechNote, Date().timeIntervalSince(note.at) < 4 { state.listenLine = note.text }
        else if listener.transcribing { state.listenLine = "알아듣는 중…" }
        else { state.listenLine = nil }
        state.moment = state.sharesScreen ? momentLine() : nil
        noteDarvis()
        if state.lite { refreshPill() }
        if state.layout == .canvas || state.lite { let pages = LivePagesSetup.pages(); if pages != state.canvasPages { state.canvasPages = pages } }
        appPreviews.sync(state.layout == .canvas ? model?.tasks : nil, state: state)
        if state.layout != .canvas, state.liveApp != nil { liveFrame.close() }
        if hiddenForRedline { checkRedlineCards() }
        checkRedlineInFlight()
        state.canvasPen.prune()
        syncLayout()
        if hiddenForRedline, let window, !window.ignoresMouseEvents { window.ignoresMouseEvents = true }
    }

    private func syncLayout(pressed: Bool = false) {
        guard let model, window?.isVisible == true else { return }
        if state.lite { stepLadder(model: model, pressed: pressed) }
        guard let window, window.isVisible else { return }
        let newest = model.tasks.last { $0.kind == .conversation && $0.createdAt >= state.since }
        let task = state.lite && state.liteStep == .column
            ? CallWorkPanel.turn(in: model.tasks, since: state.since, screenFirst: true) ?? newest : newest
        let layout = CallLayout.resolved(CallLayout.layout(for: task), canvas: state.canvas, desktop: state.desktop, lite: state.lite,
                                         ladder: state.liteStep)
        if layout != state.layout {
            if state.layout == .canvas { dropCanvasPen() }
            if (layout == .canvas || state.layout == .canvas), !reduceMotion {
                withAnimation(CallCanvasMetrics.morph) { state.layout = layout }
            } else {
                state.layout = layout
            }
            position(window, layout: layout, animate: true)
            if layout == .column { NSApp.deactivate(); window.orderFront(nil) }
        }
        let framed = CallLayout.showsFrame(for: task)
        if framed, !frame.isVisible {
            frame.onUserTookOver = { [weak self] in self?.userTookOver() }
            frame.show()
        } else if !framed, frame.isVisible {
            frame.hide()
        }
        if let latch = resumingApproval, !CallWindowController.latchHolds(latch, task: task) { resumingApproval = nil }
        window.ignoresMouseEvents = framed || resumingApproval != nil
    }

    private func stepLadder(model: DarvisViewModel, pressed: Bool) {
        let now = Date()
        let target = CallLiteLadder.target(tasks: model.tasks, since: state.since, hand: liteHand)
        let next = CallLiteLadder.next(shown: state.liteStep, target: target, pending: litePending, now: now, immediate: pressed)
        if next.pending != litePending {
            litePending = next.pending
            liteSettleTimer?.invalidate(); liteSettleTimer = nil
            if let due = next.pending?.due {
                liteSettleTimer = Timer.scheduledTimer(withTimeInterval: max(0, due.timeIntervalSince(now)) + 0.05, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.liteSettleTimer = nil; self?.syncLayout() }
                }
            }
        }
        guard next.step != state.liteStep, !hiddenForRedline else { return }
        let toPill = next.step == .notch
        guard moveLite(toPill: toPill, layout: CallLayout.resolved(.call, desktop: false, lite: true, ladder: next.step)) else { return }
        state.liteStep = next.step
        listener?.noteShown(shownApproval)
    }

    func resetLadder() {
        state.liteStep = .notch
        litePending = nil
        liteHand = CallLiteLadder.Hand()
        liteSettleTimer?.invalidate(); liteSettleTimer = nil
    }

    func setCanvas(_ on: Bool) {
        if state.lite {
            liteHand = CallLiteLadder.Hand(pinned: on, closedAt: on ? nil : Date())
            state.canvas = on
            if !on { state.closeDetail() }
            syncLayout(pressed: true)
            return
        }
        guard state.canvas != on else { return }
        state.canvas = on
        if !on { state.closeDetail() }
        syncLayout()
    }

    func approvalFailed(_ task: TaskRecord) {
        guard resumingApproval?.task == task.id else { return }
        resumingApproval = nil
        window?.ignoresMouseEvents = false
    }

    nonisolated static func latchHolds(_ latch: (task: UUID, approval: UUID), task: TaskRecord?) -> Bool {
        CallLayout.approvalLatchHolds(task: latch.task, approval: latch.approval, listed: task)
    }

    func approvalDecided(_ task: TaskRecord, _ decision: CodexApprovalDecision) {
        guard decision != .decline, let window, window.isVisible, state.layout == .column else { return }
        guard let approval = task.pendingApproval?.id else { return }
        resumingApproval = (task.id, approval)
        window.ignoresMouseEvents = true
        if NSApp.isActive { NSApp.deactivate() }
    }

    private func userTookOver() {
        guard workRunning else { frame.hide(); return }
        onStopWork?()
        frame.hide()
        window?.ignoresMouseEvents = false
        model?.showCallNotice("멈췄어요. 이어서 말해 주세요.")
    }
}

extension CallWindowController {
    func openForAddresseeTrial(model: DarvisViewModel) async {
        self.model = model
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if judgeLuna == nil, let path = ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex", "\(home)/.local/bin/codex"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            let launch = CodexConversationServer.chatLaunch()
            judgeLuna = CallFrontDeskLuna(executable: URL(fileURLWithPath: path),
                                           logDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("darvis-try-addressee", isDirectory: true),
                                           environment: launch.environment, extraConfig: launch.extraConfig)
        }
        state.showsHeard = true
        openForMeasurement(model: model)
        if let luna = judgeLuna { await luna.warmUp() }
        gate = makeGate()
        let say: (String) -> Void = { [weak self] text in
            self?.heard(HandsFreeUtterance(text: text, approvalID: nil, startedAt: Date(), voiced: 1.2))
        }
        let script: [(Double, String?, String)] = [
            (0.5, nil, "여보 저녁 뭐 먹을까?"), (3, nil, "음 파스타 괜찮은데"), (3, nil, "근처 파스타집 찾아줘"),
            (4, "걸어서 8분 안에 두 곳 있어요. 오스테리아 도우 리뷰가 더 좋아요.", ""), (1, nil, "첫 번째 거 몇 시까지 해?"),
            (4, nil, "오 거기 가봤어 맛있어"), (3, nil, "볼륨 좀 줄여줘"), (8, nil, "아 근데 내일 회의가 몇 시였더라"),
            (4, nil, "그거 웃기지 않아?"),
            (6, nil, "테스트 키는 sk-proj-TESTONLYabcdefghijklmnopqrstuvwx 이거야"),
            (14, nil, "다른 테스트 키 sk-proj-TESTONLYzyxwvutsrqponmlkjihgfedc 확인")
        ]
        for (wait, reply, line) in script {
            try? await Task.sleep(for: .seconds(wait))
            if let reply { gate?.addReply(reply); gate?.darvisFinishedAt = Date() }
            if line.hasPrefix("테스트 키") { gate?.unsureTimeout = .seconds(30) }
            if line.hasPrefix("다른 테스트 키") { gate?.unsureTimeout = AddresseeGate.unsureTimeout }
            if !line.isEmpty { say(line) }
        }
        try? await Task.sleep(for: .seconds(7))
        let dump: (String) -> Void = { [weak self] title in
            print("== \(title)")
            for line in self?.gate?.lines ?? [] { print("   \(line.state) · \(line.text)") }
        }
        dump("after the scene")
        if let first = gate?.lines.first(where: { if case .ignored = $0.state { return true } else { return false } }) {
            state.onHeardSend?(first.id)
            try? await Task.sleep(for: .seconds(1))
            dump("after 보내기 on \"\(first.text)\"")
        }
    }
}
