import SwiftUI
// design-ok-file:

struct ComposerBeam: View {
    var cornerRadius: Double
    var fade: EffectFade

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.effectsFrozenTime) private var frozenTime

    var body: some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        TimelineView(.animation(paused: frozenTime != nil)) { timeline in
            let t = frozenTime ?? timeline.date.timeIntervalSinceReferenceDate
            let opacity = frozenTime == nil ? fade.value(at: timeline.date) : 1
            ZStack {
                BeamColours(dark: dark).mask(shape.strokeBorder(lineWidth: 1.5))
                BeamColours(dark: dark)
                    .mask(ZStack { shape.strokeBorder(lineWidth: 10).blur(radius: 9); shape.strokeBorder(lineWidth: 10).blur(radius: 9) })
                    .clipShape(shape)
            }
            .compositingGroup()
            .mask(window(at: t))
            .opacity(opacity)
            .blendMode(dark ? .plusLighter : .normal)
        }
    }

    private func window(at t: Double) -> AngularGradient {
        let stops = (0...36).map { i -> Gradient.Stop in
            let location = Double(i) / 36
            return .init(color: .black.opacity(ComposerLightMath.beamWindow(offset: location * 360 - 180)), location: location)
        }
        return AngularGradient(stops: stops, center: .center, angle: .degrees(ComposerLightMath.beamAngle(at: t) - 180))
    }
}

private struct BeamColours: View {
    var dark: Bool

    private struct Patch {
        var x: Double, y: Double
        var rx: Double, ry: Double
        var dark: (Double, Double, Double)
        var light: (Double, Double, Double)
    }

    private static let patches: [Patch] = [
        Patch(x: 0.0, y: 0.75, rx: 40, ry: 50, dark: (0, 77, 25), light: (161, 255, 195)),
        Patch(x: 0.1, y: 0.0, rx: 55, ry: 30, dark: (0, 45, 67), light: (177, 235, 255)),
        Patch(x: 0.33, y: 0.0, rx: 55, ry: 30, dark: (63, 3, 27), light: (255, 189, 219)),
        Patch(x: 0.55, y: 1.0, rx: 60, ry: 30, dark: (13, 39, 85), light: (175, 207, 255)),
        Patch(x: 0.73, y: 1.0, rx: 90, ry: 30, dark: (33, 15, 77), light: (211, 191, 255)),
        Patch(x: 1.0, y: 0.3, rx: 40, ry: 45, dark: (105, 10, 95), light: (255, 157, 247)),
        Patch(x: 0.97, y: 0.0, rx: 50, ry: 30, dark: (81, 39, 5), light: (255, 205, 163)),
    ]

    var body: some View {
        Canvas { context, size in
            for patch in Self.patches {
                let (r, g, b) = dark ? patch.dark : patch.light
                let colour = Color(red: r / 255, green: g / 255, blue: b / 255)
                let peak = dark ? 1.0 : 0.5
                var layer = context
                layer.translateBy(x: patch.x * size.width, y: patch.y * size.height)
                layer.scaleBy(x: patch.rx / patch.ry, y: 1)
                let gradient = Gradient(stops: [
                    .init(color: colour.opacity(peak), location: 0), .init(color: colour.opacity(peak * 0.6), location: 0.4),
                    .init(color: colour.opacity(peak * 0.2), location: 0.75), .init(color: colour.opacity(0), location: 1)
                ])
                let circle = CGRect(x: -patch.ry, y: -patch.ry, width: 2 * patch.ry, height: 2 * patch.ry)
                layer.fill(Path(ellipseIn: circle),
                           with: .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: patch.ry))
            }
        }
    }
}
