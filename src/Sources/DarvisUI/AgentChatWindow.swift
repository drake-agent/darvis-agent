#if os(macOS)
import AppKit
import Foundation
import SwiftUI
import DarvisCore

@MainActor
public final class AgentChatWindowController {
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

    public func show(focusedTaskID: UUID?, over parent: NSWindow?) {
        show(focusedTaskID: focusedTaskID)
        guard let parent, let window, window.parent !== parent else { return }
        window.parent?.removeChildWindow(window)
        let frame = parent.frame
        window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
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
        let screen = AgentChatScreen(model: model, focusedTaskID: focusedTaskID, room: room, canvas: canvas, pages: pages)
        let window: NSWindow
        if let existing = self.window, let host {
            host.rootView = screen
            window = existing
        } else {
            let host = NSHostingView(rootView: screen)
            window = NSWindow(contentRect: NSRect(origin: .zero, size: AgentChatScreen.openSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = AgentChatScreen.title
            window.contentMinSize = AgentChatScreen.minSize
            window.contentView = host
            window.center()
            self.host = host
            self.window = window
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate()
    }

    public func close() {
        window?.orderOut(nil)
    }
}
#endif
