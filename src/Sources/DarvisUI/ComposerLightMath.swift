import Foundation

package enum ComposerLightMath {
    package static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge0 != edge1 else { return x < edge0 ? 0 : 1 }
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    package static let beamPeriod = 1.96
    static let beamStartAngle = 137.8

    package static func beamAngle(at t: Double) -> Double {
        let turns = t / beamPeriod
        let degrees = (turns - turns.rounded(.down)) * 360 + beamStartAngle
        return degrees.truncatingRemainder(dividingBy: 360)
    }

    package static func beamWindow(offset: Double) -> Double {
        smoothstep(125, 35, abs(offset))
    }

    package static func glowIntensity(level: Double) -> Double {
        1 - exp(-4.5 * min(max(level, 0), 1))
    }

    package static func glowHeight(level: Double, boxHeight: Double) -> Double {
        let ceiling = min(boxHeight * 0.385, 33)
        let heard = min(max(level, 0), 1)
        return ceiling * (1 - exp(-3.65 * pow(heard, 1.5)))
    }

    package static func glowReach(level: Double) -> Double {
        0.4 + 0.55 * (1 - exp(-4 * min(max(level, 0), 1)))
    }

    package struct GlowFrame: Equatable {
        package var intensity: Double
        package var crest: Double
        package var reach: Double
        package var spread: Double

        package var isVisible: Bool { intensity > 0.002 }
    }

    package static func glowFrame(level: Double, width: Double, height: Double) -> GlowFrame {
        GlowFrame(intensity: glowIntensity(level: level), crest: glowHeight(level: level, boxHeight: height),
                  reach: glowReach(level: level) * width / 2,
                  spread: 0.3 * (0.35 + 0.65 * smoothstep(0.1, 0.5, level)) * width / 2)
    }

    static let levelGate = 0.015
    package static let levelRise = 0.325
    package static let levelFall = 0.86

    package static func shapedLevel(_ raw: Double) -> Double {
        let raw = min(max(raw, 0), 1)
        guard raw > levelGate else { return 0 }
        let t = (raw - levelGate) / (1 - levelGate)
        return min(1, (1 - exp(-3 * t)) / (1 - exp(-3)))
    }

    package static func heldLevel(shaped: Double) -> Double {
        let shaped = min(max(shaped, 0), 1)
        guard shaped > 0 else { return 0 }
        let t = -log(max(1e-9, 1 - shaped * (1 - exp(-3)))) / 3
        return levelGate + (1 - levelGate) * min(t, 1)
    }

    package static func followLevel(current: Double, target: Double, elapsed: Double) -> Double {
        let tau = target > current ? levelRise : levelFall
        return current + (target - current) * (1 - exp(-max(elapsed, 0) / tau))
    }
}

package struct EffectFade: Equatable {
    package static let fadeIn = 0.6
    package static let fadeOut = 0.5

    var from: Double
    package var target: Double
    var start: Date
    var duration: Double

    package static func settled(_ value: Double) -> EffectFade {
        EffectFade(from: value, target: value, start: .distantPast, duration: 0)
    }

    package func value(at now: Date) -> Double {
        guard duration > 0 else { return target }
        let progress = min(max(now.timeIntervalSince(start) / duration, 0), 1)
        return from + (target - from) * ComposerLightMath.smoothstep(0, 1, progress)
    }

    package func toward(_ shown: Bool, at now: Date) -> EffectFade {
        EffectFade(from: value(at: now), target: shown ? 1 : 0, start: now, duration: shown ? Self.fadeIn : Self.fadeOut)
    }

    package func isFinished(at now: Date) -> Bool { now.timeIntervalSince(start) >= duration }
}

package struct EffectPresence: Equatable {
    package private(set) var fade: EffectFade
    package private(set) var mounted: Bool

    package init(active: Bool) {
        fade = .settled(active ? 1 : 0)
        mounted = active
    }

    package mutating func appear(active: Bool, at now: Date) {
        guard active else { return }
        fade = EffectFade.settled(0).toward(true, at: now)
        mounted = true
    }

    package mutating func set(active: Bool, at now: Date) {
        fade = fade.toward(active, at: now)
        if active { mounted = true }
    }

    package mutating func settle(at now: Date) {
        if fade.target == 0 && fade.isFinished(at: now) { mounted = false }
    }
}
