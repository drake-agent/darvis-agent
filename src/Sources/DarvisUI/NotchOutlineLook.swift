import SwiftUI

enum NotchCurve {
    static let shoulder: CGFloat = 16
    static let lowerCorner: CGFloat = 32
}

package enum DarvisNotchStyle {
    package static let canvas: Color = DarvisTheme.notchCanvas
    package static let surface: Color = DarvisTheme.notchSurface
    package static let accent: Color = DarvisTheme.accentDark

    package static func shellOpacity(_ intensity: Double) -> Double {
        max(shellFloor, 0.96 - 0.76 * normalizedGlass(intensity))
    }
    package static let shellFloor = 0.40

    package static let secondaryText = Color.white.opacity(0.80)
    package static let tertiaryText = Color.white.opacity(0.75)

    package static func blackFadeEnd(_ intensity: Double) -> Double {
        let g = normalizedGlass(intensity)
        if g <= 0.55 {
            return 0.80 - (g / 0.55) * 0.35
        }
        return 0.45 - ((g - 0.55) / 0.45) * 0.10
    }

    private static func normalizedGlass(_ value: Double) -> Double {
        let finite = value.isFinite ? value : 0.55
        return min(max(finite, 0), 1)
    }
}

package struct DarvisNotchTextStyle: ShapeStyle {
    let tertiary: Bool
    package func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
        if environment.darvisNotch {
            return AnyShapeStyle(tertiary ? DarvisNotchStyle.tertiaryText : DarvisNotchStyle.secondaryText)
        }
        if environment.colorScheme == .light {
            return AnyShapeStyle(Color.black.opacity(tertiary ? 0.58 : 0.66))
        }
        return tertiary ? AnyShapeStyle(HierarchicalShapeStyle.tertiary) : AnyShapeStyle(HierarchicalShapeStyle.secondary)
    }
}

extension ShapeStyle where Self == DarvisNotchTextStyle {
    package static var darvisSecondary: DarvisNotchTextStyle { DarvisNotchTextStyle(tertiary: false) }
    package static var darvisTertiary: DarvisNotchTextStyle { DarvisNotchTextStyle(tertiary: true) }
}

struct DraftPlaceholder: ViewModifier {
    let text: String?
    @Environment(\.darvisNotch) private var notch

    func body(content: Content) -> some View {
        ZStack(alignment: .topLeading) {
            if let text {
                Text(verbatim: text)
                    .foregroundStyle(notch ? DarvisNotchStyle.secondaryText : Color.primary.opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            content
        }
    }
}

private struct DarvisNotchKey: EnvironmentKey { static let defaultValue = false }
private struct DarvisNotchReducedMotionKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    package var darvisNotch: Bool {
        get { self[DarvisNotchKey.self] }
        set { self[DarvisNotchKey.self] = newValue }
    }
    package var darvisNotchReducedMotion: Bool {
        get { self[DarvisNotchReducedMotionKey.self] }
        set { self[DarvisNotchReducedMotionKey.self] = newValue }
    }
}

package struct DarvisNotchShape: Shape {
    var lowerCorner: CGFloat = NotchCurve.lowerCorner
    var shoulder: CGFloat = NotchCurve.shoulder
    var closed = true

    package init() {}

    package static var edge: DarvisNotchShape { var shape = DarvisNotchShape(); shape.closed = false; return shape }

    package init(lowerCorner: CGFloat, shoulder: CGFloat = NotchCurve.shoulder) {
        self.lowerCorner = lowerCorner; self.shoulder = shoulder
    }

    package func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let r = min(lowerCorner, h / 2.2, w / 4)
        let s = max(0, min(shoulder, 0.22 * h, h - r, w / 4))

        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        if s > 0 {
            p.addRelativeArc(center: CGPoint(x: rect.minX, y: rect.minY + s), radius: s,
                             startAngle: .degrees(-90), delta: .degrees(90))
        }
        p.addLine(to: CGPoint(x: rect.minX + s, y: rect.maxY - r))
        p.addRelativeArc(center: CGPoint(x: rect.minX + s + r, y: rect.maxY - r), radius: r,
                         startAngle: .degrees(180), delta: .degrees(-90))
        p.addLine(to: CGPoint(x: rect.maxX - s - r, y: rect.maxY))
        p.addRelativeArc(center: CGPoint(x: rect.maxX - s - r, y: rect.maxY - r), radius: r,
                         startAngle: .degrees(90), delta: .degrees(-90))
        p.addLine(to: CGPoint(x: rect.maxX - s, y: rect.minY + s))
        if s > 0 {
            p.addRelativeArc(center: CGPoint(x: rect.maxX, y: rect.minY + s), radius: s,
                             startAngle: .degrees(180), delta: .degrees(90))
        }
        if closed { p.closeSubpath() }
        return p
    }
}

package struct DarvisNotchTrack: Shape {
    private static let inset: CGFloat = 7

    let topInset: CGFloat

    package init(topInset: CGFloat) {
        self.topInset = topInset
    }

    package func path(in rect: CGRect) -> Path {
        let i = Self.inset
        let side = min(NotchCurve.shoulder, rect.width / 4) + i
        let q = min(NotchCurve.lowerCorner - i, max(0, (rect.height - topInset - i) / 2))
        let bottom = rect.maxY - i
        let left = rect.minX + side
        let right = rect.maxX - side
        let top = rect.minY + topInset

        var p = Path()
        p.move(to: CGPoint(x: left, y: top))
        p.addLine(to: CGPoint(x: left, y: bottom - q))
        p.addRelativeArc(center: CGPoint(x: left + q, y: bottom - q), radius: q,
                         startAngle: .degrees(180), delta: .degrees(-90))
        p.addLine(to: CGPoint(x: right - q, y: bottom))
        p.addRelativeArc(center: CGPoint(x: right - q, y: bottom - q), radius: q,
                         startAngle: .degrees(90), delta: .degrees(-90))
        p.addLine(to: CGPoint(x: right, y: top))
        return p
    }
}

package enum DarvisNotchMotion {
    package static let unfold: Animation = .spring(response: 0.42, dampingFraction: 0.78)
    static let arrival: Animation = .spring(response: 0.36, dampingFraction: 0.82)
    package static let collapse: Animation = .spring(duration: 0.25, bounce: 0)
    package static let peek: Animation = .spring(duration: 0.2, bounce: 0.1)
    package static let contentsOut: Animation = .easeOut(duration: 0.12)
    package static let reducedFade: Animation = .easeOut(duration: 0.15)
    package static let swapTiming: Animation = .easeOut(duration: 0.22)
    package static let appear: Animation = .spring(response: 0.32, dampingFraction: 1.0)
    package static let breatheIn: Animation = strongEaseOut(duration: 0.16)
    package static let breatheDuration: Duration = .milliseconds(160)
    package static let breatheQuiet: TimeInterval = 0.3

    package static func strongEaseOut(duration: Double) -> Animation { .timingCurve(0.23, 1, 0.32, 1, duration: duration) }

    package static func stagger(_ index: Int, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return arrival.delay(min(Double(index) * 0.045, 0.18))
    }

    package static func swap(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .modifier(active: SharpenFade(radius: 8, opacity: 0),
                         identity: SharpenFade(radius: 0, opacity: 1))
    }
}

private struct SharpenFade: ViewModifier {
    let radius: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .blur(radius: radius)
            .opacity(opacity)
    }
}
