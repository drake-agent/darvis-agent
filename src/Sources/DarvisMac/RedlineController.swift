import AppKit
import AVFoundation
import Carbon
import ScreenCaptureKit
import Speech
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
final class RedlineController {
    static let shared = RedlineController()
    static let shortcutLabel = "⌃⌥L"

    enum Mode { case pen, cursor }

    let state = RedlineState()
    private weak var model: DarvisViewModel?
    private var computer: ComputerControl?
    private var base: URL?
    var pointingBase: URL? { base }

    private var session: Session?
    private var overlays: [RedlineOverlayPanel] = []
    private var toolbar: NSPanel?
    private var pill: NSPanel?
    private var column: NSPanel?
    private var callQueue = RedlineCallQueue()
    private var callColumn = RedlineCallColumn()
    private var fadeTimer: Timer?
    private(set) var ink: [(points: [CGPoint], endedAt: Date)] = []
    private var frozen: (frame: CGRect, image: CGImage, panel: NSPanel, id: CGWindowID)?
    private var freezeCapture = RedlineFreeze.Capture()
    private var desktops = RedlineFreeze.Desktops()
    private var spaceObserver: NSObjectProtocol?

    private struct Session {
        let id = UUID()
        let folder: PointingFolder
        let target: NSRunningApplication?
        let targetWindow: CGWindowID?
        let started: Date
        let listener: RedlineListener?
        var number = 0
        var saves: [Task<RedlineMark?, Never>] = []
        var limit: Task<Void, Never>?
    }

    var isActive: Bool { session != nil }
    var inCall: Bool { session?.listener == nil && session != nil }

    static var microphoneFree: Bool {
        MicrophoneArbiter.shared.claims.isDisjoint(with: Set(["talk", "text-grab", "realtime"]).union(MicrophoneArbiter.recordingOwners))
    }

    func configure(base: URL, model: DarvisViewModel, computer: ComputerControl) {
        self.base = base; self.model = model; self.computer = computer
        spaceObserver = spaceObserver ?? NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.spaceChanged() }
        }
    }

    func callPen() {
        if inCall { endCall(notice: nil); return }
        if isActive {
            state.notice = "통화 전 리드라인 진행 중 · 보내기나 취소 먼저"
            toolbar?.orderFrontRegardless()
            return
        }
        start()
    }

    func toggle() {
        if !isActive, CallWindowController.shared.toggleCanvasPenIfShown() { return }
        if inCall { endCall(notice: nil) } else if isActive { send() } else { start() }
    }

    func start() {
        guard session == nil, !state.isSending, let base, let model else { return }
        if CallWindowController.shared.isOpen { startInCall(base: base, model: model); return }
        guard !model.isListening, !model.isPreparingSpeech, !model.isFinishingSpeech else {
            model.showPointingNotice("말하는 중 · 리드라인 시작 불가"); return
        }
        guard !model.isRecordingThought, Self.microphoneFree else { model.showPointingNotice("녹음 중 · 리드라인 시작 불가"); return }
        if model.isSpeaking { model.stopSpeaking() }
        let front = NSWorkspace.shared.frontmostApplication
        let target = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        Task { [weak self] in
            guard await RedlineListener.permission() else {
                self?.model?.showPointingNotice("마이크·음성 인식 권한 없음 · 시스템 설정에서 허용"); return
            }
            self?.begin(base: base, target: target)
        }
    }

    private func begin(base: URL, target: NSRunningApplication?) {
        guard session == nil, let model else { return }
        guard !model.isListening, !model.isPreparingSpeech, !model.isFinishingSpeech, !model.isRecordingThought, Self.microphoneFree else {
            model.showPointingNotice("마이크 사용 중 · 리드라인 시작 불가"); return
        }
        let listener = RedlineListener()
        MicrophoneArbiter.shared.claim("redline")
        model.isRedlining = true
        do { try listener.start() } catch {
            MicrophoneArbiter.shared.release("redline")
            model.isRedlining = false
            model.showPointingNotice("마이크 열기 실패 · \(error.localizedDescription)")
            return
        }
        listener.onChange = { [weak self] transcript in self?.state.caption = transcript.caption() }
        state.inCall = false
        state.active = true
        let window = target.flatMap { Self.frontWindowID(of: $0.processIdentifier) }
        var session = Session(folder: PointingFolder(base: base), target: target, targetWindow: window, started: Date(), listener: listener)
        session.limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Redline.maximumSeconds))
            guard !Task.isCancelled else { return }
            self?.state.notice = "15분 지남 · 보내는 중"
            self?.send()
        }
        self.session = session
        state.reset(target: target?.localizedName)
        if !CGPreflightScreenCaptureAccess() { state.notice = "화면 기록 권한 없음 · 사진 없이 말만 보냄" }
        ink = []
        showOverlays()
        showToolbar()
        setMode(.pen)
    }

    func setMode(_ mode: Mode) {
        if mode == .cursor { cancelFreezeCapture(); unfreeze() }
        state.mode = mode
        overlays.forEach { $0.ignoresMouseEvents = mode == .cursor }
        if mode == .pen { overlays.forEach { $0.orderFrontRegardless() } }
    }

    func finishStroke(_ points: [CGPoint]) {
        guard var session, !points.isEmpty, !state.isSending else { return }
        let source = RedlineFreeze.source(mark: points, frozen: frozen?.frame)
        let still = frozen.flatMap { source == .live ? nil : (frame: $0.frame, image: $0.image, id: $0.id) }
        ink.append((points, still == nil ? Date() : .distantFuture))
        if still == nil { startFading() }
        guard session.number < Redline.maximumMarks else {
            state.notice = "사진 \(Redline.maximumMarks)장 넘음 · 표시만 남고 저장 안 됨"; return
        }
        guard CGPreflightScreenCaptureAccess() else { return }
        session.number += 1
        let number = session.number, folder = session.folder
        let words = session.listener?.transcript.wordCount ?? 0
        let sessionID = session.id
        let endedAt = Date()
        let seconds = Date().timeIntervalSince(session.started)
        let since = desktops.changes
        state.count = number
        session.saves.append(Task { [weak self] in
            @MainActor func samePlace() throws {
                guard self?.desktops.keeps(source, since: since, frozenOnScreen: still.map { Self.isOnScreen($0.id) }) == true else {
                    throw DesktopChanged()
                }
            }
            do {
                let bounds = Self.bounds(points)
                let center = CGPoint(x: bounds.midX, y: bounds.midY)
                let (screen, display, crop): (CGImage, CGRect, CGRect)
                if let still, source == .frozen {
                    (screen, display) = (still.image, still.frame)
                    crop = RedlineFreeze.crop(mark: points, frozen: still.frame, display: still.frame)
                } else if let still {
                    let joined = RedlineFreeze.displays(mark: points, frozen: still.frame, among: PointingController.displayBounds())
                    crop = RedlineFreeze.crossingCrop(mark: points, frozen: still.frame, displays: joined)
                    var tiles: [(image: CGImage, display: CGRect)] = []
                    for each in joined {
                        let (live, liveDisplay) = try await PointingController.captureDisplay(containing: CGPoint(x: each.midX, y: each.midY))
                        tiles.append((live, liveDisplay))
                    }
                    try samePlace()
                    screen = try await Task.detached { [tiles, crop] in
                        try RedlineImage.composite(live: RedlineImage.stitch(tiles, area: crop), display: crop, frozen: still.image, frame: still.frame)
                    }.value
                    display = crop
                } else {
                    let under = Self.windowFrame(at: center)
                    let (live, liveDisplay) = try await PointingController.captureDisplay(containing: center)
                    (screen, display) = (live, liveDisplay)
                    crop = RedlineFrame.crop(markBounds: bounds, window: under, display: liveDisplay)
                }
                let data = try await Task.detached {
                    try RedlineImage.render(screen: screen, display: display, crop: crop, mark: points, number: number)
                }.value
                try samePlace()
                let saved = try folder.save(data, number: number, kind: .stroke, seconds: seconds, rect: bounds)
                let mark = RedlineMark(number: number, wordIndex: words, path: saved.path)
                self?.callSaved(mark, at: endedAt, session: sessionID)
                return mark
            } catch is DesktopChanged {
                self?.state.notice = "사진 \(number) 저장 안 됨 · 데스크톱 바뀜"
                return nil
            } catch {
                if !(error is CancellationError) { self?.state.notice = "사진 \(number) 저장 실패" }
                return nil
            }
        })
        self.session = session
    }

    func send() {
        guard let session, let listener = session.listener, !state.isSending else { return }
        state.isSending = true
        session.limit?.cancel()
        Task { [weak self] in
            let transcript = await listener.stop()
            var marks: [RedlineMark] = []
            for save in session.saves {
                let mark: RedlineMark? = await withDeadline(.seconds(5), fallback: nil) { await save.value }
                if let mark { marks.append(mark) }
            }
            await self?.deliver(transcript: transcript, marks: marks, target: session.target, window: session.targetWindow)
        }
    }

    private func deliver(transcript: RedlineTranscript, marks: [RedlineMark], target: NSRunningApplication?, window: CGWindowID?) async {
        let english = ReplyLanguage.isEnglish(transcript.text)
        let message = RedlineTranscript.compose(transcript.text, marks: marks, english: english)
        end()
        guard !transcript.text.isEmpty || !marks.isEmpty else {
            model?.showPointingNotice("들린 말·표시 없음 · 안 보냄"); return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message, forType: .string)
        guard let target, !target.isTerminated, let computer else {
            model?.showPointingNotice("리드라인 클립보드에 복사됨 · ⌘V로 붙여 넣기"); return
        }
        target.activate()
        try? await Task.sleep(for: .milliseconds(400))
        guard let window, Self.frontWindowID(of: target.processIdentifier) == window else {
            model?.showPointingNotice("시작한 창이 앞에 없음 · 클립보드에 복사됨 · ⌘V로 붙여 넣기"); return
        }
        let front = DictationFrontApp(processID: target.processIdentifier, bundleID: target.bundleIdentifier)
        let pid = target.processIdentifier
        let stopMark = computer.stopMark
        let result = await computer.typeDictation(RedlineTranscript.singleLine(message), into: front, since: stopMark) {
            await MainActor.run {
                NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && Self.frontWindowID(of: pid) == window ? pid : nil
            }
        }
        let name = target.localizedName ?? "에이전트"
        guard result == .typed else {
            model?.showPointingNotice("\(name)에 넣기 실패 · 클립보드에 복사됨 · ⌘V로 붙여 넣기"); return
        }
        var attached = 0
        if Redline.pastesPictures(bundleID: target.bundleIdentifier), !marks.isEmpty {
            let paths = marks.sorted { $0.number < $1.number }.map(\.path)
            let pictures = PictureClipboard()
            attached = await computer.pasteItems(count: paths.count, since: stopMark, targetPID: pid, prepare: { index in
                await MainActor.run { pictures.put(atPath: paths[index]) }
            }, stillTarget: {
                await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && Self.frontWindowID(of: pid) == window }
            }, stillPrepared: {
                await MainActor.run { pictures.isCurrent }
            })
            if pictures.isCurrent { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(message, forType: .string) }
        }
        model?.showPointingNotice(attached > 0
            ? "\(name) 입력창에 넣음 (사진 \(marks.count)장 · 첨부 \(attached)장) · 확인 후 Enter"
            : "\(name) 입력창에 넣음 (사진 \(marks.count)장) · 확인 후 Enter")
    }

    func cancel() {
        guard let session else { return }
        if session.listener == nil { endCall(notice: nil); return }
        session.limit?.cancel()
        session.saves.forEach { $0.cancel() }
        session.listener?.cancel()
        session.folder.cancel()
        end()
        model?.showPointingNotice("리드라인 취소됨 · 사진 삭제됨")
    }

    private func end() {
        session = nil
        MicrophoneArbiter.shared.release("redline")
        model?.isRedlining = false
        fadeTimer?.invalidate(); fadeTimer = nil
        ink = []
        frozen?.panel.orderOut(nil); frozen = nil
        freezeCapture.cancel()
        state.frozen = false; state.isFreezing = false
        overlays.forEach { $0.orderOut(nil) }
        toolbar?.orderOut(nil)
        pill?.orderOut(nil)
        column?.orderOut(nil)
        callQueue = RedlineCallQueue()
        callColumn = RedlineCallColumn()
        state.column = []
        state.inCall = false
        state.active = false
        state.isSending = false
    }

    private func startInCall(base: URL, model: DarvisViewModel) {
        let call = CallWindowController.shared
        guard call.takesRedline else { model.showPointingNotice("실시간 음성 통화 · 리드라인 불가"); return }
        if let busy = call.redlineBlocker { model.showCallNotice(busy); return }
        var session = Session(folder: PointingFolder(base: base), target: nil, targetWindow: nil, started: Date(), listener: nil)
        session.limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Redline.maximumSeconds))
            guard !Task.isCancelled else { return }
            self?.endCall(notice: "리드라인 15분 지남")
        }
        self.session = session
        callQueue = RedlineCallQueue()
        callColumn = RedlineCallColumn()
        state.reset(target: nil)
        state.inCall = true
        state.active = true
        state.column = []
        if !CGPreflightScreenCaptureAccess() { state.notice = "화면 기록 권한 없음 · 사진 없이 말만 보냄" }
        ink = []
        call.forgetRedlineSend()
        call.hideForRedline(true)
        showOverlays()
        showCallPanels()
        setMode(.pen)
    }

    func endCall(notice: String?) {
        guard let session, session.listener == nil else { return }
        session.limit?.cancel()
        let unsent = callQueue.waiting.count
        end()
        CallWindowController.shared.hideForRedline(false)
        let base = notice ?? "리드라인 끝"
        model?.showCallNotice(unsent > 0 ? "\(base) · 사진 \(unsent)장 안 보냄" : base)
    }

    func callEnded() {
        guard let session, session.listener == nil else { return }
        session.limit?.cancel()
        end()
    }

    private func callSaved(_ mark: RedlineMark, at: Date, session id: UUID) {
        guard let session, session.id == id, session.listener == nil else { return }
        callQueue.add(mark, at: at)
        state.waiting = callQueue.waiting.count
    }

    func takeCallPictures(upTo end: Date) -> [RedlineMark] {
        guard inCall else { return [] }
        defer { state.waiting = callQueue.waiting.count }
        return callQueue.take(upTo: end)
    }

    func putBackCallPictures(_ marks: [RedlineMark]) {
        guard inCall, !marks.isEmpty else { return }
        callQueue.putBack(marks)
        state.waiting = callQueue.waiting.count
    }

    @discardableResult
    func noteCallLine(_ words: String, outcome: RedlineCallLine.Outcome) -> UUID? {
        guard inCall else { return nil }
        let id = callColumn.add(words, outcome: outcome)
        state.column = callColumn.lines
        return id
    }

    func updateCallLine(_ id: UUID, outcome: RedlineCallLine.Outcome) {
        guard inCall else { return }
        callColumn.update(id, outcome: outcome)
        state.column = callColumn.lines
    }

    func showCallCard(_ line: String?) {
        guard inCall, state.card != line else { return }
        state.card = line
    }

    private func showCallPanels() {
        let screen = CallWindowController.shared.notchScreen() ?? NSScreen.main ?? NSScreen.screens[0]
        let reading = NotchScreenReading(NotchScreenInputs(screen: screen))
        let notch = reading.hardwareWidth > 0 && reading.safeTop > 0 ? CGSize(width: reading.hardwareWidth, height: reading.safeTop) : nil
        state.notch = notch
        let pill = self.pill ?? Self.panel(title: "Darvis 리드라인", clicks: true,
                                           view: RedlinePillView(state: state, controller: self))
        pill.setFrame(RedlineCallLayout.pillFrame(screen: screen.frame, visible: screen.visibleFrame, notch: notch), display: true)
        pill.orderFrontRegardless()
        self.pill = pill
        let column = self.column ?? Self.panel(title: "Darvis 리드라인 기록", clicks: false, view: RedlineColumnView(state: state))
        column.setFrame(RedlineCallLayout.columnFrame(visible: screen.visibleFrame), display: true)
        column.orderFrontRegardless()
        self.column = column
    }

    private static func panel(title: String, clicks: Bool, view: some View) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = !clicks
        panel.title = title
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = NSHostingView(rootView: view)
        return panel
    }

    func toggleFreeze() {
        guard let session, !inCall, !state.isSending, !state.isFreezing else { return }
        if frozen != nil { unfreeze(); return }
        guard CGPreflightScreenCaptureAccess() else { state.notice = "화면 기록 권한 없음 · 창 정지 불가"; return }
        guard let window = Self.freezeTarget() else { state.notice = "정지할 창 없음"; return }
        let ticket = freezeCapture.start()
        state.isFreezing = true
        let id = session.id
        Task { [weak self] in
            #if DEBUG
            if let delay = ProcessInfo.processInfo.environment["DARVIS_REDLINE_FREEZE_DELAY"].flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(delay))
            }
            #endif
            do {
                let image = try await Self.captureWindow(window)
                guard let self, self.freezeCapture.finish(ticket) else { return }
                self.state.isFreezing = false
                self.hold(image, window: window, session: id)
            } catch {
                guard let self, self.freezeCapture.finish(ticket) else { return }
                self.state.isFreezing = false
                if self.session?.id == id { self.state.notice = "창 정지 실패" }
            }
        }
    }

    private func hold(_ image: CGImage, window: RedlineFreeze.Window, session id: UUID) {
        guard session?.id == id, frozen == nil, !state.isSending else { return }
        guard Self.isOnScreen(window.id) else { return }
        let frame = window.frame
        let panel = NSPanel(contentRect: Self.cocoaFrame(frame), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = true
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.title = "Darvis 리드라인 정지 화면"
        let view = NSImageView(image: NSImage(cgImage: image, size: frame.size))
        view.imageScaling = .scaleAxesIndependently
        view.wantsLayer = true
        view.layer?.borderColor = NSColor(srgbRed: DarvisTheme.redlineRGB.red, green: DarvisTheme.redlineRGB.green,
                                          blue: DarvisTheme.redlineRGB.blue, alpha: 1).cgColor
        view.layer?.borderWidth = 2  // design-ok:
        panel.contentView = view
        panel.orderFrontRegardless()
        frozen = (frame, image, panel, window.id)
        state.frozen = true
        setMode(.pen)
    }

    func unfreeze() {
        guard let held = frozen else { return }
        held.panel.orderOut(nil)
        frozen = nil
        state.frozen = false
        let now = Date()
        ink = ink.map { ($0.points, $0.endedAt == .distantFuture ? now : $0.endedAt) }
        startFading()
    }

    private func cancelFreezeCapture() {
        freezeCapture.cancel()
        state.isFreezing = false
    }

    private func spaceChanged() {
        desktops.changed()
        guard session != nil, freezeCapture.isPending || frozen != nil else { return }
        cancelFreezeCapture()
        unfreeze()
        state.notice = "데스크톱 바뀜 · 창 정지 풀림"
    }

    private struct DesktopChanged: Error {}

    private static func isOnScreen(_ id: CGWindowID) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let info = list.first(where: { ($0[kCGWindowNumber as String] as? CGWindowID) == id }) else { return false }
        return (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
    }

    private static func freezeTarget() -> RedlineFreeze.Window? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let windows = list.compactMap { info -> RedlineFreeze.Window? in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int, let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return RedlineFreeze.Window(id: id, pid: pid, layer: layer, frame: frame)
        }
        return RedlineFreeze.target(windows, own: ProcessInfo.processInfo.processIdentifier)
    }

    private static func captureWindow(_ window: RedlineFreeze.Window) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let found = content.windows.first(where: { $0.windowID == window.id }) else { throw DarvisError.transport("창 찾기 실패") }
        let scale = await MainActor.run { () -> CGFloat in
            let cocoa = cocoaFrame(window.frame)
            return NSScreen.screens.first { $0.frame.intersects(cocoa) }?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * scale)
        configuration.height = Int(window.frame.height * scale)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: found),
                                                          configuration: configuration)
    }

    private static func cocoaFrame(_ frame: CGRect) -> NSRect {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return NSRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
    }

    private func startFading() {
        guard fadeTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.fadeTick() } }
        RunLoop.main.add(timer, forMode: .common)
        fadeTimer = timer
    }

    private func fadeTick() {
        let life = Redline.holdSeconds + Redline.fadeSeconds
        ink.removeAll { Date().timeIntervalSince($0.endedAt) > life }
        overlays.forEach { $0.canvas.needsDisplay = true }
        if ink.isEmpty { fadeTimer?.invalidate(); fadeTimer = nil }
    }

    static func opacity(endedAt: Date, now: Date = Date()) -> Double {
        let age = now.timeIntervalSince(endedAt)
        guard age > Redline.holdSeconds else { return 1 }
        return max(0, 1 - (age - Redline.holdSeconds) / Redline.fadeSeconds)
    }

    private func showOverlays() {
        overlays.forEach { $0.orderOut(nil) }
        overlays = NSScreen.screens.map { screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            let panel = RedlineOverlayPanel(frame: screen.frame, origin: CGDisplayBounds(id).origin, owner: self)
            panel.orderFrontRegardless()
            return panel
        }
    }

    private func showToolbar() {
        let panel = toolbar ?? {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 110),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.title = "Darvis 리드라인"
            panel.contentView = NSHostingView(rootView: RedlineToolbarView(state: state, controller: self))
            toolbar = panel
            return panel
        }()
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.minY + 16))
        panel.orderFrontRegardless()
    }

    static func bounds(_ points: [CGPoint]) -> CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .null }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    static func frontWindowID(of pid: pid_t) -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        return list.first { ($0[kCGWindowLayer as String] as? Int) == 0 && ($0[kCGWindowOwnerPID as String] as? pid_t) == pid }
            .flatMap { $0[kCGWindowNumber as String] as? CGWindowID }
    }

    static func windowFrame(at point: CGPoint) -> CGRect? {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for window in list {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  (window[kCGWindowOwnerPID as String] as? Int32) != own,
                  let dictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: dictionary), frame.contains(point) else { continue }
            return frame
        }
        return nil
    }
}

@MainActor @Observable
final class RedlineState {
    var mode: RedlineController.Mode = .pen
    var count = 0
    var caption = ""
    var notice: String?
    var target: String?
    var isSending = false
    var frozen = false
    var isFreezing = false
    var inCall = false
    var active = false
    var column: [RedlineCallLine] = []
    var waiting = 0
    var notch: CGSize?
    var card: String?

    func reset(target: String?) {
        mode = .pen; count = 0; caption = ""; notice = nil; self.target = target; isSending = false; waiting = 0; card = nil
        frozen = false; isFreezing = false
    }
}

@MainActor
final class RedlineOverlayPanel: NSPanel {
    let canvas: RedlineCanvasView

    init(frame: NSRect, origin: CGPoint, owner: RedlineController) {
        canvas = RedlineCanvasView(origin: origin, owner: owner)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        title = "Darvis 리드라인 펜"
        contentView = canvas
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class RedlineCanvasView: NSView {
    let origin: CGPoint
    private weak var owner: RedlineController?
    private var current: [CGPoint] = []

    init(origin: CGPoint, owner: RedlineController) {
        self.origin = origin
        self.owner = owner
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    private func global(_ event: NSEvent) -> CGPoint {
        let local = convert(event.locationInWindow, from: nil)
        return CGPoint(x: origin.x + local.x, y: origin.y + local.y)
    }

    override func mouseDown(with event: NSEvent) { current = [global(event)]; needsDisplay = true }
    override func mouseDragged(with event: NSEvent) { current.append(global(event)); needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        current.append(global(event))
        let points = Redline.isDot(current) ? [current[0]] : current
        current = []
        owner?.finishStroke(points)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let owner else { return }
        let now = Date()
        for stroke in owner.ink { draw(stroke.points, opacity: RedlineController.opacity(endedAt: stroke.endedAt, now: now)) }
        draw(current, opacity: 1)
    }

    private func draw(_ points: [CGPoint], opacity: Double) {
        guard opacity > 0, !points.isEmpty else { return }
        let local = points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
        let path = NSBezierPath()
        if local.count == 1 {
            path.appendOval(in: NSRect(x: local[0].x - 14, y: local[0].y - 14, width: 28, height: 28))
        } else {
            path.move(to: local[0])
            local.dropFirst().forEach { path.line(to: $0) }
        }
        path.lineCapStyle = .round; path.lineJoinStyle = .round
        NSColor.white.withAlphaComponent(0.85 * opacity).setStroke()
        path.lineWidth = 5; path.stroke()
        NSColor(srgbRed: DarvisTheme.redlineRGB.red, green: DarvisTheme.redlineRGB.green, blue: DarvisTheme.redlineRGB.blue, alpha: opacity).setStroke()
        path.lineWidth = 3; path.stroke()
    }
}

struct RedlineToolbarView: View {
    var state: RedlineState
    let controller: RedlineController

    var body: some View {
        VStack(spacing: DarvisSpace.compact.value) {
            Spacer(minLength: 0)
            if let line = state.notice ?? (state.caption.isEmpty ? nil : state.caption) {
                Text(verbatim: line)
                    .font(.body).foregroundStyle(.white).lineLimit(1)
                    .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight)
                    .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
                    .accessibilityLabel(state.notice == nil ? "들린 말: \(line)" : line)
            }
            HStack(spacing: DarvisSpace.tight.value) {
                tool("cursorarrow", label: "커서 · 앱 누르기", mode: .cursor)
                tool("pencil.tip", label: "펜 · 표시하기", mode: .pen)
                Button { controller.toggleFreeze() } label: {
                    Image(systemName: state.frozen ? "pause.rectangle.fill" : "pause.rectangle").font(.system(size: 15, weight: .medium))  // design-ok:
                        .foregroundStyle(.white).frame(width: 32, height: 28)
                        .background(state.frozen ? DarvisTheme.redline : .clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))  // design-ok:
                }
                .buttonStyle(.plain).disabled(state.isSending || state.isFreezing)
                .help(state.frozen ? "창 정지 풀기" : "창 정지 · 앞 창을 멈추고 표시 남기기")
                .accessibilityLabel(state.frozen ? "창 정지 풀기" : "창 정지")
                .accessibilityAddTraits(state.frozen ? .isSelected : [])
                Divider().frame(height: 20).overlay(Color.white.opacity(0.25))
                HStack(spacing: DarvisSpace.tight.value) {
                    Image(systemName: "photo.on.rectangle")
                    Text(verbatim: "\(state.count)").monospacedDigit()
                }
                .foregroundStyle(.white).darvisPadding(.horizontal, .compact)
                .accessibilityElement(children: .ignore).accessibilityLabel("사진 \(state.count)장")
                Image(systemName: "waveform").foregroundStyle(DarvisTheme.redlineSoft)
                    .accessibilityLabel("듣는 중")
                Divider().frame(height: 20).overlay(Color.white.opacity(0.25))
                Button { controller.cancel() } label: { Text("취소").foregroundStyle(.white.opacity(0.8)).darvisPadding(.horizontal, .compact) }
                    .buttonStyle(.plain).disabled(state.isSending)
                Button { controller.send() } label: {
                    HStack(spacing: DarvisSpace.tight.value) {
                        if state.isSending { ProgressView().controlSize(.small) } else { Image(systemName: "paperplane.fill") }
                        Text(state.target.map { "\($0)에 보내기" } ?? "복사하기")
                    }
                    .foregroundStyle(.white).darvisPadding(.horizontal, .compact).padding(.vertical, 5)  // design-ok:
                    .background(DarvisTheme.redline, in: Capsule())
                }
                .buttonStyle(.plain).disabled(state.isSending)
                .help("\(RedlineController.shortcutLabel)로도 보내기")
            }
            .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
            .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func tool(_ symbol: String, label: String, mode: RedlineController.Mode) -> some View {
        Button { controller.setMode(mode) } label: {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))  // design-ok:
                .foregroundStyle(.white).frame(width: 32, height: 28)
                .background(state.mode == mode ? DarvisTheme.redline : .clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))  // design-ok:
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(state.mode == mode ? .isSelected : [])
    }
}

@MainActor
final class RedlineHotKey {
    static let shared = RedlineHotKey()
    static let keyCode = UInt32(kVK_ANSI_L)
    static let modifiers = UInt32(controlKey | optionKey)
    private var hotKey: EventHotKeyRef?
    private(set) var registered = false

    func install() -> Bool {
        guard hotKey == nil else { return true }
        guard HotKeyRegistry.installHandler() else { return false }
        HotKeyRegistry.route(.redline) { RedlineController.shared.toggle() }
        registered = HotKeyRegistry.register(.redline, keyCode: Self.keyCode, modifiers: Self.modifiers, &hotKey) == noErr
        if !registered { hotKey = nil; HotKeyRegistry.unroute(.redline) }
        return registered
    }
}

@MainActor
final class PictureClipboard {
    private var written: Int?
    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    func put(atPath path: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty else { return false }
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        if let tiff = NSImage(data: data)?.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        item.setString("", forType: Self.concealed)
        item.setString("", forType: Self.transient)
        let board = NSPasteboard.general
        let count = board.clearContents()
        guard board.writeObjects([item]) else { written = nil; return false }
        written = count
        return true
    }

    var isCurrent: Bool { written != nil && written == NSPasteboard.general.changeCount }
}
