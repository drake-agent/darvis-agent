import AppKit
import SwiftUI
import DarvisUI

struct NotchClickRegion {
    private static let bubbleSlop: CGFloat = 3

    var shellRect: CGRect = .zero
    var bubbleRects: [CGRect] = [] {
        didSet { bubbleRects.sort { $0.minX < $1.minX } }
    }

    init(shellRect: CGRect = .zero, bubbleRects: [CGRect] = []) {
        self.shellRect = shellRect
        self.bubbleRects = bubbleRects.sorted { $0.minX < $1.minX }
    }

    func isOnShell(_ point: CGPoint) -> Bool {
        guard !shellRect.isEmpty else { return false }
        return DarvisNotchShape().path(in: shellRect).contains(point)
    }

    func isOnChrome(_ point: CGPoint) -> Bool {
        isOnShell(point) || bubbleRects.contains { Self.ellipse(of: $0, contains: point) }
    }

    func acceptsClick(at point: CGPoint, tuckedAway: Bool) -> Bool {
        !tuckedAway && isOnChrome(point)
    }

    func ignoresMouse(at point: CGPoint, tuckedAway: Bool, sheetAttached: Bool) -> Bool {
        !sheetAttached && !acceptsClick(at: point, tuckedAway: tuckedAway)
    }

    private static func ellipse(of rect: CGRect, contains point: CGPoint) -> Bool {
        Path(ellipseIn: rect.insetBy(dx: -bubbleSlop, dy: -bubbleSlop)).contains(point)
    }
}

@MainActor
final class NotchShellHostingView<Root: View>: NSHostingView<Root> {
    var clickRegion = NotchClickRegion()

    required init(rootView: Root) {
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard clickRegion.isOnChrome(local) else { return nil }
        return super.hitTest(point)
    }

    func isOnShell(_ point: CGPoint) -> Bool { clickRegion.isOnShell(point) }

    func isOnChrome(_ point: CGPoint) -> Bool { clickRegion.isOnChrome(point) }
}
