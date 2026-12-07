import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

@MainActor @Observable
final class DetachedConversationController {
    var selectedTaskID: UUID?
    @ObservationIgnored private(set) var window: NSWindow?
    @ObservationIgnored private let model: DarvisViewModel
    @ObservationIgnored var onDock: (UUID?) -> Void = { _ in }
    @ObservationIgnored var onOpenDasks: ((String) -> Void)?
    @ObservationIgnored var onOpenGoals: ((UUID?) -> Void)?
    @ObservationIgnored private var armed = false
    @ObservationIgnored private var restoredFrame = false
    @ObservationIgnored private var follow: (monitor: Any, grab: CGPoint, watch: Task<Void, Never>)?
    @ObservationIgnored private var moveObserver: NSObjectProtocol?

    static let frameKey = "DarvisDetachedConversation"

    init(model: DarvisViewModel) { self.model = model }

    var isOpen: Bool { window?.isVisible ?? false }

    func open(selectedTaskID: UUID?, pointer: CGPoint?, on screen: NSScreen?) {
        self.selectedTaskID = selectedTaskID
        let window = self.window ?? makeWindow()
        if let screen = screen ?? window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            if let pointer {
                window.setFrame(DetachedConversationDock.tornFrame(pointer: pointer, size: window.frame.size,
                                                                   headerHeight: DarvisTarget.minimum, visible: visible), display: false)
            } else if !restoredFrame {
                let size = window.frame.size
                window.setFrameOrigin(CGPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - DarvisSpace.page.value))
            }
        }
        if let screen = window.screen ?? NSScreen.main {
            armed = pointer == nil
                ? !DetachedConversationDock.docks(window: window.frame, visible: screen.visibleFrame, screen: screen.frame)
                : DetachedConversationDock.arms(window: window.frame, visible: screen.visibleFrame)
        } else {
            armed = false
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        model.focusComposer()
        if let pointer { startFollowing(grab: CGPoint(x: pointer.x - window.frame.minX, y: pointer.y - window.frame.minY)) }
    }

    func focus() {
        guard let window else { return }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        model.focusComposer()
    }

    func dock() {
        guard isOpen else { return }
        stopFollowing()
        window?.orderOut(nil)
        onDock(selectedTaskID)
    }

    func close() {
        stopFollowing()
        window?.orderOut(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: DetachedConversationDock.defaultSize),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Darvis 대화"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(DarvisNotchStyle.canvas)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.minSize = CGSize(width: DarvisTarget.minimum * 8, height: DarvisTarget.minimum * 8)
        window.sharingType = NotchPanelController.hidesFromCapture ? .none : .readOnly
        restoredFrame = window.setFrameUsingName(Self.frameKey)
        window.setFrameAutosaveName(Self.frameKey)
        let view = DetachedConversationRoot(
            model: model,
            controller: self,
            onDock: { [weak self] in self?.dock() },
            onClose: { [weak self] in self?.close() }
        )
        window.contentView = ClickThroughHostingView(rootView: view)
        moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowMoved() }
        }
        self.window = window
        return window
    }

    private func windowMoved() {
        guard let window, window.isVisible, let screen = window.screen else { return }
        guard armed else {
            armed = DetachedConversationDock.arms(window: window.frame, visible: screen.visibleFrame)
            return
        }
        guard DetachedConversationDock.docks(window: window.frame, visible: screen.visibleFrame, screen: screen.frame) else { return }
        DispatchQueue.main.async { [weak self] in self?.dock() }
    }

    private func startFollowing(grab: CGPoint) {
        stopFollowing()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type == .leftMouseUp { self.stopFollowing() } else { self.followPointer() }
            }
            return event
        }
        let watch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                if NSEvent.pressedMouseButtons & 1 == 0 { self?.stopFollowing(); return }
            }
        }
        if let monitor { follow = (monitor, grab, watch) }
    }

    private func followPointer() {
        guard let follow, let window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        window.setFrameOrigin(DetachedConversationDock.followedOrigin(pointer: NSEvent.mouseLocation, grab: follow.grab,
                                                                      height: window.frame.height, visible: visible))
    }

    private func stopFollowing() {
        guard let follow else { return }
        NSEvent.removeMonitor(follow.monitor)
        follow.watch.cancel()
        self.follow = nil
    }
}

private struct DetachedConversationRoot: View {
    let model: DarvisViewModel
    @Bindable var controller: DetachedConversationController
    let onDock: () -> Void
    let onClose: () -> Void

    var body: some View {
        DetachedConversationView(
            model: model,
            selectedTaskID: $controller.selectedTaskID,
            dasks: LaunchMode.isPlain ? DasksTurnsModel.shared : nil,
            goals: LaunchMode.isPlain ? GoalCenter.shared.waitingGoals : [],
            offers: LaunchMode.isPlain ? PlateOfferDesk.shared : nil,
            onOpenDasks: { controller.onOpenDasks?($0) },
            onOpenGoal: { controller.onOpenGoals?($0) },
            onDock: onDock,
            onClose: onClose
        )
    }
}
