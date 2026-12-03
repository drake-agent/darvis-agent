import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func claudeFailureReasonCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-claude-reasons-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fixture.py")
        try Data(claudeFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [root], claudeExecutable: script,
                              approvalDirectory: root.appendingPathComponent("store"), keepGoing: false)
        func run(_ prompt: String) async throws -> TaskRecord {
            let task = try await host.submit(claudeRequest(prompt, project: root))
            return try await waitClaude(task.id, client: host, attempts: 1500)
        }

        let limited = try await run("rate-limit")
        let resetText = try String(contentsOf: root.appendingPathComponent("rate-limit.reset"), encoding: .utf8)
        let reset = Date(timeIntervalSince1970: try need(Double(resetText.trimmingCharacters(in: .whitespacesAndNewlines)), "reset written"))
        print("claude rate-limit: \(limited.status) error=\(limited.error ?? "nil") resetAt=\(limited.usageLimitResetAt.map { "\($0.timeIntervalSince1970)" } ?? "nil")")
        try require(limited.status == .failed && limited.usageLimitResetAt == reset, "the limit stop keeps Claude Code's resetsAt on the task")
        try require(limited.error == UsageLimitStop.line(.claude, resetsAt: reset) && limited.error?.hasPrefix("Claude 사용 한도 도달 · ") == true
                    && limited.error?.hasSuffix(" 리셋") == true, "the limit stop names when it resets")
        print("PASS: Claude usage limit stop names its reset and keeps it as data")

        let words = try await run("limit-words")
        try require(words.status == .failed && words.error == "Claude 사용 한도 도달" && words.usageLimitResetAt == nil,
                    "a limit said only in words is still a limit stop, with no reset time: \(words.error ?? "nil")")
        let recovered = try await run("limit-recovered")
        try require(recovered.status == .failed && recovered.usageLimitResetAt == nil && recovered.error == "Claude Code 작업 실패 · Tool crashed",
                    "an allowed event after a refusal clears it: \(recovered.error ?? "nil")")
        print("PASS: a limit in words only, and a refusal later allowed, are told apart")

        for prompt in ["server-throttle", "throttle-words"] {
            let throttled = try await run(prompt)
            try require(throttled.status == .failed && throttled.usageLimitResetAt == nil && throttled.error == "Claude 서버 요청 제한 · 잠시 뒤 다시",
                        "\(prompt): a server throttle (not your usage limit) is not a plan limit stop: \(throttled.error ?? "nil")")
        }
        print("PASS: a server throttle is told apart from the plan limit")
        let auth = try await run("result-auth")
        try require(auth.status == .failed && auth.error?.contains("로그인") == true && auth.usageLimitResetAt == nil,
                    "a login failure in the result says to log in: \(auth.error ?? "nil")")
        let errorsAuth = try await run("errors-auth")
        try require(errorsAuth.status == .failed && errorsAuth.error?.contains("로그인") == true,
                    "an error_during_execution result's `errors` words are read: \(errorsAuth.error ?? "nil")")
        let generic = try await run("generic-error")
        print("claude generic: \(generic.error ?? "nil")")
        try require(generic.status == .failed && generic.error?.hasPrefix("Claude Code 작업 실패 · API Error: 500 upstream broke near") == true
                    && generic.error?.contains("FAKEFAKE") == false && generic.error?.contains("second line") == false,
                    "any other failure shows the CLI's first line, secrets cut")
        print("PASS: login and other failures say why")

        let big = try await run("big-run")
        try require(big.status == .completed && big.result == "FINAL big-run", "a 6 MB run of normal lines completes: \(big.status) \(big.error ?? "")")
        let oversize = try await run("oversize-line")
        try require(oversize.status == .failed && oversize.result == nil && oversize.error?.contains("한 줄이 너무 커서") == true,
                    "one line past \(ClaudeSession.lineLimit) bytes stops the run: \(oversize.status) \(oversize.error ?? "")")
        print("PASS: a long run survives; one oversize line still stops it")

        let now = Date()
        let params: [String: Any] = ["rateLimits": [
            "primary": ["usedPercent": 100, "windowDurationMins": 300, "resetsAt": now.timeIntervalSince1970 + 1800],
            "secondary": ["usedPercent": 40, "windowDurationMins": 10080, "resetsAt": now.timeIntervalSince1970 + 86_400 * 3],
        ]]
        let codexReset = UsageLimitStop.codexReset(UsageParse.codex(params, now: now))
        try require(codexReset.map { abs($0.timeIntervalSince1970 - (now.timeIntervalSince1970 + 1800)) < 1 } == true, "Codex: the full window's reset")
        let first = try need(UsageParse.codex(["rateLimits": ["secondary": ["usedPercent": 100, "resetsAt": 2_000_000_000]]], now: now), "first")
        var second = try need(UsageParse.codex(["rateLimits": ["primary": ["usedPercent": 30, "resetsAt": 1_999_000_000]]], now: now), "second")
        second.windows += first.windows.filter { old in !second.windows.contains { $0.id == old.id } }
        try require(UsageLimitStop.codexReset(second)?.timeIntervalSince1970 == 2_000_000_000, "Codex: a partial notice keeps the full window")
        try require(UsageLimitStop.codexReset(UsageParse.codex(["rateLimits": ["primary": ["usedPercent": 80, "resetsAt": 2_000_000_000]]], now: now)) == nil,
                    "Codex: no full window, no reset")
        let lagging = UsageParse.codex(["rateLimits": [
            "primary": ["usedPercent": 99, "resetsAt": 1_999_000_000], "secondary": ["usedPercent": 60, "resetsAt": 2_001_000_000],
        ]], now: now)
        try require(UsageLimitStop.codexReset(lagging)?.timeIntervalSince1970 == 1_999_000_000, "Codex: a 99% window's reset when none reads full")
        try require(UsageLimitStop.line(.codex, resetsAt: nil) == "Codex 사용 한도 도달 · Codex 앱에서 남은 사용량 확인", "Codex line without a reset")
        try require(UsageLimitStop.line(.claude, resetsAt: now.addingTimeInterval(-60), now: now) == "Claude 사용 한도 도달", "a past reset is not shown")
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let base = try need(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 10)), "date")
        try require(UsageLimitStop.line(.claude, resetsAt: base.addingTimeInterval(5 * 3600), now: base, calendar: calendar) == "Claude 사용 한도 도달 · 15:00 리셋",
                    "same-day reset is a time")
        try require(UsageLimitStop.line(.codex, resetsAt: base.addingTimeInterval(2 * 86_400), now: base, calendar: calendar) == "Codex 사용 한도 도달 · 12월 3일 10:00 리셋",
                    "another day's reset has its date")
        print("PASS: Codex limit stop reads its reset from the full window")
    }
}
