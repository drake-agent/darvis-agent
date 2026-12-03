#if os(macOS)
import SwiftUI
import AppKit

package struct CanvasScrollInput: Equatable, Sendable {
    package var delta: CGSize
    package var precise: Bool
    package var inverted: Bool = false
    package var shift: Bool = false
    package var zooms: Bool = false
    package var at: CGPoint = .zero

    package init(delta: CGSize, precise: Bool, inverted: Bool = false, shift: Bool = false, zooms: Bool = false, at: CGPoint = .zero) {
        self.delta = delta; self.precise = precise; self.inverted = inverted; self.shift = shift; self.zooms = zooms; self.at = at
    }
}

package enum CanvasScroll {
    package static let wheelLine: CGFloat = 24
    package static let wheelZoom: CGFloat = 1.1
    package static let preciseZoom: CGFloat = 0.005
    package static let buttonZoom: CGFloat = 1.2
}

extension CallCanvasViewport {
    package func panned(by delta: CGSize) -> CallCanvasViewport {
        guard delta.width.isFinite, delta.height.isFinite else { return self }
        return CallCanvasViewport(pan: CGSize(width: pan.width + delta.width, height: pan.height + delta.height), scale: scale)
    }

    package func scrolled(_ input: CanvasScrollInput) -> CallCanvasViewport {
        var delta = input.delta
        if input.zooms {
            let away = (input.inverted ? -1 : 1) * (delta.height != 0 ? delta.height : delta.width)
            let factor = input.precise ? exp(away * CanvasScroll.preciseZoom) : pow(CanvasScroll.wheelZoom, away)
            return zoomed(by: factor, at: input.at)
        }
        if !input.precise {
            if input.shift, delta.width == 0 { delta = CGSize(width: delta.height, height: 0) }
            delta = CGSize(width: delta.width * CanvasScroll.wheelLine, height: delta.height * CanvasScroll.wheelLine)
        }
        return panned(by: delta)
    }

    package static func fitAll(_ bounds: CGRect, in size: CGSize, top: CGFloat = 0, bottom: CGFloat = 0,
                               fallback: CallCanvasViewport) -> CallCanvasViewport {
        guard !bounds.isNull, !bounds.isEmpty else { return fallback }
        let fit = fitting(bounds, in: CGSize(width: size.width, height: max(0, size.height - top - bottom)))
        return CallCanvasViewport(pan: CGSize(width: fit.pan.width, height: fit.pan.height + top), scale: fit.scale)
    }
}

struct CanvasWorldBoundsKey: PreferenceKey {
    static let defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isNull { value = value.union(next) }
    }
}

private struct CanvasBoundsMark: ViewModifier {
    let at: CGPoint
    @State private var size: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .preference(key: CanvasWorldBoundsKey.self, value: size == .zero ? .null : CGRect(origin: at, size: size))
    }
}

extension View {
    func canvasBounds(at: CGPoint) -> some View { modifier(CanvasBoundsMark(at: at)) }
}

struct CanvasScrollCatcher: NSViewRepresentable {
    let onScroll: (CanvasScrollInput) -> Bool

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.onScroll = onScroll }

    static func dismantleNSView(_ view: CatcherView, coordinator: ()) { view.stop() }

    final class CatcherView: NSView {
        var onScroll: ((CanvasScrollInput) -> Bool)?
        private var monitor: Any?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, self.take(event) else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func take(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, !isHiddenOrHasHiddenAncestor, let onScroll else { return false }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point), !overInnerScroller(event, in: window) else { return false }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            return onScroll(CanvasScrollInput(delta: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY),
                                              precise: event.hasPreciseScrollingDeltas,
                                              inverted: event.isDirectionInvertedFromDevice,
                                              shift: flags.contains(.shift),
                                              zooms: flags.contains(.command) || flags.contains(.control),
                                              at: point))
        }

        private func overInnerScroller(_ event: NSEvent, in window: NSWindow) -> Bool {
            guard let root = window.contentView else { return false }
            let base = root.superview ?? root
            var view = base.hitTest(base.convert(event.locationInWindow, from: nil))
            while let current = view, !isDescendant(of: current) {
                if current is NSScrollView || NSStringFromClass(type(of: current)).contains("WKWebView") { return true }
                view = current.superview
            }
            return false
        }
    }
}
#endif
