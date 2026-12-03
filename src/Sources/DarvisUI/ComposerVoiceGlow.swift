import SwiftUI
// design-ok-file:

struct ComposerVoiceGlow: View {
    var level: () -> Double
    var dark: Bool
    var cornerRadius: Double
    var fade: EffectFade
    var filled = false

    @Environment(\.effectsFrozenTime) private var frozenTime
    @State private var follower = LevelFollower()

    var body: some View {
        TimelineView(.animation(paused: frozenTime != nil)) { timeline in
            let frozen = frozenTime != nil
            let heard = frozen ? level() : follower.step(toward: level(), at: timeline.date)
            let opacity = frozen ? 1 : fade.value(at: timeline.date)
            Canvas { context, size in
                let frame = ComposerLightMath.glowFrame(level: heard, width: size.width, height: size.height)
                guard frame.isVisible else { return }
                GlowPainter(frame: frame, size: size, dark: dark, filled: filled).paint(in: &context)
            }
            .opacity(opacity)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

private final class LevelFollower {
    private var value = 0.0
    private var last: Date?

    func step(toward raw: Double, at now: Date) -> Double {
        let elapsed = last.map { now.timeIntervalSince($0) } ?? 1.0 / 60
        last = now
        value = ComposerLightMath.followLevel(current: value, target: ComposerLightMath.shapedLevel(raw), elapsed: min(elapsed, 0.1))
        return ComposerLightMath.heldLevel(shaped: value)
    }
}

private struct GlowPainter {
    var frame: ComposerLightMath.GlowFrame
    var size: CGSize
    var dark: Bool
    var filled: Bool

    private var light: Color { dark ? .white : Color(red: 0.84, green: 0.45, blue: 1) }
    private var shade: Color { dark ? .white : .black }

    func paint(in context: inout GraphicsContext) {
        let crest = crestPath()
        var under = crest
        under.addLine(to: CGPoint(x: size.width, y: size.height))
        under.addLine(to: CGPoint(x: 0, y: size.height))
        under.closeSubpath()

        var wash = context
        wash.addFilter(.blur(radius: 6))
        wash.fill(under, with: reachShading(shade, filled ? 0.18 : dark ? 0.09 : 0.06, narrow: !dark))

        var ridge = context
        ridge.addFilter(.blur(radius: dark ? 5 : 7))
        ridge.stroke(crest, with: reachShading(light, dark ? 0.4 : 0.45), lineWidth: dark ? 9 : 10)

        var edge = Path()
        edge.move(to: CGPoint(x: 0, y: size.height - 0.75))
        edge.addLine(to: CGPoint(x: size.width, y: size.height - 0.75))
        context.stroke(edge, with: reachShading(shade, filled ? 0.5 : dark ? 0.17 : 0.2, narrow: true), lineWidth: 1.5)
    }

    private func crestPath() -> Path {
        let lift = dark ? frame.crest : frame.crest * 1.5
        var path = Path()
        for step in 0...80 {
            let x = size.width * Double(step) / 80
            let dx = x - size.width / 2
            let y = size.height - lift * exp(-(dx * dx) / (2 * frame.spread * frame.spread))
            if step == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }

    private func reachShading(_ colour: Color, _ strength: Double, narrow: Bool = false) -> GraphicsContext.Shading {
        let half = size.width / 2
        let reach = narrow ? frame.reach * 0.75 : frame.reach
        let stops = (0...24).map { i -> Gradient.Stop in
            let location = Double(i) / 24
            let distance = abs(location * size.width - half)
            let envelope = ComposerLightMath.smoothstep(reach, narrow ? 0 : reach * 0.65, distance)
            return .init(color: colour.opacity(strength * frame.intensity * envelope), location: location)
        }
        return .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: size.width, y: 0))
    }
}
