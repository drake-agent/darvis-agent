import AppKit
import SwiftUI
import DarvisUI

@MainActor @Observable
final class NotchGooState {
    var visible = false
    var anchor = CGPoint.zero
    var blob = CGPoint.zero
    var reduceMotion = false
}

@MainActor
final class NotchGooOverlay {
    let state = NotchGooState()
    private var panels: [(id: CGDirectDisplayID, bounds: CGRect, panel: NSPanel)] = []
    private var settle: Task<Void, Never>?
    private var pendingCursor: CGPoint?
    private var moveFlush: Task<Void, Never>?
    private var movedAt = Date.distantPast
    static let moveInterval = 1.0 / 60

    var panelWindows: [NSPanel] { panels.map(\.panel) }

    func begin(anchor: CGPoint, sharing: NSWindow.SharingType, reduceMotion: Bool) {
        settle?.cancel(); settle = nil
        buildPanels(sharing: sharing)
        var instant = Transaction(); instant.disablesAnimations = true
        withTransaction(instant) {
            state.anchor = anchor
            state.blob = anchor
            state.reduceMotion = reduceMotion
            state.visible = true
        }
    }

    func move(cursor: CGPoint) {
        pendingCursor = cursor
        guard moveFlush == nil else { return }
        let wait = Self.moveInterval + movedAt.timeIntervalSinceNow
        guard wait > 0 else { flushMove(); return }
        moveFlush = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.moveFlush = nil
            self.flushMove()
        }
    }

    private func flushMove() {
        guard let cursor = pendingCursor, state.visible else { return }
        pendingCursor = nil
        movedAt = Date()
        var instant = Transaction(); instant.disablesAnimations = true
        withTransaction(instant) { state.blob = NotchGoo.blobCenter(anchor: state.anchor, cursor: cursor) }
    }

    func end(reduceMotion: Bool, settled: @escaping @MainActor () -> Void) {
        moveFlush?.cancel(); moveFlush = nil
        pendingCursor = nil
        withAnimation(NotchGoo.releaseAnimation(reduceMotion: reduceMotion)) { state.blob = state.anchor }
        let seconds = NotchGoo.settleSeconds(reduceMotion: reduceMotion)
        settle = Task { @MainActor [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled, let self else { return }
            self.state.visible = false
            self.panels.forEach { $0.panel.orderOut(nil) }
            self.settle = nil
            settled()
        }
    }

    private func buildPanels(sharing: NSWindow.SharingType) {
        let screens = NSScreen.screens.map { (id: BlueyOverlayController.displayID($0), frame: $0.frame) }
        guard screens.map(\.id) != panels.map(\.id) || zip(screens, panels).contains(where: { $0.frame != $1.panel.frame }) else {
            panels.forEach { $0.panel.sharingType = sharing; $0.panel.orderFrontRegardless() }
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
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.sharingType = sharing
            panel.title = "Darvis Goo"
            panel.contentView = NSHostingView(rootView: NotchGooPanelView(state: state, bounds: bounds))
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            return (screen.id, bounds, panel)
        }
    }

}

private struct NotchGooPanelView: View {
    let state: NotchGooState
    let bounds: CGRect
    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if state.visible {
                NotchGooView(anchor: CGPoint(x: state.anchor.x - bounds.minX, y: state.anchor.y - bounds.minY),
                             blob: CGPoint(x: state.blob.x - bounds.minX, y: state.blob.y - bounds.minY),
                             color: DarvisCharacterColor.body(colorHex), reduceMotion: state.reduceMotion)
            }
        }
        .frame(width: bounds.width, height: bounds.height)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
