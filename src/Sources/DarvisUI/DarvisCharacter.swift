import Foundation
import SwiftUI
import DarvisCore

package enum DarvisResponsePhase: Equatable {
    case idle, listening, thinking, speaking
}

package enum DarvisStatusTone: Equatable {
    case neutral, attention, error, success
}

package enum DarvisCharacterState: CaseIterable, Equatable {
    case idle, listening, thinking, speaking, needsYou, error, done
}

extension DarvisViewModel {
    package var responsePhase: DarvisResponsePhase {
        if isListening { return .listening }
        if isFinishingSpeech { return .thinking }
        if showCodexPrompt || errorMessage != nil || showsDisconnected { return .idle }
        if isSpeaking { return .speaking }
        if isPreparingSpeech { return .idle }
        if isBusy || tasks.contains(where: { $0.status == .running || $0.status == .queued }) { return .thinking }
        return .idle
    }

    package var statusTone: DarvisStatusTone {
        if isPreparingSpeech || isListening || isFinishingSpeech { return .neutral }
        if errorMessage != nil { return .error }
        if showCodexPrompt { return .attention }
        if showsDisconnected { return .error }
        if hasPendingDecision { return .attention }
        if isSpeaking || responsePhase == .thinking { return .neutral }
        if let id = followUpTaskID, followUpUnavailableReason(id) != nil { return .attention }
        if tasks.contains(where: { !$0.status.isTerminal }) { return .neutral }
        switch tasks.last?.status {
        case .completed?: return tasks.last?.id == settledDoneTaskID ? .neutral : .success
        case .failed?: return .error
        default: return .neutral
        }
    }

    package var characterState: DarvisCharacterState {
        switch statusTone {
        case .attention: return .needsYou
        case .error: return .error
        case .success: return .done
        case .neutral:
            switch responsePhase {
            case .idle: return .idle
            case .listening: return .listening
            case .thinking: return .thinking
            case .speaking: return .speaking
            }
        }
    }
}

package struct DarvisRGB: Equatable, Sendable {
    package var red: Double
    package var green: Double
    package var blue: Double

    package init(red: Double, green: Double, blue: Double) {
        self.red = red; self.green = green; self.blue = blue
    }

    package init?(hex: String) {
        var digits = Substring(hex.trimmingCharacters(in: .whitespaces))
        if digits.hasPrefix("#") { digits = digits.dropFirst() }
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else { return nil }
        self.init(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    init(resolving color: Color) {
        var environment = EnvironmentValues()
        environment.colorScheme = .dark
        let resolved = color.resolve(in: environment)
        self.init(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
    }

    package var hex: String {
        func channel(_ value: Double) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", channel(red), channel(green), channel(blue))
    }

    package var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }
    package var isLight: Bool { luminance > 0.55 }

    package func mixed(with other: DarvisRGB, _ amount: Double) -> DarvisRGB {
        DarvisRGB(red: red + (other.red - red) * amount, green: green + (other.green - green) * amount,
                  blue: blue + (other.blue - blue) * amount)
    }
}

package enum DarvisCharacterColor {
    package static let storageKey = "darvis.character.color"
    package static let night = DarvisRGB(red: 23 / 255, green: 24 / 255, blue: 32 / 255)
    package static let setting = Setting(storageKey, default: night.hex)
    package static let presets: [(name: String, color: DarvisRGB)] = [
        ("밤", night),
        ("달", DarvisRGB(red: 236 / 255, green: 235 / 255, blue: 244 / 255)),
        ("쪽빛", DarvisRGB(red: 30 / 255, green: 42 / 255, blue: 90 / 255)),
        ("보라", DarvisRGB(red: 74 / 255, green: 58 / 255, blue: 120 / 255))
    ]

    package static func body(_ stored: String) -> DarvisRGB { DarvisRGB(hex: stored) ?? night }

    package static func clash(_ color: DarvisRGB) -> DarvisCharacterState? {
        let (r, g, b) = (color.red, color.green, color.blue)
        let high = max(r, g, b), spread = high - min(r, g, b)
        guard spread >= 0.18, high >= 0.25, spread / high >= 0.4 else { return nil }
        let sector = high == r ? ((g - b) / spread).truncatingRemainder(dividingBy: 6)
            : high == g ? (b - r) / spread + 2 : (r - g) / spread + 4
        let hue = (sector * 60 + 360).truncatingRemainder(dividingBy: 360)
        if hue < 18 || hue > 342 { return .error }
        if hue < 52 { return .needsYou }
        if hue > 95 && hue < 165 { return .done }
        return nil
    }
}

extension DarvisCharacterState {
    package var light: DarvisRGB {
        switch self {
        case .idle: return DarvisCharacterPalette.silver
        case .listening: return DarvisCharacterPalette.listening
        case .speaking: return DarvisCharacterPalette.starlight
        case .thinking: return DarvisCharacterPalette.thinking
        case .needsYou: return DarvisCharacterPalette.corona
        case .error: return DarvisCharacterPalette.errorGlass
        case .done: return DarvisCharacterPalette.doneGreen
        }
    }
}

enum DarvisCharacterPalette {
    static let silver = DarvisRGB(red: 201 / 255, green: 202 / 255, blue: 214 / 255)
    static let starlight = DarvisRGB(red: 243 / 255, green: 242 / 255, blue: 250 / 255)
    static let thinking = DarvisRGB(resolving: DarvisTheme.accentDark)
    static let attention = DarvisRGB(resolving: DarvisTheme.attention(for: .dark))
    static let error = DarvisRGB(resolving: DarvisTheme.error(for: .dark))
    static let success = DarvisRGB(resolving: DarvisTheme.success(for: .dark))
    static let ink = DarvisRGB(red: 7 / 255, green: 8 / 255, blue: 15 / 255)
    static let listening = DarvisRGB(red: 156 / 255, green: 184 / 255, blue: 1)
    static let corona = DarvisRGB(red: 1, green: 182 / 255, blue: 92 / 255)
    static let errorGlass = DarvisRGB(red: 196 / 255, green: 140 / 255, blue: 140 / 255)
    static let doneGreen = DarvisRGB(red: 127 / 255, green: 214 / 255, blue: 155 / 255)
    static let eyeGlow = DarvisRGB(red: 247 / 255, green: 246 / 255, blue: 1)
    static let white = DarvisRGB(red: 1, green: 1, blue: 1)
    static let black = DarvisRGB(red: 0, green: 0, blue: 0)
}

package struct DarvisCharacterPose: Equatable {
    package var glow = DarvisCharacterState.idle.light
    package var glowAlpha = 0.2
    package var eyeOpen = 1.0
    package var eyeWidth = 1.0
    package var eyeHeight = 1.0
    package var eyeY = 0.0
    package var tilt = 0.0
    package var brow = 0.0
    package var smile = 0.0
    package var scale = 1.0
    package var hop = 0.0
    package var voice = 0.0
    package var ring = 0.0
    package var badge = 0.0
    package var badgeState = DarvisCharacterState.idle
    package var gazeX = 0.0
    package var gazeY = 0.0
    package var blink = 1.0
    package var shake = 0.0
    package var squashX = 1.0
    package var squashY = 1.0
    package var followX = 0.0
    package var followY = 0.0
    package var burst: Double?

    package init() {}

    package static func resting(_ state: DarvisCharacterState) -> Self {
        var pose = Self()
        pose.glow = state.light
        pose.badgeState = state
        switch state {
        case .idle: break
        case .listening:
            pose.glowAlpha = 0.5; pose.eyeHeight = 1.18; pose.eyeY = -0.04; pose.scale = 1.08; pose.ring = 1; pose.voice = 1
        case .thinking:
            pose.glowAlpha = 0.5; pose.eyeHeight = 0.92; pose.badge = 1
        case .speaking:
            pose.glowAlpha = 0.42; pose.voice = 0.8; pose.eyeHeight = 0.96; pose.eyeWidth = 1.18
        case .needsYou:
            pose.glowAlpha = 0.78; pose.eyeHeight = 1.22; pose.eyeWidth = 1.05; pose.eyeY = -0.08; pose.badge = 1
        case .error:
            pose.glowAlpha = 0.7; pose.eyeOpen = 0.18; pose.eyeWidth = 1.45; pose.brow = 0.2; pose.tilt = 0.1; pose.hop = 0.05; pose.badge = 1
        case .done:
            pose.glowAlpha = 0.7; pose.smile = 1; pose.tilt = -0.14; pose.badge = 1
        }
        return pose
    }

    package static var settledDone: Self {
        var pose = resting(.idle)
        pose.badge = 1
        pose.badgeState = .done
        return pose
    }

    fileprivate static var blended: [WritableKeyPath<Self, Double>] {
        [\.glowAlpha, \.eyeOpen, \.eyeWidth, \.eyeHeight, \.eyeY, \.tilt, \.brow, \.smile, \.scale, \.hop, \.voice,
         \.ring, \.badge, \.gazeX, \.gazeY, \.blink, \.shake, \.squashX, \.squashY, \.followX, \.followY]
    }
}

package struct DarvisCharacterPoint: Equatable {
    package var angle: Double
    package var amount: Double
    package init(angle: Double, amount: Double = 1) { self.angle = angle; self.amount = amount }
}

package struct DarvisCharacterGaze: Equatable {
    package var x: Double
    package var y: Double
    package var age: Double

    package init(offset: CGSize, age: Double) {
        x = min(1, max(-1, offset.width / 220))
        y = min(1, max(-1, offset.height / 220))
        self.age = age
    }

    var freshness: Double {
        1 - DarvisCharacterMotion.ease((age - DarvisCharacterMotion.gazeHold) / DarvisCharacterMotion.gazeFade)
    }
}

package struct DarvisTilt {
    private var neutral: (roll: Double, pitch: Double)?
    package static let reach = 0.35
    package static let settle = 4.0

    package init() {}

    package mutating func look(roll: Double, pitch: Double, interval: Double) -> CGPoint {
        var rest = neutral ?? (roll, pitch)
        let follow = min(1, interval / Self.settle)
        rest = (rest.roll + (roll - rest.roll) * follow, rest.pitch + (pitch - rest.pitch) * follow)
        neutral = rest
        func clamp(_ value: Double) -> Double { min(1, max(-1, value)) }
        return CGPoint(x: clamp((roll - rest.roll) / Self.reach), y: clamp((pitch - rest.pitch) / Self.reach))
    }
}

package struct DarvisGazeFollow {
    private struct Leg {
        var from: (x: Double, y: Double)
        var to: (x: Double, y: Double)
        var start: Double
    }
    private var legs: [Leg] = []
    private var latest = -Double.infinity

    package init() {}

    package mutating func step(toward target: (x: Double, y: Double), at time: Double, changedAt: Double? = nil)
        -> (eye: (x: Double, y: Double), body: (x: Double, y: Double)) {
        if time >= latest {
            let previous = latest
            latest = time
            if legs.isEmpty {
                legs = [Leg(from: target, to: target, start: time - DarvisCharacterMotion.gazeSettle)]
            } else if let last = legs.last, abs(last.to.x - target.x) > 1e-4 || abs(last.to.y - target.y) > 1e-4 {
                let start = changedAt.map { $0 > previous && $0 <= time ? $0 : time } ?? time
                legs.append(Leg(from: eye(at: start), to: target, start: start))
            }
            while legs.count > 1, legs[1].start <= time - DarvisCharacterMotion.bodyLag { legs.removeFirst() }
        }
        return (eye(at: time), eye(at: time - DarvisCharacterMotion.bodyLag))
    }

    package func eye(at time: Double) -> (x: Double, y: Double) {
        guard let leg = legs.last(where: { $0.start <= time }) ?? legs.first else { return (0, 0) }
        let amount = DarvisCharacterMotion.smooth((time - leg.start) / DarvisCharacterMotion.eyeLead)
        return (leg.from.x + (leg.to.x - leg.from.x) * amount, leg.from.y + (leg.to.y - leg.from.y) * amount)
    }
}

package enum DarvisCharacterMotion {
    package static let hubDuration = 0.16
    package static let doneHold = 4.0
    package static let boostDuration = 1.0
    package static let eyeShapeSwitchDelay = 0.16
    package static let needsYouHopPeriod = 4.0
    package static let blinkPeriod = 3.7
    package static let blinkSteps: [(seconds: Double, lid: Double)] = [(0.125, 0), (0.05, 0), (0.12, 0.5), (0.11, 0), (0.18, 1)]
    package static var blinkLength: Double { blinkSteps.reduce(0) { $0 + $1.seconds } }
    package static let eyeLead = 0.25
    package static let bodyLag = 0.12
    package static var gazeSettle: Double { eyeLead + bodyLag }
    package static let bodyShift = 0.35
    package static let bodyTurn = 6 * Double.pi / 180
    package static let eyeTurn = 0.15
    package static let saccadeStep = 1.9
    package static let saccadeLength = 0.14 * saccadeStep
    package static let hopLength = 0.46
    package static let doneSettle = 1.0
    package static let gazeHold = 3.0
    package static let gazeFade = 0.6
    package static let pokeLength = 0.28
    package static let frameRate = 30.0

    package static func isContinuous(_ state: DarvisCharacterState) -> Bool {
        state == .listening || state == .speaking || state == .thinking
    }

    package static func frameWindows(state: DarvisCharacterState, changedAt: Double, pointerMovedAt: Double?,
                                     pokedAt: Double?, from: Double, to: Double) -> [ClosedRange<Double>] {
        timedWindows(state: state, changedAt: changedAt, pointerMovedAt: pointerMovedAt, pokedAt: pokedAt, from: from, to: to)
            .map(\.range)
    }

    package static let followFrameRate = 15.0

    package static func timedWindows(state: DarvisCharacterState, changedAt: Double, pointerMovedAt: Double?,
                                     pokedAt: Double?, from: Double, to: Double) -> [(range: ClosedRange<Double>, rate: Double)] {
        guard !isContinuous(state) else { return [] }
        var windows: [(range: ClosedRange<Double>, rate: Double)] = [(changedAt...changedAt + boostDuration, frameRate)]
        if state == .done { windows.append((changedAt...changedAt + hubDuration + doneHold + doneSettle, frameRate)) }
        func repeating(every period: Double, for length: Double, offset: Double = 0, rate: Double = frameRate) {
            var index = floor((from - length - offset) / period)
            while index * period + offset <= to {
                let start = index * period + offset
                windows.append((start...start + length, rate))
                index += 1
            }
        }
        let shut = blinkSteps[0].seconds, hold = blinkSteps[1].seconds
        repeating(every: blinkPeriod, for: shut)
        repeating(every: blinkPeriod, for: blinkLength - shut - hold, offset: shut + hold)
        let settle = gazeSettle + 1 / followFrameRate
        if state == .needsYou { repeating(every: needsYouHopPeriod, for: hopLength) }
        else { repeating(every: saccadeStep, for: max(saccadeLength, gazeSettle), rate: followFrameRate) }
        if let pointerMovedAt {
            windows.append((pointerMovedAt...pointerMovedAt + settle, followFrameRate))
            windows.append((pointerMovedAt + gazeHold...pointerMovedAt + gazeHold + gazeFade + settle, followFrameRate))
        }
        if let pokedAt { windows.append((pokedAt...pokedAt + pokeLength, frameRate)) }
        return windows.filter { $0.range.upperBound >= from && $0.range.lowerBound <= to }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    package static func nextFrame(after time: Double, state: DarvisCharacterState, changedAt: Double,
                                  pointerMovedAt: Double?, pokedAt: Double?) -> Double? {
        let longest = hubDuration + doneHold + doneSettle
        let windows = timedWindows(state: state, changedAt: changedAt, pointerMovedAt: pointerMovedAt, pokedAt: pokedAt,
                                   from: time - longest, to: time + blinkPeriod + longest)
        let fastest = windows.filter { $0.range.lowerBound <= time && $0.range.upperBound > time }.map(\.rate).max() ?? 0
        var best: Double?
        for (window, rate) in windows where window.upperBound > time && (window.lowerBound > time || rate >= fastest) {
            let step = time < window.lowerBound ? 1 : floor((time - window.lowerBound) * rate + 1e-6) + 1
            let next = min(window.lowerBound + step / rate, window.upperBound)
            if best.map({ next < $0 }) ?? true { best = next }
        }
        return best
    }

    package static func transition(from previous: DarvisCharacterPose, to state: DarvisCharacterState,
                                   elapsed: Double) -> DarvisCharacterPose {
        var hub = DarvisCharacterPose()
        hub.glow = previous.glow
        hub.glowAlpha = 0.3
        hub.badgeState = previous.badgeState
        guard elapsed >= hubDuration else { return blend(previous, hub, ease(elapsed / hubDuration)) }
        let seconds = elapsed - hubDuration
        var pose: DarvisCharacterPose
        if state == .done && seconds > doneHold {
            let smiling = spring(from: hub, to: .resting(.done), seconds: doneHold)
            pose = spring(from: smiling, to: .settledDone, seconds: seconds - doneHold)
            pose.glow = approach(approach(previous.glow, DarvisCharacterState.done.light, doneHold),
                                 DarvisCharacterPose.settledDone.glow, seconds - doneHold)
        } else {
            pose = spring(from: hub, to: .resting(state), seconds: seconds)
            pose.glow = approach(previous.glow, state.light, seconds)
        }
        pose.badgeState = state
        return pose
    }

    package static func frame(from previous: DarvisCharacterPose, to state: DarvisCharacterState, elapsed: Double,
                              time: Double, gaze: DarvisCharacterGaze? = nil, pokeElapsed: Double? = nil,
                              reduceMotion: Bool = false) -> DarvisCharacterPose {
        if reduceMotion { return .resting(state) }
        var pose = compose(from: previous, to: state, elapsed: elapsed, time: time, gaze: gaze, pokeElapsed: pokeElapsed,
                           saccadeTargets: false)
        lean(&pose, toward: (pose.gazeX, pose.gazeY))
        return pose
    }

    package static func frame(from previous: DarvisCharacterPose, to state: DarvisCharacterState, elapsed: Double,
                              time: Double, gaze: DarvisCharacterGaze? = nil, pokeElapsed: Double? = nil,
                              reduceMotion: Bool = false, follower: inout DarvisGazeFollow) -> DarvisCharacterPose {
        if reduceMotion { return .resting(state) }
        var pose = compose(from: previous, to: state, elapsed: elapsed, time: time, gaze: gaze, pokeElapsed: pokeElapsed,
                           saccadeTargets: true)
        let followed = follower.step(toward: (pose.gazeX, pose.gazeY), at: time,
                                     changedAt: floor(time / saccadeStep) * saccadeStep)
        pose.gazeX = followed.eye.x
        pose.gazeY = followed.eye.y
        lean(&pose, toward: followed.body)
        return pose
    }

    private static func lean(_ pose: inout DarvisCharacterPose, toward body: (x: Double, y: Double)) {
        pose.followX = min(1, max(-1, body.x))
        pose.followY = min(1, max(-1, body.y))
        pose.tilt += pose.followX * bodyTurn
    }

    package static func eyeScales(gazeX: Double, pointAmount: Double = 0) -> (left: Double, right: Double) {
        let turn = eyeTurn * min(1, max(-1, gazeX)) * (1 - min(1, max(0, pointAmount)))
        return (1 - turn, 1 + turn)
    }

    package static func blinkLid(_ phase: Double) -> Double {
        guard phase > 0, phase < blinkLength else { return 1 }
        var start = 0.0, from = 1.0
        for step in blinkSteps {
            if phase < start + step.seconds {
                let x = (phase - start) / step.seconds
                return from + (step.lid - from) * (0.5 - 0.5 * cos(.pi * x))
            }
            start += step.seconds
            from = step.lid
        }
        return 1
    }

    private static func compose(from previous: DarvisCharacterPose, to state: DarvisCharacterState, elapsed: Double,
                                time: Double, gaze: DarvisCharacterGaze?, pokeElapsed: Double?,
                                saccadeTargets: Bool) -> DarvisCharacterPose {
        var pose = transition(from: previous, to: state, elapsed: elapsed)
        let entry = elapsed - hubDuration
        if entry >= 0 {
            loop(&pose, state: state, entry: entry, time: time, gaze: gaze, saccadeTargets: saccadeTargets)
            enter(&pose, state: state, seconds: entry)
        }
        if let pokeElapsed {
            let squash = bump(pokeElapsed, 0, pokeLength)
            pose.squashY *= 1 - 0.2 * squash
            pose.squashX *= 1 + 0.14 * squash
            pose.eyeHeight *= 1 + 0.35 * squash
            pose.eyeY -= 0.05 * squash
        }
        return pose
    }

    private static func loop(_ pose: inout DarvisCharacterPose, state: DarvisCharacterState, entry: Double,
                             time t: Double, gaze: DarvisCharacterGaze?, saccadeTargets: Bool) {
        let amount = ease(entry / 0.25)
        let settled = state == .done ? ease((entry - doneHold) / 0.6) : 0
        let blink = blinkLid(t.truncatingRemainder(dividingBy: blinkPeriod))
        pose.blink *= 1 + (blink - 1) * amount
        if isContinuous(state) { pose.scale *= 1 + 0.016 * sin(t * 1.6) * amount }
        var look = saccadeTargets ? saccadeTarget(t) : saccade(t)
        let voice = 0.3 + 0.7 * abs(sin(t * 7.1) * sin(t * 2.3 + 1))
        var follow = 1.0
        switch state {
        case .idle: break
        case .listening:
            pose.voice *= 1 + (voice - 1) * amount
            pose.scale += 0.03 * voice * amount
            look = (look.x * 0.25, -0.05); follow = 0.6
        case .thinking:
            look = (0.5 + sin(t * 1.5) * 0.2, -0.6); follow = 0
            pose.tilt += sin(t * 1.5) * 0.05 * amount
        case .speaking:
            pose.voice *= 1 + (voice - 1) * amount
            pose.scale *= 1 + 0.05 * voice * amount
            pose.eyeHeight *= 1 - 0.14 * voice * amount
            look = (look.x * 0.3, 0.05); follow = 0.5
        case .needsYou:
            let phase = t.truncatingRemainder(dividingBy: needsYouHopPeriod)
            pose.hop -= (bump(phase, 0, 0.22) + bump(phase, 0.26, 0.2)) * 0.16 * amount
            pose.glowAlpha *= 1 + 0.18 * bump(phase, 0, hopLength) * amount
            look = (0, 0); follow = 0.3
        case .error:
            look = (look.x * 0.2, 0.55); follow = 0.15
        case .done:
            pose.hop -= 0.03 * sin(t * 2.2) * amount * (1 - settled)
            look = (look.x * (0.3 + 0.7 * settled), -0.1 + (look.y + 0.1) * settled)
            follow = 0.6 + 0.4 * settled
        }
        if let gaze {
            let weight = follow * gaze.freshness
            look = (look.x + (gaze.x - look.x) * weight, look.y + (gaze.y - look.y) * weight)
        }
        pose.gazeX += look.x * amount
        pose.gazeY += look.y * amount
    }

    private static func enter(_ pose: inout DarvisCharacterPose, state: DarvisCharacterState, seconds d: Double) {
        switch state {
        case .done:
            pose.hop -= 0.34 * bump(d, 0, 0.42)
            if d < 0.7 { pose.burst = d }
        case .error: pose.shake += sin(d * 46) * exp(-d * 7) * 0.14
        case .needsYou: pose.hop -= 0.22 * bump(d, 0, 0.3)
        case .listening: pose.scale += 0.1 * bump(d, 0, 0.3)
        case .idle, .thinking, .speaking: break
        }
    }

    private static func blend(_ from: DarvisCharacterPose, _ to: DarvisCharacterPose, _ amount: Double) -> DarvisCharacterPose {
        var pose = to
        for key in DarvisCharacterPose.blended { pose[keyPath: key] = from[keyPath: key] + (to[keyPath: key] - from[keyPath: key]) * amount }
        pose.glow = from.glow
        pose.badgeState = from.badgeState
        return pose
    }

    private static func spring(from: DarvisCharacterPose, to: DarvisCharacterPose, seconds t: Double) -> DarvisCharacterPose {
        let decay = 12.0, frequency = 66.0.squareRoot()
        let remainder = exp(-decay * t) * (cos(frequency * t) + decay / frequency * sin(frequency * t))
        var pose = to
        for key in DarvisCharacterPose.blended { pose[keyPath: key] = to[keyPath: key] + (from[keyPath: key] - to[keyPath: key]) * remainder }
        return pose
    }

    private static func approach(_ from: DarvisRGB, _ to: DarvisRGB, _ seconds: Double) -> DarvisRGB {
        from.mixed(with: to, 1 - exp(-9 * seconds))
    }

    private static func saccade(_ t: Double) -> (x: Double, y: Double) {
        let u = t / saccadeStep, k = floor(u)
        let step = ease((u - k) * saccadeStep / saccadeLength)
        let from = (hash(k - 1, 0) * 2 - 1, hash(k - 0.63, 0) * 0.7 - 0.35)
        let to = (hash(k, 0) * 2 - 1, hash(k + 0.37, 0) * 0.7 - 0.35)
        return ((from.0 + (to.0 - from.0) * step) * 0.75, from.1 + (to.1 - from.1) * step)
    }

    private static func saccadeTarget(_ t: Double) -> (x: Double, y: Double) {
        let k = floor(t / saccadeStep)
        return ((hash(k, 0) * 2 - 1) * 0.75, hash(k + 0.37, 0) * 0.7 - 0.35)
    }

    static func hash(_ n: Double, _ seed: Double) -> Double {
        let x = sin(n * 127.1 + seed * 311.7) * 43758.5453
        return x - floor(x)
    }

    static func ease(_ x: Double) -> Double { 1 - pow(1 - min(1, max(0, x)), 3) }
    package static func smooth(_ x: Double) -> Double { let x = min(1, max(0, x)); return x * x * (3 - 2 * x) }

    private static func bump(_ x: Double, _ start: Double, _ length: Double) -> Double {
        x > start && x < start + length ? sin(.pi * (x - start) / length) : 0
    }
}
