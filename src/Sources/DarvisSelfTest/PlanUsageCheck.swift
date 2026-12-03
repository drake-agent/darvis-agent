import Foundation
import DarvisCore
import DarvisHost

func planUsageCheck() async throws {
    let now = Date(timeIntervalSince1970: 1_795_000_000)

    let codexReply = """
    {"ordinaryUsageAllowed":false,"rateLimits":{"limitId":"codex","primary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1795621775},"secondary":null},
     "rateLimitsByLimitId":{"codex":{"limitId":"codex","limitName":null,"primary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1795621775},
       "secondary":{"usedPercent":41,"windowDurationMins":300,"resetsAt":1795003600}},
       "codex_other":{"limitId":"codex_other","limitName":"GPT-6","primary":{"usedPercent":"7","windowDurationMins":300,"resetsAt":null}}}}
    """
    let codexJSON = try JSONSerialization.jsonObject(with: Data(codexReply.utf8)) as! [String: Any]
    let codex = try need(UsageParse.codex(codexJSON, now: now), "P1 codex parses")
    try require(codex.agent == .codex && codex.windows.count == 3, "P1 three codex windows")
    let weekly = try need(codex.windows.first { $0.id == "codex.primary" }, "P1 primary")
    try require(weekly.usedPercent == 100 && weekly.minutes == 10_080 && weekly.title == "주간"
                && weekly.resetsAt == Date(timeIntervalSince1970: 1_795_621_775), "P1 weekly window fields")
    try require(codex.windows.contains { $0.id == "codex.secondary" && $0.title == "5시간" && $0.usedPercent == 41 }, "P1 5-hour window")
    try require(codex.windows.contains { $0.scope == "GPT-6" && $0.title == "5시간 GPT-6" && $0.resetsAt == nil }, "P1 named bucket keeps its name")
    let single = try JSONSerialization.jsonObject(with: Data(#"{"rateLimits":{"primary":{"usedPercent":12,"windowDurationMins":300}}}"#.utf8)) as! [String: Any]
    try require(UsageParse.codex(single, now: now)?.windows.first?.usedPercent == 12, "P1 single-bucket fallback")
    try require(UsageParse.codex(["rateLimits": ["primary": ["usedPercent": true]]], now: now) == nil, "P1 a boolean percent is dropped")
    try require(UsageParse.codex([:], now: now) == nil, "P1 nothing usable: nil")
    let bad = try JSONSerialization.jsonObject(with: Data(#"{"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":90,"windowDurationMins":"nan","resetsAt":"inf"},"secondary":{"usedPercent":1e30,"windowDurationMins":1e300,"resetsAt":1e300}}}}"#.utf8)) as! [String: Any]
    let badRead = try need(UsageParse.codex(bad, now: now), "P1 bad numbers parse")
    try require(badRead.windows.count == 1 && badRead.windows[0].minutes == nil && badRead.windows[0].resetsAt == nil, "P1 nan/inf fields dropped, 1e30 window dropped")
    try require(UsageGauge.percentText(.infinity) == "?%" && UsageGauge.percentText(1e30) == "1000%"
                && UsageGauge.resetText(Date.distantFuture, now: now) == "400일 뒤", "P1 display never traps")
    print("PASS P1 codex parse")

    let claudeReply = """
    {"subscription_type":"max","rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":83.5,"resets_at":"2026-11-19T22:00:00.488944+00:00"},
     "seven_day":{"utilization":1,"resets_at":"2026-11-29T14:00:00Z"},"seven_day_opus":null,"seven_day_sonnet":{"utilization":null,"resets_at":null},"tangelo":null}}
    """
    let claudeJSON = try JSONSerialization.jsonObject(with: Data(claudeReply.utf8)) as! [String: Any]
    let claude = try need(UsageParse.claude(claudeJSON, now: now), "P2 claude parses")
    try require(claude.windows.map(\.id) == ["five_hour", "seven_day"], "P2 null and unknown windows dropped")
    let fiveHour = claude.windows[0]
    try require(fiveHour.usedPercent == 83.5 && fiveHour.title == "5시간", "P2 five-hour fields")
    try require(abs((fiveHour.resetsAt?.timeIntervalSince1970 ?? 0) - 1_795_125_600.488) < 0.01, "P2 microsecond ISO date")
    try require(claude.windows[1].resetsAt == Date(timeIntervalSince1970: 1_795_960_800), "P2 plain ISO date")
    try require(UsageParse.claude(["rate_limits_available": false, "rate_limits": NSNull()], now: now) == nil, "P2 API-key login: nil")
    print("PASS P2 claude parse")

    func reading(_ agent: UsageAgent, _ percent: Double, resetIn: TimeInterval?, minutes: Int = 10_080, readAgo: TimeInterval = 0) -> UsageReading {
        UsageReading(agent: agent, windows: [UsageWindow(id: "w", minutes: minutes, usedPercent: percent,
                                                         resetsAt: resetIn.map { now.addingTimeInterval($0) })],
                     readAt: now.addingTimeInterval(-readAgo))
    }
    let two = PlanUsageSnapshot(readings: [reading(.claude, 81, resetIn: 50 * 60, minutes: 300), reading(.codex, 82, resetIn: 3 * 3600)])
    let alert = try need(UsageGauge.alert(two, now: now), "P3 alert")
    try require(alert.agent == .codex && alert.line == "Codex 82% 사용 · 3시간 뒤 리셋" && !alert.isFull, "P3 codex line: \(alert.line)")
    try require(UsageGauge.alert(PlanUsageSnapshot(readings: [reading(.claude, 79.4, resetIn: 600)]), now: now) == nil, "P3 79% shows nothing")
    let full = try need(UsageGauge.alert(PlanUsageSnapshot(readings: [reading(.claude, 100, resetIn: 2 * 86_400 + 10)]), now: now), "P3 full")
    try require(full.line == "Claude 100% 사용 · 2일 뒤 리셋" && full.isFull, "P3 full line: \(full.line)")
    try require(UsageGauge.alert(PlanUsageSnapshot(readings: [reading(.claude, 90, resetIn: 90)]), now: now)?.line == "Claude 90% 사용 · 2분 뒤 리셋",
                "P3 minutes")
    try require(UsageGauge.alert(.empty, now: now) == nil, "P3 empty")
    print("PASS P3 notch line")

    let stale = PlanUsageSnapshot(readings: [reading(.codex, 99, resetIn: 3600, readAgo: 31 * 60)])
    try require(stale.readings[0].isStale(at: now) && UsageGauge.alert(stale, now: now) == nil
                && UsageGauge.skipReason(stale, agent: .codex, now: now) == nil, "P4 stale read is ignored")
    let fresh = PlanUsageSnapshot(readings: [reading(.codex, 99, resetIn: 3600, readAgo: 29 * 60)])
    try require(UsageGauge.alert(fresh, now: now) != nil, "P4 29 minutes old still counts")
    let reset = PlanUsageSnapshot(readings: [reading(.codex, 100, resetIn: -1)])
    try require(UsageGauge.alert(reset, now: now) == nil && UsageGauge.skipReason(reset, agent: .codex, now: now) == nil
                && reset.readings[0].windows[0].hasReset(at: now), "P4 a reset window is ignored")
    print("PASS P4 stale and reset")

    let submitted = Counter()
    let host = RoutineHost(submit: { _, _ in submitted.add(); throw DarvisError.invalidRequest }, cancel: { _ in }, record: { _ in nil },
                           changes: { AsyncStream { $0.finish() } }, allowedProjects: { [] })
    let agentRoutine = Routine(title: "점검", schedule: .daily(hour: 9, minute: 0), action: .agent(prompt: "check", projectPath: "/tmp"), createdAt: now)
    let atLimit = PlanUsageSnapshot(readings: [reading(.codex, 96, resetIn: 3 * 3600), reading(.claude, 100, resetIn: 3600)])
    let skipped = await RoutineExecutor(host: host, usage: { atLimit }, now: { now }).run(agentRoutine) { _ in }
    try require(skipped.outcome == .skippedLimit && skipped.text == "Codex 주간 96% · 3시간 뒤 리셋" && submitted.value == 0,
                "P5 codex at limit skips: \(skipped.outcome) \(skipped.text)")
    try require(RoutineOutcome.skippedLimit.title == "건너뜀(한도)" && !RoutineOutcome.skippedLimit.isProblem, "P5 outcome title")
    let below = PlanUsageSnapshot(readings: [reading(.codex, 94, resetIn: 3600)])
    let ran = await RoutineExecutor(host: host, usage: { below }, now: { now }).run(agentRoutine) { _ in }
    try require(ran.outcome == .failed && submitted.value == 1, "P5 94% runs (submitted)")
    let staleRun = await RoutineExecutor(host: host, usage: { stale }, now: { now }).run(agentRoutine) { _ in }
    try require(staleRun.outcome == .failed && submitted.value == 2, "P5 a stale read never skips")
    let remind = Routine(title: "알림", schedule: .daily(hour: 9, minute: 0), action: .remind(text: "물"), createdAt: now)
    try require(await RoutineExecutor(host: host, usage: { atLimit }, now: { now }).run(remind) { _ in }.outcome == .ok, "P5 a reminder never skips")
    let roundTrip = try JSONDecoder().decode(RoutineOutcome.self, from: JSONEncoder().encode(RoutineOutcome.skippedLimit))
    try require(roundTrip == .skippedLimit, "P5 outcome stored")
    let row = RoutineRun(routineID: UUID(), routineTitle: "점검", scheduledFor: now, startedAt: now, endedAt: now, outcome: .skippedLimit,
                         detail: "Codex 주간 96%")
    let rowData = try JSONEncoder().encode(row)
    let rowJSON = try JSONSerialization.jsonObject(with: rowData) as! [String: Any]
    try require(rowJSON["outcome"] as? String == "skippedOverlap" && rowJSON["limitSkip"] as? Bool == true, "P5 old-app-readable row")
    try require(try JSONDecoder().decode(RoutineRun.self, from: rowData) == row, "P5 row reads back as skippedLimit")
    var plain = row; plain.outcome = .ok
    let plainJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as! [String: Any]
    try require(plainJSON["limitSkip"] == nil && plainJSON["outcome"] as? String == "ok", "P5 other rows unchanged")
    print("PASS P5 routine skip")

    let answers = ProbeAnswers()
    let changes = Counter()
    let clock = Clock(now)
    let reader = UsageReader(probe: { agent in await answers.answer(agent) }, minimumGap: 60) { _ in changes.add() }
    await answers.set(.codex, reading(.codex, 50, resetIn: 3600))
    await answers.set(.claude, reading(.claude, 20, resetIn: 3600))
    await reader.refresh(now: { clock.value })
    var current = await reader.current
    try require(current.readings.map(\.agent) == [.claude, .codex] && changes.value == 1, "P6 both read")
    await answers.set(.codex, nil)
    await answers.set(.claude, reading(.claude, 30, resetIn: 3600))
    await reader.refresh(now: { clock.value.addingTimeInterval(30) })
    try require(await reader.current == current && changes.value == 1, "P6 within the gap: no read")
    clock.advance(61)
    await reader.refresh(now: { clock.value })
    current = await reader.current
    try require(current.reading(.codex)?.windows.first?.usedPercent == 50 && current.reading(.claude)?.windows.first?.usedPercent == 30
                && changes.value == 2, "P6 codex failed: kept; claude updated")
    let wire = try JSONDecoder().decode(HostReply.self, from: JSONEncoder().encode(HostReply.usage(current)))
    guard case .usage(let back) = wire, back == current else { throw CheckError.failed("P6 usage reply round trip") }
    _ = try JSONDecoder().decode(HostCall.self, from: JSONEncoder().encode(HostCall.usage))
    print("PASS P6 reader")

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-plan-usage-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func script(_ name: String, _ body: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try ("#!/bin/sh\n" + body).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
    let fakeCodex = try script("codex", """
    read a; echo '{"id":1,"result":{}}'; read b; read c
    case "$c" in *account/rateLimits/read*) echo '{"method":"account/rateLimits/updated","params":{}}'; echo '{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":88,"windowDurationMins":300,"resetsAt":1795003600}}}}';; esac
    sleep 30
    """)
    let fakeClaude = try script("claude", """
    read a
    case "$a" in *get_usage*) echo 'noise'; echo '{"type":"control_response","response":{"subtype":"success","request_id":"darvis-usage","response":{"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":12,"resets_at":"2026-11-19T22:00:00Z"}}}}}';; esac
    sleep 30
    """)
    let started = ContinuousClock.now
    async let codexRead = UsageProbes.codex(fakeCodex, now: { now })
    async let claudeRead = UsageProbes.claude(fakeClaude, now: { now })
    let (pipedCodex, pipedClaude) = await (codexRead, claudeRead)
    try require(pipedCodex?.windows.first?.usedPercent == 88 && pipedCodex?.windows.first?.title == "5시간", "P7 codex over the pipe")
    try require(pipedClaude?.windows.first?.usedPercent == 12, "P7 claude over the pipe")
    try require(ContinuousClock.now - started < .seconds(10), "P7 the children are stopped, not waited out")
    let silent = try script("silent", "exit 0\n")
    try require(await UsageProbes.claude(silent, now: { now }) == nil, "P7 a CLI that says nothing: nil")
    try require(await UsageProbes.codex(folder.appendingPathComponent("missing"), now: { now }) == nil, "P7 a missing CLI: nil")
    print("PASS P7 pipe exchange")
    print("PLAN-USAGE PASS 7/7")
}

private func need<T>(_ value: T?, _ label: String) throws -> T {
    guard let value else { throw CheckError.failed(label) }
    return value
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
    var value: Date { lock.withLock { date } }
}

private actor ProbeAnswers {
    private var answers: [UsageAgent: UsageReading] = [:]
    func set(_ agent: UsageAgent, _ reading: UsageReading?) { answers[agent] = reading }
    func answer(_ agent: UsageAgent) -> UsageReading? { answers[agent] }
}
