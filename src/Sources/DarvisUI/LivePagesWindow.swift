#if os(macOS)
import AppKit
import SwiftUI
import DarvisCore

@MainActor
public final class LivePagesWindowController {
    public let model: LivePagesModel
    private var window: NSWindow?
    private var closing: NSObjectProtocol?
    private var parentShown: NSKeyValueObservation?

    public init(service: any LivePageService) { model = LivePagesModel(service: service) }

    public var isOpen: Bool { window?.isVisible ?? false }

    public func show(pageID: String?, over parent: NSWindow?) {
        model.reload()
        if let pageID { model.select(pageID) }
        let window = self.window ?? {
            let made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                backing: .buffered, defer: false)
            made.isReleasedWhenClosed = false
            made.title = "Darvis 페이지"
            made.contentMinSize = NSSize(width: 560, height: 380)
            made.contentView = NSHostingView(rootView: LivePagesScreen(model: model))
            closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: made, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.disappeared() }
            }
            self.window = made
            return made
        }()
        if let current = window.parent, current !== parent { current.removeChildWindow(window); stopWatchingParent() }
        if let parent, window.parent !== parent {
            let frame = parent.frame
            window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
            parent.addChildWindow(window, ordered: .above)
            watch(parent, child: window)
        } else if parent == nil, !window.isVisible {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate()
        model.appeared()
    }

    public func close() { stopWatchingParent(); window?.orderOut(nil); model.disappeared() }

    private func watch(_ parent: NSWindow, child window: NSWindow) {
        stopWatchingParent()
        parentShown = parent.observe(\.isVisible, options: [.new]) { [weak self, weak window] parent, change in
            guard change.newValue == false else { return }
            MainActor.assumeIsolated {
                guard let self, let window, window.parent === parent else { return }
                parent.removeChildWindow(window)
                self.close()
            }
        }
    }

    private func stopWatchingParent() { parentShown?.invalidate(); parentShown = nil }
}
#endif
