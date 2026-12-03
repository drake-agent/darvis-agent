import AppKit
import Carbon
import SwiftUI
import DarvisUI

@MainActor
final class CallScreenFrame {
    private var panels: [NSPanel] = []
    private var escMonitor: Any?
    private var localEscMonitor: Any?
    private var mouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var shownAt = Date.distantPast
    private var pointerBaseline = CGPoint.zero
    var onUserTookOver: (() -> Void)?

    var isVisible: Bool { !panels.isEmpty }

    static let pointerEvents: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseDown,
                                                       .rightMouseDown, .scrollWheel]

    func show() {
        guard panels.isEmpty else { return }
        panels = NSScreen.screens.map { screen in
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.sharingType = .none
            let top = screen.frame.maxY - screen.visibleFrame.maxY
            panel.contentView = NSHostingView(rootView: CallScreenFrameView().padding(.top, top))
            panel.setFrame(screen.frame, display: true)
            panel.orderFrontRegardless()
            return panel
        }
        shownAt = Date()
        pointerBaseline = NSEvent.mouseLocation
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.pointerEvents) { [weak self] event in
            let physical = Self.isPhysical(event), moves = Self.isMove(event)
            MainActor.assumeIsolated { self?.pointerEvent(physical: physical, moves: moves) }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.pointerEvents) { [weak self] event in
            self?.pointerEvent(physical: Self.isPhysical(event), moves: Self.isMove(event))
            return event
        }
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == UInt16(kVK_Escape) else { return }
            MainActor.assumeIsolated { self?.onUserTookOver?() }
        }
        localEscMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == UInt16(kVK_Escape), self?.isVisible == true else { return event }
            self?.onUserTookOver?()
            return nil
        }
    }

    func hide() {
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        for monitor in [escMonitor, localEscMonitor, mouseMonitor, localMouseMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        escMonitor = nil; localEscMonitor = nil; mouseMonitor = nil; localMouseMonitor = nil
    }

    nonisolated static func isPhysical(_ event: NSEvent) -> Bool {
        guard let cgEvent = event.cgEvent else { return false }
        return !isOwnSource(pid: cgEvent.getIntegerValueField(.eventSourceUnixProcessID))
    }

    nonisolated static func isMove(_ event: NSEvent) -> Bool {
        [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged].contains(event.type)
    }

    private func pointerEvent(physical: Bool, moves: Bool) {
        let here = NSEvent.mouseLocation
        guard physical else { pointerBaseline = here; return }
        if moves {
            guard hypot(here.x - pointerBaseline.x, here.y - pointerBaseline.y) >= 6 else { return }
        }
        userMoved()
    }

    nonisolated static func isOwnSource(pid: Int64) -> Bool {
        pid == Int64(ProcessInfo.processInfo.processIdentifier)
    }

    private func userMoved() {
        guard Date().timeIntervalSince(shownAt) > 0.6 else { return }
        onUserTookOver?()
    }

    var panelWindows: [NSPanel] { panels }
}
