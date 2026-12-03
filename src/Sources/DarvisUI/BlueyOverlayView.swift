#if os(macOS)
import SwiftUI

package enum BlueyLook {
    package static let diameter: CGFloat = 52
    package static let pointStretch: CGFloat = DarvisPointGeometry.reach

    package static func restingCenter(beside point: CGPoint, in bounds: CGRect) -> CGPoint {
        let reach = (diameter / 2 * pointStretch + 4) / 2.squareRoot()
        let room = diameter * DarvisCharacterFace.padding / 2
        let dx = point.x + reach + room > bounds.maxX ? -reach : reach
        let dy = point.y + reach + room > bounds.maxY ? -reach : reach
        return CGPoint(x: point.x + dx, y: point.y + dy)
    }
}

@MainActor @Observable
package final class BlueyOverlayState {
    package var visible = false
    package var center = CGPoint.zero
    package var target: CGPoint?
    package var label: String?
    package var caption: String?
    package var captionVisible = false
    package var speaking = false
    package var movedAt = Date()
    package var focus: CGRect?
    package var focusAt = Date.distantPast
    package var readingLine: CGRect?
    package var readingAt = Date.distantPast
    package var readingDuration = 0.0

    package init() {}
}

package struct BlueyOverlayView: View {
    let state: BlueyOverlayState
    let bounds: CGRect
    let reduceMotion: Bool
    var still = false
    @AppStorage(DarvisCharacterColor.setting) private var colorHex: String

    package init(state: BlueyOverlayState, bounds: CGRect, reduceMotion: Bool, still: Bool = false) {
        self.state = state; self.bounds = bounds; self.reduceMotion = reduceMotion; self.still = still
    }

    package var body: some View {
        GeometryReader { _ in
            ZStack(alignment: .topLeading) {
                Color.clear
                if let focus = state.focus, bounds.intersects(focus) {
                    BlueyFocusLayer(hole: focus.offsetBy(dx: -bounds.minX, dy: -bounds.minY), size: bounds.size,
                                    focusAt: state.focusAt, line: state.readingLine?.offsetBy(dx: -bounds.minX, dy: -bounds.minY),
                                    lineAt: state.readingAt, lineDuration: state.readingDuration, reduceMotion: reduceMotion, still: still)
                        .transition(.opacity)
                }
                if state.visible, bounds.contains(state.center) {
                    character
                        .position(x: state.center.x - bounds.minX, y: state.center.y - bounds.minY)
                        .transition(.opacity)
                }
                if state.captionVisible, let caption = state.caption, bounds.contains(state.center) {
                    Text(caption)
                        .font(.title2.weight(.medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .darvisPadding(.horizontal, .loose).darvisPadding(.vertical, .regular)
                        .background(Capsule().fill(Color.black.opacity(0.78)))
                        .frame(maxWidth: min(720, bounds.width - 32))
                        .position(x: bounds.width / 2, y: bounds.height - 72)
                        .transition(.opacity)
                }
            }
            .frame(width: bounds.width, height: bounds.height)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var character: some View { face.environment(\.darvisCharacterFloor, true) }

    @ViewBuilder private var face: some View {
        let color = DarvisCharacterColor.body(colorHex)
        let face: DarvisCharacterState = state.speaking ? .speaking : .idle
        if still {
            DarvisCharacterFace(pose: DarvisCharacterMotion.frame(from: .resting(.idle), to: face, elapsed: 2, time: 2, gaze: gaze()),
                                time: 2, color: color, twinkle: false, point: point())
                .frame(width: BlueyLook.diameter * DarvisCharacterFace.padding,
                       height: BlueyLook.diameter * DarvisCharacterFace.padding)
        } else {
            DarvisCharacter(state: face, diameter: BlueyLook.diameter, color: color,
                            animates: !reduceMotion, pointerMovedAt: state.movedAt, gaze: gaze, point: point())
        }
    }

    private func point() -> DarvisCharacterPoint? {
        guard let target = state.target else { return nil }
        return DarvisCharacterPoint(angle: atan2(target.y - state.center.y, target.x - state.center.x))
    }

    private func gaze() -> DarvisCharacterGaze? {
        guard let target = state.target else { return nil }
        return DarvisCharacterGaze(offset: CGSize(width: (target.x - state.center.x) * 12, height: (target.y - state.center.y) * 12), age: 0)
    }
}
struct BlueyFocusLayer: View {
    let hole: CGRect
    let size: CGSize
    let focusAt: Date
    let line: CGRect?
    let lineAt: Date
    let lineDuration: Double
    let reduceMotion: Bool
    let still: Bool
    static let corner: CGFloat = 12

    var body: some View {
        ZStack(alignment: .topLeading) {
            if still {
                Color(white: 0.2).opacity(0.75).mask(holeMask) // design-ok:
            } else {
                BlueyBlurView(hole: hole, size: size)
            }
            Color.black.opacity(0.22).mask(holeMask)
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || still)) { timeline in
                Canvas { context, _ in draw(in: context, now: still ? focusAt.addingTimeInterval(1) : timeline.date) }
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    private var holeMask: some View {
        Path { path in
            path.addRect(CGRect(origin: .zero, size: size))
            path.addRoundedRect(in: hole, cornerSize: CGSize(width: Self.corner, height: Self.corner))
        }
        .fill(style: FillStyle(eoFill: true))
    }

    private func draw(in context: GraphicsContext, now: Date) {
        let age = reduceMotion ? 1 : max(0, now.timeIntervalSince(focusAt))
        let close = min(1, age / 0.32)
        let eased = 1 - pow(1 - close, 3)
        let frame = hole.insetBy(dx: -30 * (1 - eased), dy: -30 * (1 - eased))
        context.stroke(Path(roundedRect: hole, cornerRadius: Self.corner), with: .color(.white.opacity(0.55 * eased)), lineWidth: 1.5)
        let arm = min(26, frame.width / 3, frame.height / 3)
        var brackets = Path()
        for (x, y, dx, dy) in [(frame.minX, frame.minY, 1.0, 1.0), (frame.maxX, frame.minY, -1.0, 1.0),
                               (frame.minX, frame.maxY, 1.0, -1.0), (frame.maxX, frame.maxY, -1.0, -1.0)] {
            brackets.move(to: CGPoint(x: x, y: y + dy * arm))
            brackets.addLine(to: CGPoint(x: x, y: y))
            brackets.addLine(to: CGPoint(x: x + dx * arm, y: y))
        }
        context.stroke(brackets, with: .color(.white.opacity(0.95)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
        if let line {
            let progress = reduceMotion ? 1 : min(1, max(0, now.timeIntervalSince(lineAt) / max(0.3, lineDuration)))
            let bar = CGRect(x: line.minX, y: line.maxY + 2, width: max(4, line.width * progress), height: 3)
            let accent = Color.accentColor
            context.fill(Path(roundedRect: line.insetBy(dx: -5, dy: -3), cornerRadius: DarvisRadius.chip.value), with: .color(accent.opacity(0.16)))
            context.fill(Path(roundedRect: bar.insetBy(dx: 0, dy: -0.5), cornerRadius: 2), with: .color(accent.opacity(0.95)))  // design-ok:
        }
    }
}

struct BlueyBlurView: NSViewRepresentable {
    let hole: CGRect
    let size: CGSize

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.material = .hudWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        let hole = self.hole
        view.maskImage = NSImage(size: size, flipped: true) { rect in
            let path = NSBezierPath(rect: rect)
            path.append(NSBezierPath(roundedRect: hole, xRadius: BlueyFocusLayer.corner, yRadius: BlueyFocusLayer.corner))
            path.windingRule = .evenOdd
            NSColor.black.setFill()
            path.fill()
            return true
        }
    }
}

package struct BlueySnapshot: View {
    let state: BlueyOverlayState
    let bounds: CGRect
    let target: CGPoint

    package init(state: BlueyOverlayState, bounds: CGRect, target: CGPoint) { self.state = state; self.bounds = bounds; self.target = target }

    package var body: some View {
        let local = CGPoint(x: target.x - bounds.minX, y: target.y - bounds.minY)
        ZStack(alignment: .topLeading) {
            Color(white: 0.32) // design-ok:
            Path { path in
                path.move(to: CGPoint(x: local.x - 14, y: local.y)); path.addLine(to: CGPoint(x: local.x + 14, y: local.y))
                path.move(to: CGPoint(x: local.x, y: local.y - 14)); path.addLine(to: CGPoint(x: local.x, y: local.y + 14))
            }.stroke(Color.red, lineWidth: 3)
            BlueyOverlayView(state: state, bounds: bounds, reduceMotion: true, still: true)
        }
        .frame(width: bounds.width, height: bounds.height)
        .environment(\.colorScheme, .dark)
    }
}
#endif
