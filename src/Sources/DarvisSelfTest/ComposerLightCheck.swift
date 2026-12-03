import Foundation
import DarvisUI

func composerLightCheck() throws {
    setbuf(stdout, nil)
    let start = Date(timeIntervalSinceReferenceDate: 1_000)
    func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    let idle = EffectPresence(active: false)
    try require(!idle.mounted && idle.fade.value(at: start) == 0, "idle: nothing mounted, fade 0")

    var beam = EffectPresence(active: false)
    beam.set(active: true, at: start)
    try require(beam.mounted, "working: the beam mounts at once")
    let fadeIn = [0, 0.15, 0.3, 0.45, 0.6].map { beam.fade.value(at: at($0)) }
    try require(fadeIn.first == 0 && fadeIn.last == 1, "fade in starts at 0 and reaches 1 at 0.6 s (\(fadeIn))")
    try require(zip(fadeIn, fadeIn.dropFirst()).allSatisfy { $0 < $1 }, "fade in rises the whole way (\(fadeIn))")
    try require(beam.fade.value(at: at(0.3)) > 0.2 && beam.fade.value(at: at(0.3)) < 0.8, "fade in is halfway near 0.3 s")

    beam.set(active: false, at: at(2))
    let fadeOut = [0, 0.125, 0.25, 0.375, 0.5].map { beam.fade.value(at: at(2 + $0)) }
    try require(fadeOut.first == 1 && fadeOut.last == 0, "fade out starts at 1 and reaches 0 at 0.5 s (\(fadeOut))")
    try require(zip(fadeOut, fadeOut.dropFirst()).allSatisfy { $0 > $1 }, "fade out falls the whole way (\(fadeOut))")
    beam.settle(at: at(2.3))
    try require(beam.mounted, "still mounted while fading out")
    beam.settle(at: at(2.52))
    try require(!beam.mounted, "unmounted once the fade out ended")

    var again = EffectPresence(active: true)
    again.set(active: false, at: start)
    let midway = again.fade.value(at: at(0.25))
    again.set(active: true, at: at(0.25))
    again.settle(at: at(0.6))
    try require(again.mounted && abs(again.fade.value(at: at(0.25)) - midway) < 1e-9, "switched back on: stays mounted, no jump")

    let rendered = EffectPresence(active: true)
    try require(rendered.mounted && rendered.fade.value(at: start) == 1, "a view that starts active draws at once")

    let angles = [1.3, 2.1].map(ComposerLightMath.beamAngle(at:))
    try require(abs(ComposerLightMath.beamAngle(at: 1.3 + ComposerLightMath.beamPeriod) - angles[0]) < 1e-6, "the beam repeats every period")
    try require(abs(angles[1] - angles[0] - 0.8 / ComposerLightMath.beamPeriod * 360) < 1e-6, "the beam turns clockwise at a steady speed")
    try require(ComposerLightMath.beamWindow(offset: 0) == 1 && ComposerLightMath.beamWindow(offset: 180) == 0, "the window lights one side only")

    let silent = ComposerLightMath.glowFrame(level: 0, width: 472, height: 86)
    let soft = ComposerLightMath.glowFrame(level: 0.3, width: 472, height: 86)
    let loud = ComposerLightMath.glowFrame(level: 0.75, width: 472, height: 86)
    try require(!silent.isVisible && silent.intensity == 0, "level 0: no glow")
    try require(soft.isVisible && loud.intensity > soft.intensity, "louder is brighter (\(soft.intensity) → \(loud.intensity))")
    try require(loud.crest > soft.crest && loud.reach > soft.reach, "louder rises higher and reaches wider")

    func crests(_ signal: [Double]) -> [Double] {
        var followed = 0.0
        return signal.map { raw in
            followed = ComposerLightMath.followLevel(current: followed, target: ComposerLightMath.shapedLevel(raw), elapsed: 1.0 / 60)
            return ComposerLightMath.glowFrame(level: ComposerLightMath.heldLevel(shaped: followed), width: 472, height: 86).crest
        }
    }
    let settled = loud.crest
    try require(abs(ComposerLightMath.heldLevel(shaped: ComposerLightMath.shapedLevel(0.75)) - 0.75) < 1e-9,
                "a held level reads back as itself")

    let burst = crests(Array(repeating: 0.75, count: 6) + Array(repeating: 0, count: 120))
    let burstPeak = burst.max() ?? 0
    try require(burstPeak > 2.5 && burstPeak < 5.5, "a 100 ms word lifts the crest about 4 pt (\(burstPeak))")
    try require(burst[36] < burstPeak && burst[125] < 1, "and the light sinks back over the next second (\(burst[36]), \(burst[125]))")

    let held = crests(Array(repeating: 0.75, count: 180))
    try require(held[17] > 0.35 * settled && held[17] < 0.55 * settled, "0.3 s in: under half way (\(held[17]) of \(settled))")
    try require(held[59] > 0.9 * settled && abs(held[179] - settled) < 0.05, "1 s in: nearly full; 3 s in: full (\(held[59]), \(held[179]))")

    let first = ComposerLightMath.glowFrame(level: 0.75, width: 472, height: 86)
    let second = ComposerLightMath.glowFrame(level: 0.75, width: 472, height: 86)
    try require(first == second && ComposerLightMath.beamAngle(at: 1.3) == angles[0], "a frozen moment draws the same frame twice")

    print("composer light: mount, fades, beam turn and glow level checks passed")
}
