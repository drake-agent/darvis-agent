import AppKit
import SwiftUI
import DarvisUI

@MainActor final class ApprovalAlertController {
    private var panel: NSPanel?
    private var hosting: ClickThroughHostingView<DarvisApprovalAlert>?
    var isShowing: Bool { panel?.isVisible == true }

    func sync(model: DarvisViewModel, panelShowsDecision: Bool, screen: NSScreen?, onOpen: @escaping () -> Void) {
        guard !panelShowsDecision, DarvisApprovalAlert.pendingTask(in: model) != nil, let screen else {
            panel?.orderOut(nil)
            return
        }
        let panel = self.panel ?? makePanel(model: model, onOpen: onOpen)
        guard let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let top = screen.frame.maxY - max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY) - 12
        panel.setFrame(CGRect(x: (screen.frame.midX - size.width / 2).rounded(), y: (top - size.height).rounded(),
                              width: size.width, height: size.height), display: true)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel(model: DarvisViewModel, onOpen: @escaping () -> Void) -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "Darvis 실행 확인"
        window.isReleasedWhenClosed = false
        window.isOpaque = false; window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false; window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = ClickThroughHostingView(rootView: DarvisApprovalAlert(model: model, onOpen: onOpen))
        host.sizingOptions = [.intrinsicContentSize]
        window.contentView = host
        hosting = host
        panel = window
        return window
    }
}
