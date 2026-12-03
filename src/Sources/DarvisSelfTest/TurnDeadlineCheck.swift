import Foundation
import DarvisHost

func turnDeadlineCheck() throws {
    let t0 = ContinuousClock.now
    var clock = TurnDeadline()
    try require(clock.start(150, now: t0) == 150 && clock.state == .running(end: t0 + .seconds(150)), "a turn starts its clock")
    try require(clock.pause(now: t0 + .seconds(100)) && clock.state == .paused(remaining: 50), "a confirmation stops the clock")
    try require(!clock.pause(now: t0 + .seconds(120)) && clock.state == .paused(remaining: 50), "a second confirmation keeps the first pause")
    try require(clock.extend(to: 240, now: t0 + .seconds(130)) == nil && clock.state == .paused(remaining: 240),
                "screen work while paused keeps the longer time for the resume")
    try require(clock.resume(now: t0 + .seconds(200)) == 240 && clock.state == .running(end: t0 + .seconds(440)), "the resume gives the time back")
    try require(clock.resume(now: t0 + .seconds(210)) == nil, "a resume without a pause changes nothing")
    try require(clock.extend(to: 100, now: t0 + .seconds(210)) == nil, "a shorter extension leaves a longer clock")
    try require(clock.extend(to: 300, now: t0 + .seconds(210)) == 300, "a longer extension reschedules")

    _ = clock.start(10, now: t0)
    _ = clock.pause(now: t0 + .seconds(9))
    try require(clock.resume(now: t0 + .seconds(60)) == 20, "a resume has a 20 s floor")

    _ = clock.start(150, now: t0)
    _ = clock.pause(now: t0 + .seconds(5))
    clock.clear()
    try require(clock.state == .none, "the turn's end clears a paused clock")
    try require(clock.start(150, now: t0 + .seconds(300)) == 150, "the next turn starts fresh")
    try require(clock.extend(to: 240, now: t0 + .seconds(310)) == 240 && clock.state == .running(end: t0 + .seconds(550)),
                "the next turn's screen work gets the longer time")
    try require(clock.pause(now: t0 + .seconds(320)) && clock.state == .paused(remaining: 230), "the next turn's confirmation pauses its clock")
    _ = clock.start(150, now: t0)
    try require(clock.pause(now: t0 + .seconds(50)) && clock.resume(floor: 0, now: t0 + .seconds(60)) == 100,
                "a pause 50 s into a 150 s turn keeps 100 s")
    let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../DarvisHost/TurnDeadline.swift").standardized, encoding: .utf8)
    try require(!source.contains("Date"), "the turn clock reads no Date")
    print("TURN_DEADLINE_OK: pause, nested pause, extend while paused, resume floor, cleared at turn end, next turn fresh")
}
