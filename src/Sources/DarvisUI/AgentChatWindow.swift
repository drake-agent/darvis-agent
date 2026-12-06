#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import DarvisCore

@MainActor
public final class AgentChatWindowController {
    public static let willShow = Notification.Name("DarvisAgentChatWillShow")
    public let model: DarvisViewModel
    public let room = AgentRoomStore()
    public let canvas = WorkCanvasState()
    public var pages: @MainActor () -> [LivePage] = { [] }
    public private(set) var window: NSWindow?
    private var host: NSHostingView<AgentChatScreen>?

    public init(model: DarvisViewModel) {
        self.model = model
    }

    public var isOpen: Bool { window?.isVisible ?? false }
    private var parentShown: NSKeyValueObservation?

    package static func centeredFrame(size: CGSize, in visible: CGRect) -> CGRect {
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        let origin = CGPoint(x: (visible.midX - width / 2).rounded(), y: (visible.midY - height / 2).rounded())
        return clampedFrame(CGRect(origin: origin, size: CGSize(width: width, height: height)), in: visible)
    }

    package static func clampedFrame(_ frame: CGRect, in visible: CGRect) -> CGRect {
        let width = min(frame.width, visible.width)
        let height = min(frame.height, visible.height)
        let x = min(max(frame.minX, visible.minX), visible.maxX - width).rounded()
        let y = min(max(frame.minY, visible.minY), visible.maxY - height).rounded()
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func targetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    public func show(focusedTaskID: UUID?, over parent: NSWindow?) {
        show(focusedTaskID: focusedTaskID)
        guard let parent, let window else { return }
        if window.parent !== parent {
            window.parent?.removeChildWindow(window)
            let frame = parent.frame
            let centered = CGRect(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2,
                                  width: window.frame.width, height: window.frame.height)
            if let visible = (parent.screen ?? Self.targetScreen())?.visibleFrame {
                window.setFrame(Self.clampedFrame(centered, in: visible), display: false)
            } else {
                window.setFrameOrigin(centered.origin)
            }
            parent.addChildWindow(window, ordered: .above)
            parentShown?.invalidate()
            parentShown = parent.observe(\.isVisible, options: [.new]) { [weak window] parent, change in
                guard change.newValue == false else { return }
                MainActor.assumeIsolated {
                    guard let window, window.parent === parent else { return }
                    parent.removeChildWindow(window)
                }
            }
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    public func show(focusedTaskID: UUID? = nil) {
        room.showsRoom = false
        room.showsCanvas = false
        present(focusedTaskID: focusedTaskID)
    }

    public func showRoom() {
        room.showsRoom = true
        room.showsCanvas = false
        present(focusedTaskID: nil)
    }

    private func present(focusedTaskID: UUID?) {
        NotificationCenter.default.post(name: Self.willShow, object: self)
        let screen = AgentChatScreen(model: model, focusedTaskID: focusedTaskID, room: room, canvas: canvas, pages: pages)
        let window: NSWindow
        if let existing = self.window, let host {
            host.rootView = screen
            window = existing
            if let parent = window.parent, !parent.isVisible {
                parent.removeChildWindow(window)
            }
            if !window.isVisible, let target = Self.targetScreen() {
                let visible = target.visibleFrame
                if window.screen !== target || !visible.intersects(window.frame) {
                    window.setFrame(Self.centeredFrame(size: window.frame.size, in: visible), display: false)
                }
            }
        } else {
            let host = NSHostingView(rootView: screen)
            window = NSWindow(contentRect: NSRect(origin: .zero, size: AgentChatScreen.openSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = AgentChatScreen.title
            window.contentMinSize = AgentChatScreen.minSize
            window.contentView = host
            if let visible = Self.targetScreen()?.visibleFrame {
                window.setFrame(Self.centeredFrame(size: AgentChatScreen.openSize, in: visible), display: false)
            } else {
                window.center()
            }
            self.host = host
            self.window = window
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    public func close() {
        window?.orderOut(nil)
    }
}
#endif
