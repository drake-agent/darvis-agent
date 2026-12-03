import AppKit
import SwiftUI
import DarvisUI

enum CallWindowSize {
    static let widthKey = "darvis.call.scale.width"
    static let heightKey = "darvis.call.scale.height"
    nonisolated static let range: ClosedRange<CGFloat> = 0.8...2.0
    nonisolated static let step: CGFloat = 1.12
    nonisolated static let one = CGSize(width: 1, height: 1)

    nonisolated static func clamp(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 1 }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    nonisolated static func stored(_ defaults: UserDefaults = .standard) -> CGSize {
        func read(_ key: String) -> CGFloat {
            let value = defaults.double(forKey: key)
            return value > 0 ? clamp(CGFloat(value)) : 1
        }
        return CGSize(width: read(widthKey), height: read(heightKey))
    }

    nonisolated static func store(_ scale: CGSize, _ defaults: UserDefaults = .standard) {
        let width = clamp(scale.width), height = clamp(scale.height)
        if abs(width - 1) < 0.01, abs(height - 1) < 0.01 {
            defaults.removeObject(forKey: widthKey)
            defaults.removeObject(forKey: heightKey)
            return
        }
        defaults.set(Double(width), forKey: widthKey)
        defaults.set(Double(height), forKey: heightKey)
    }

    nonisolated static func cap(_ scale: CGFloat, base: CGFloat) -> CGFloat { scale > 1.001 ? max(base, 0.95) : base }

    nonisolated static func faceScale(_ scale: CGSize) -> CGFloat {
        let axis = min(scale.width, scale.height)
        return min(1.6, max(0.6, axis < 1 ? 1 - (1 - axis) * 2 : axis))
    }

    nonisolated static func resizes(_ layout: CallLayout) -> Bool { layout == .call || layout == .work }
}

final class CallResizeGrip: NSView {
    static let side: CGFloat = 20
    static let inset: CGFloat = 6

    var onResize: ((NSRect, _ ended: Bool) -> Void)?
    private var start: (frame: NSRect, mouse: NSPoint)?

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(CallPalette.faint).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1.4
        path.lineCapStyle = .round
        for offset: CGFloat in [5, 9.5, 14] {
            path.move(to: NSPoint(x: bounds.maxX - 3, y: bounds.minY + 3 + (17 - offset)))
            path.line(to: NSPoint(x: bounds.maxX - 3 - (17 - offset) + 3, y: bounds.minY + 3))
        }
        path.stroke()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: NSCursor.frameResize(position: .bottomRight, directions: .all))
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        start = (window.frame, NSEvent.mouseLocation)
    }

    override func mouseDragged(with event: NSEvent) { report(ended: false) }

    override func mouseUp(with event: NSEvent) {
        report(ended: true)
        start = nil
    }

    private func report(ended: Bool) {
        guard let start else { return }
        let mouse = NSEvent.mouseLocation
        var frame = start.frame
        frame.size.width += mouse.x - start.mouse.x
        frame.size.height -= mouse.y - start.mouse.y
        frame.origin.y = start.frame.maxY - frame.size.height
        onResize?(frame, ended)
    }
}
