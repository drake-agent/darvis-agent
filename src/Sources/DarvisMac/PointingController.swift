import AppKit
import SwiftUI
import ScreenCaptureKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
final class PointingController: PointingSession {
    static let noPermission = "화면 기록 권한 없음 · 가리킨 곳 빠짐"
    static let tooMany = "가리킨 곳은 5곳까지 · 나머지는 빼고 보냄"
    static let notSaved = "가리킨 곳 저장 실패 · 빠짐"

    private weak var model: DarvisViewModel?
    private let folder: PointingFolder
    private let ink: InkOverlay
    private let onPicture: () -> Void
    private let started = Date()
    private var detector = StrokeDetector()
    private var timer: Timer?
    private var releasedAt: Date?
    private var releasePoint: CGPoint?
    private var overDarvis = false
    private var number = 0
    private var drew = false
    private var notice: String?
    private var saves: [Task<PointingAttachment?, Never>] = []
    private var releaseShot: Task<(CGImage, CGRect)?, Never>?
    private var prLine: Task<PRLineNote.Resolution?, Never>?
    private let allowed = CGPreflightScreenCaptureAccess()

    init(model: DarvisViewModel, base: URL, ink: InkOverlay, onPicture: @escaping () -> Void = {}) {
        self.model = model
        self.folder = PointingFolder(base: base)
        self.ink = ink
        self.onPicture = onPicture
        ink.begin()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        Task { await OpenOCRServer.shared.warm() }
    }

    static func global(_ location: NSPoint) -> CGPoint {
        CGPoint(x: location.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - location.y)
    }

    private var now: TimeInterval { Date().timeIntervalSince(started) }

    private func sample() {
        let point = Self.global(NSEvent.mouseLocation)
        let event = detector.add(point, at: now)
        ink.update(path: detector.path)
        if let event { handle(event) }
    }

    private func handle(_ event: StrokeDetector.Event) {
        switch event {
        case .ignored:
            ink.endStroke(kept: false)
            model?.showPointingNotice(Self.tooMany)
        case .stroke(let stroke):
            drew = true
            ink.endStroke(kept: true)
            guard allowed else { notice = Self.noPermission; return }
            number += 1
            let number = self.number, folder = self.folder
            saves.append(Task { [weak self] in
                do {
                    let (screen, display) = try await Self.captureDisplay(containing: CGPoint(x: stroke.bounds.midX, y: stroke.bounds.midY))
                    let crop = PointingGeometry.crop(around: stroke.bounds, in: display)
                    let data = try await Task.detached {
                        try PointingImage.render(screen: screen, display: display, crop: crop, stroke: stroke.points, number: number)
                    }.value
                    let attachment = try folder.save(data, number: number, kind: .stroke, seconds: stroke.endTime, rect: stroke.bounds)
                    self?.model?.addPointingThumbnail(attachment)
                    self?.onPicture()
                    var read = attachment
                    read.text = await Self.pointedText(screen: screen, display: display, region: stroke.bounds.insetBy(dx: -10, dy: -10), seconds: 2.5)
                    return read
                } catch { return nil }
            })
        }
    }

    func release() {
        guard releasedAt == nil else { return }
        timer?.invalidate(); timer = nil
        releasedAt = Date()
        if let event = detector.release(at: now) { handle(event) }
        ink.finish()
        let location = NSEvent.mouseLocation
        releasePoint = Self.global(location)
        overDarvis = NSApp.windows.contains { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(location) }
        if !overDarvis, let point = releasePoint {
            prLine = Task { await PRLineLocate.current(at: point, run: { command, timeout in await ChildProcess.executeLocal(command, timeout: timeout) }) }
        }
        if !drew, allowed, !overDarvis, let point = releasePoint {
            releaseShot = Task { try? await Self.captureDisplay(containing: point) }
        }
    }

    func finish(transcript: String) async -> PointingOutcome {
        release()
        let duration = (releasedAt ?? Date()).timeIntervalSince(started)
        var attachments: [PointingAttachment] = []
        for save in saves {
            if let attachment = await Self.within(seconds: 5, save) ?? nil { attachments.append(attachment) }
        }
        attachments.sort { $0.number < $1.number }
        if PointingMarkers.needsPointerCrop(picturesSaved: attachments.count, drewStroke: drew, cursorOverDarvis: overDarvis), let point = releasePoint,
           let pending = releaseShot, let shot = await Self.within(seconds: 3, pending) ?? nil {
            let (screen, display) = shot
            let box = CGRect(origin: point, size: .zero)
            let crop = PointingGeometry.crop(around: box, in: display)
            if let data = try? PointingImage.render(screen: screen, display: display, crop: crop, stroke: [], number: 1, cursor: point) {
                do {
                    var attachment = try folder.save(data, number: 1, kind: .pointer, seconds: nil, rect: box)
                    if OpenOCRServer.listening() {
                        attachment.text = await Self.pointedText(screen: screen, display: display,
                                                                 region: CGRect(x: point.x - 180, y: point.y - 45, width: 360, height: 90), seconds: 1.5)
                    }
                    attachments = [attachment]
                } catch { notice = Self.notSaved }
            }
        }
        releaseShot = nil
        let text = PointingMarkers.insert(into: transcript, attachments: attachments, duration: duration,
                                          english: ReplyLanguage.isEnglish(transcript))
        var line: PRLineNote.Resolution?
        if let pending = prLine { line = await Self.within(seconds: 8, pending) ?? nil }
        prLine = nil
        return PointingOutcome(text: text, attachments: attachments, notice: notice, prLine: line)
    }

    func cancel() {
        timer?.invalidate(); timer = nil
        ink.finish()
        saves.forEach { $0.cancel() }
        releaseShot?.cancel()
        prLine?.cancel()
        folder.cancel()
    }

    private static func pointedText(screen: CGImage, display: CGRect, region: CGRect, seconds: Double) async -> String? {
        let scale = CGFloat(screen.width) / max(display.width, 1)
        let local = region.intersection(display).offsetBy(dx: -display.minX, dy: -display.minY)
        let pixels = CGRect(x: local.minX * scale, y: local.minY * scale, width: local.width * scale, height: local.height * scale).integral
        guard local.width >= 8, local.height >= 8, let crop = screen.cropping(to: pixels) else { return nil }
        let reading = Task { await TextGrabReader.read(crop, wait: max(0.2, seconds - 1)) }
        guard let result = await within(seconds: seconds, reading) ?? nil else { return nil }
        return String(result.text.prefix(4000))
    }

    private static func within<T: Sendable>(seconds: Double, _ task: Task<T, Never>) async -> T? {
        await withDeadline(.seconds(seconds), fallback: nil) { await task.value }
    }

    static func displayBounds() -> [CGRect] {
        NSScreen.screens.compactMap { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayBounds($0.uint32Value) } }
    }

    static func captureDisplay(containing point: CGPoint) async throws -> (CGImage, CGRect) {
        let (displayID, bounds, scale) = await MainActor.run { () -> (CGDirectDisplayID, CGRect, CGFloat) in
            let cocoa = NSPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
            let screen = NSScreen.screens.first { NSMouseInRect(cocoa, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            return (id, CGDisplayBounds(id), screen.backingScaleFactor)
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw DarvisError.transport("화면을 찾지 못했어요.")
        }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(bounds.width * scale)
        configuration.height = Int(bounds.height * scale)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingApplications: own, exceptingWindows: []), configuration: configuration)
        return (image, bounds)
    }
}

@MainActor
final class InkOverlay {
    let state = InkState()
    private var panels: [(id: CGDirectDisplayID, panel: NSPanel)] = []
    private let forceReduceMotion: Bool
    var reduceMotion: Bool { forceReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init(forceReduceMotion: Bool = false) { self.forceReduceMotion = forceReduceMotion }

    func begin() {
        state.reset()
        state.reduceMotion = reduceMotion
        buildPanels()
    }

    func update(path: [CGPoint]) {
        guard path.count != state.current.count || path.last != state.current.last else { return }
        state.current = path
    }

    func endStroke(kept: Bool) {
        if kept, state.current.count > 1 { state.ended.append(.init(points: state.current, endedAt: Date())) }
        state.current = []
    }

    func finish() {
        if !state.reduceMotion, state.current.count > 1 { state.ended.append(.init(points: state.current, endedAt: Date())) }
        state.current = []
        if state.reduceMotion { state.ended = [] }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, self.state.current.isEmpty else { return }
            self.state.ended = []
            self.panels.forEach { $0.panel.orderOut(nil) }
        }
    }

    private func buildPanels() {
        let screens = NSScreen.screens.map { screen in
            ((screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID(), screen.frame)
        }
        if screens.map(\.0) == panels.map(\.id), zip(screens, panels).allSatisfy({ $0.1 == $1.panel.frame }) {
            panels.forEach { $0.panel.orderFrontRegardless() }
            return
        }
        panels.forEach { $0.panel.orderOut(nil) }
        panels = screens.map { id, frame in
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.title = "Darvis 가리키기"
            panel.contentView = NSHostingView(rootView: InkTrailView(state: state, origin: CGDisplayBounds(id).origin))
            panel.setFrame(frame, display: false)
            panel.orderFrontRegardless()
            return (id, panel)
        }
    }
}

@MainActor @Observable
final class InkState {
    struct Stroke: Identifiable { let id = UUID(); let points: [CGPoint]; let endedAt: Date }
    var current: [CGPoint] = []
    var ended: [Stroke] = []
    var reduceMotion = false
    func reset() { current = []; ended = [] }
}

struct InkTrailView: View {
    static let core = PointingInk.core
    static let halo = Color(.sRGB, red: 0.027, green: 0.031, blue: 0.059).opacity(0.6) // design-ok:
    static let fade: TimeInterval = 0.6
    var state: InkState
    var origin: CGPoint

    var body: some View {
        TimelineView(.animation(paused: state.ended.isEmpty || state.reduceMotion)) { timeline in
            Canvas { context, _ in
                for stroke in state.ended {
                    let age = timeline.date.timeIntervalSince(stroke.endedAt)
                    let opacity = state.reduceMotion ? 1 : max(0, 1 - age / Self.fade)
                    if opacity > 0 { draw(stroke.points, opacity: opacity, in: &context) }
                }
                draw(state.current, opacity: 1, in: &context)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(_ points: [CGPoint], opacity: Double, in context: inout GraphicsContext) {
        guard points.count > 1 else { return }
        var path = Path()
        path.addLines(points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) })
        context.stroke(path, with: .color(Self.halo.opacity(opacity)), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
        context.stroke(path, with: .color(Self.core.opacity(opacity)), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
    }
}

enum PointingInk {
    static let core = Color(.sRGB, red: 0.55, green: 0.78, blue: 1.0) // design-ok:
}
