import AppKit
import SwiftUI
import DarvisHost
import DarvisUI

@MainActor
final class BlueyOverlayController: ComputerPresenter {
    static let diameter = BlueyLook.diameter
    static let idleSeconds: TimeInterval = 12
    static let captionHold: TimeInterval = 2

    let state = BlueyOverlayState()
    private var panels: [(id: CGDirectDisplayID, bounds: CGRect, panel: NSPanel)] = []
    private var idle: Task<Void, Never>?
    private var captionWatch: Task<Void, Never>?
    private var readingLines: [ScreenTextLine] = []
    private var readingIndex = 0
    private var readingSteps: Task<Void, Never>?
    static let secondsPerCharacter = 0.13
    private let forceReduceMotion: Bool
    private let isSpeaking: @MainActor () -> Bool

    init(forceReduceMotion: Bool = false, isSpeaking: @escaping @MainActor () -> Bool = { false }) {
        self.forceReduceMotion = forceReduceMotion
        self.isSpeaking = isSpeaking
    }

    var reduceMotion: Bool { forceReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var panelWindows: [NSPanel] { panels.map(\.panel) }

    func appear() {
        buildPanels()
        if !state.visible {
            let bounds = Self.pointerDisplayBounds()
            state.target = nil
            state.center = CGPoint(x: bounds.midX, y: bounds.minY + NSStatusBar.system.thickness + Self.diameter * 0.8)
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { state.visible = true }
        }
        touch()
    }

    func fly(to point: CGPoint, label: String?) async {
        appear()
        let bounds = panels.first(where: { $0.bounds.contains(point) })?.bounds ?? Self.pointerDisplayBounds()
        let center = Self.restingCenter(beside: point, in: bounds)
        state.target = point
        state.label = label
        state.movedAt = Date()
        withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.78)) { state.center = center }
        touch()
        try? await Task.sleep(for: reduceMotion ? .milliseconds(30) : .milliseconds(380))
    }

    func focus(region: CGRect, lines: [ScreenTextLine]) async {
        appear()
        readingSteps?.cancel()
        readingLines = lines
        readingIndex = 0
        state.focusAt = Date()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { state.focus = region }
        if let first = lines.first { moveBeside(first, duration: 0.6) }
        touch()
        try? await Task.sleep(for: reduceMotion ? .milliseconds(30) : .milliseconds(450))
    }

    private func moveBeside(_ line: ScreenTextLine, duration: Double) {
        let bounds = panels.first(where: { $0.bounds.intersects(line.rect) })?.bounds ?? Self.pointerDisplayBounds()
        let reach = Self.diameter / 2 * BlueyLook.pointStretch + 4
        let left = CGPoint(x: line.rect.minX - 2, y: line.rect.midY)
        let fits = left.x - reach - Self.diameter * 0.6 >= bounds.minX
        let target = fits ? left : CGPoint(x: line.rect.maxX + 2, y: line.rect.midY)
        state.target = target
        state.movedAt = Date()
        state.readingLine = line.rect
        state.readingAt = Date()
        state.readingDuration = duration
        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82)) {
            state.center = CGPoint(x: target.x + (fits ? -reach : reach), y: target.y)
        }
    }

    private static func normal(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private func follow(_ sentence: String) {
        guard !readingLines.isEmpty else { return }
        let spoken = Self.normal(sentence)
        guard !spoken.isEmpty else { return }
        let key = String(spoken.prefix(6))
        let start = readingLines.indices.dropFirst(readingIndex).first { index in
            let line = Self.normal(readingLines[index].text)
            return line.contains(key) || (!line.isEmpty && key.hasPrefix(String(line.prefix(key.count))))
        } ?? readingIndex
        var covered: [(ScreenTextLine, Double)] = []
        var remaining = spoken.count
        var index = start
        while index < readingLines.count, remaining > 0 {
            let count = max(1, Self.normal(readingLines[index].text).count)
            covered.append((readingLines[index], Double(min(count, remaining)) * Self.secondsPerCharacter))
            remaining -= count
            index += 1
        }
        readingIndex = max(start, index - 1)
        readingSteps?.cancel()
        readingSteps = Task { [weak self] in
            for (line, seconds) in covered {
                guard !Task.isCancelled, let self else { return }
                self.moveBeside(line, duration: seconds)
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    private func unfocus() {
        readingSteps?.cancel(); readingSteps = nil
        readingLines = []
        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.3)) {
            state.focus = nil
            state.readingLine = nil
        }
    }

    func hide() {
        unfocus()
        idle?.cancel(); idle = nil
        captionWatch?.cancel(); captionWatch = nil
        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.25)) {
            state.visible = false
            state.captionVisible = false
        }
        state.speaking = false
    }

    func showCaption(_ text: String) {
        guard state.visible else { return }
        state.caption = text
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { state.captionVisible = true }
        state.speaking = true
        follow(text)
        touch()
        captionWatch?.cancel()
        captionWatch = Task { [weak self] in
            var quietSince: Date?
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                if self.isSpeaking() { quietSince = nil; self.touch(); continue }
                self.state.speaking = false
                let since = quietSince ?? Date()
                quietSince = since
                if Date().timeIntervalSince(since) >= Self.captionHold {
                    withAnimation(self.reduceMotion ? nil : .easeIn(duration: 0.3)) { self.state.captionVisible = false }
                    self.unfocus()
                    return
                }
            }
        }
    }

    private func touch() {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.idleSeconds))
            guard !Task.isCancelled, let self, !self.isSpeaking() else { return }
            self.hide()
        }
    }

    static func restingCenter(beside point: CGPoint, in bounds: CGRect) -> CGPoint { BlueyLook.restingCenter(beside: point, in: bounds) }

    static func pointerDisplayBounds() -> CGRect {
        let location = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(location, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        return CGDisplayBounds(displayID(screen))
    }

    static func displayID(_ screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    private func buildPanels() {
        let screens = NSScreen.screens.map { (id: Self.displayID($0), frame: $0.frame) }
        guard screens.map(\.id) != panels.map(\.id) || zip(screens, panels).contains(where: { $0.frame != $1.panel.frame }) else {
            panels.forEach { $0.panel.orderFrontRegardless() }
            return
        }
        panels.forEach { $0.panel.orderOut(nil) }
        panels = screens.map { screen in
            let bounds = CGDisplayBounds(screen.id)
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.title = "Darvis Bluey"
            let view = BlueyOverlayView(state: state, bounds: bounds, reduceMotion: forceReduceMotion)
            panel.contentView = NSHostingView(rootView: view)
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            return (screen.id, bounds, panel)
        }
    }
}
