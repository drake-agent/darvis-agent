import Foundation
import DarvisCore
import DarvisHost

func healthCheckCheck() async throws {
    var failures = 0
    func check(_ ok: Bool, _ label: String) {
        if ok { print("PASS: \(label)") } else { failures += 1; print("FAIL: \(label)") }
    }
    func expect(_ item: HealthItem?, _ state: HealthState, _ label: String, fix needle: String? = nil, detail: String? = nil) {
        guard let item else { check(false, "\(label): item exists"); return }
        let fix = item.fix ?? ""
        var ok = item.state == state && (state == .ok || !fix.isEmpty)
        if let needle { ok = ok && fix.contains(needle) }
        if let detail { ok = ok && item.detail.contains(detail) }
        check(ok, "\(label) → \(state.rawValue)\(state == .ok ? "" : " + fix")\(needle.map { " (\($0))" } ?? "")")
    }

    for id in ["perm.accessibility", "perm.screen", "perm.microphone"] {
        expect(HealthCheck.permission(id, .granted), .ok, "\(id) granted")
        expect(HealthCheck.permission(id, .notDetermined), .blocked, "\(id) notDetermined", fix: "설정 → 권한")
        expect(HealthCheck.permission(id, .denied), .blocked, "\(id) denied", fix: "시스템 설정")
        expect(HealthCheck.permission(id, .restricted), .blocked, "\(id) restricted", fix: "시스템 설정")
        expect(HealthCheck.permission(id, nil), .unknown, "\(id) late", detail: HealthCheck.lateDetail)
        check(HealthCheck.permission(id, .granted).id == id && HealthCheck.permission(id, .granted).machine == "local", "\(id) keeps its id, machine local")
    }
    expect(HealthCheck.speech(.granted, usesRemote: false), .ok, "perm.speech granted")
    expect(HealthCheck.speech(.notDetermined, usesRemote: false), .blocked, "perm.speech notDetermined")
    expect(HealthCheck.speech(.denied, usesRemote: false), .blocked, "perm.speech denied", fix: "시스템 설정")
    expect(HealthCheck.speech(.denied, usesRemote: true, machine: "Box"), .ok, "perm.speech denied but the machine hears", detail: "Box 받아쓰기")
    expect(HealthCheck.speech(.notDetermined, usesRemote: true), .ok, "perm.speech notDetermined, no machine named", detail: MachineRegistry.fallbackName)

    expect(HealthCheck.calendar(.fullAccess), .ok, "perm.calendar fullAccess")
    expect(HealthCheck.calendar(.notDetermined), .blocked, "perm.calendar notDetermined", fix: "일반 → 캘린더")
    for raw in [HealthCalendar.writeOnly, .denied, .restricted] {
        expect(HealthCheck.calendar(raw), .blocked, "perm.calendar \(raw.rawValue)", fix: "전체 접근")
    }
    check(HealthCheck.calendar(.fullAccess).id == "perm.calendar", "calendar id")

    check(HealthLogin(installed: true) == .installed && HealthLogin(installed: false) == .missing, "login raw: CLI installed / missing")
    for (engine, id) in [(HealthEngine.codex, "engine.codex.login"), (.claude, "engine.claude.login")] {
        expect(HealthCheck.login(engine, .installed), .unknown, "\(id) installed, login not checked", detail: "확인하지 않아요")
        expect(HealthCheck.login(engine, .missing), .blocked, "\(id) CLI missing", fix: "설치")
        expect(HealthCheck.login(engine, nil), .unknown, "\(id) late", detail: HealthCheck.lateDetail)
        check(HealthCheck.login(engine, .installed).id == id, "\(id) id")
    }

    let studioIDs = ["studio.ssh", "studio.whisper", "studio.ds4", "studio.qwen", "studio.codex.login", "studio.claude.login", "studio.permissions"]
    func studio(_ markers: Set<String>?, isThisMac: Bool = false) -> [String: HealthItem] {
        Dictionary(HealthCheck.studio(markers, isThisMac: isThisMac, host: "box").map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }
    let full: Set<String> = ["up", "whisper", "ds4", "qwen-python", "qwen-model", "codex-bin", "claude-bin"]
    let all = studio(full)
    let loginIDs: Set<String> = ["studio.codex.login", "studio.claude.login"]
    check(Set(all.keys) == Set(studioIDs) && all.values.allSatisfy { $0.machine == HealthCheck.remoteKey }, "studio rows: every id, machine studio")
    for id in studioIDs where id != "studio.permissions" && !loginIDs.contains(id) { expect(all[id], .ok, "full markers: \(id)") }
    for id in loginIDs { expect(all[id], .unknown, "full markers: \(id) installed, login not checked", detail: "확인하지 않아요") }
    expect(all["studio.permissions"], .unknown, "studio.permissions from another Mac", fix: "darvis --health-check")
    expect(studio(full, isThisMac: true)["studio.permissions"], .ok, "studio.permissions on the Studio itself")
    let down = studio(["whisper", "ds4", "codex-bin"])
    expect(down["studio.ssh"], .blocked, "no up → studio.ssh blocked", fix: "ssh box")
    for id in studioIDs where id != "studio.ssh" { expect(down[id], .unknown, "no up → \(id) unknown", detail: "연결되지 않아") }
    let onlyPython = studio(["qwen-python"])
    expect(onlyPython["studio.ssh"], .blocked, "only qwen-python → studio.ssh blocked")
    for id in studioIDs where id != "studio.ssh" { expect(onlyPython[id], .unknown, "only qwen-python → \(id) unknown") }
    let partial = studio(["up", "qwen-python"])
    expect(partial["studio.ssh"], .ok, "up → studio.ssh ok")
    expect(partial["studio.qwen"], .blocked, "up + qwen-python only → studio.qwen blocked", detail: "모델")
    expect(studio(["up", "qwen-model"])["studio.qwen"], .blocked, "up + qwen-model only → studio.qwen blocked", detail: "파이썬")
    expect(partial["studio.whisper"], .blocked, "no whisper marker → blocked")
    expect(partial["studio.ds4"], .blocked, "no ds4 marker → blocked")
    expect(partial["studio.codex.login"], .blocked, "no codex-bin → blocked", fix: "설치")
    expect(partial["studio.claude.login"], .blocked, "no claude-bin → blocked", fix: "설치")
    let late = studio(nil)
    check(Set(late.keys) == Set(studioIDs) && late.values.allSatisfy { $0.state == .unknown && $0.detail == HealthCheck.lateDetail && !($0.fix ?? "").isEmpty },
          "Studio script late → every studio row unknown")
    check(studio(["up", "whisper", "garbage", "sk-proj-TESTTOKEN0123456789abcdef"]).values.allSatisfy { !$0.detail.contains("TESTTOKEN") },
          "unknown marker lines are ignored, never echoed")

    expect(HealthCheck.dialog(.clear), .ok, "dialog: clear")
    expect(HealthCheck.dialog(.app(name: "ChatGPT", dialog: "sheet: ChatGPT를 종료하시겠습니까?")), .blocked, "dialog on ChatGPT", fix: "그 창에 먼저 답해", detail: "ChatGPT")
    expect(HealthCheck.dialog(.securityAgent), .blocked, "SecurityAgent window", detail: "키체인 암호 창")
    expect(HealthCheck.dialog(.untrusted), .unknown, "Accessibility untrusted", detail: "손쉬운 사용")
    let longTitle = String(repeating: "가", count: 200)
    check(HealthCheck.dialog(.app(name: "Safari", dialog: "dialog: " + longTitle)).detail.count <= 160
          && !HealthCheck.dialog(.app(name: "Safari", dialog: "dialog: " + longTitle)).detail.contains(String(repeating: "가", count: 61)),
          "dialog title cut to 60 characters")
    check(HealthCheck.dialog(.clear).id == "dialog.blocking", "dialog id")

    let up: Set<String> = ["up", "ds4"]
    expect(HealthCheck.conversation(.gpt, codex: .installed, claude: .missing, studio: up), .unknown, "conversation gpt with Codex installed, login not checked", detail: "확인하지 않아요")
    expect(HealthCheck.conversation(.gpt, codex: .missing, claude: .installed, studio: up), .blocked, "conversation gpt without Codex", fix: "Codex CLI")
    expect(HealthCheck.conversation(.claude, codex: .missing, claude: .installed, studio: up), .unknown, "conversation claude with Claude installed, login not checked", detail: "확인하지 않아요")
    expect(HealthCheck.conversation(.claude, codex: .installed, claude: .missing, studio: up), .blocked, "conversation claude without Claude Code", fix: "Claude Code CLI")
    expect(HealthCheck.conversation(.antigravity, codex: .installed, claude: .installed, antigravity: .installed, studio: up), .unknown, "conversation antigravity with agy installed, login not checked", detail: "확인하지 않아요")
    expect(HealthCheck.conversation(.antigravity, codex: .installed, claude: .installed, antigravity: .missing, studio: up), .blocked, "conversation antigravity without agy", fix: "agy")
    expect(HealthCheck.conversation(.antigravity, codex: .installed, claude: .installed, antigravity: nil, studio: up), .unknown, "conversation antigravity late")
    expect(HealthCheck.conversation(.local, codex: .installed, claude: .installed, studio: up), .ok, "conversation local with DS4")
    expect(HealthCheck.conversation(.local, codex: .installed, claude: .installed, studio: ["up"]), .blocked, "conversation local without DS4")
    expect(HealthCheck.conversation(.local, codex: .installed, claude: .installed, studio: nil), .unknown, "conversation local, Studio late")
    expect(HealthCheck.conversation(.gpt, codex: nil, claude: .installed, studio: up), .unknown, "conversation gpt, Codex late")
    check(HealthCheck.conversation(.gpt, codex: .installed, claude: .installed, studio: up).id == "engine.conversation", "conversation id")
    expect(HealthCheck.key(.chatGPT, saved: true), .ok, "engine.key.chatgpt saved", detail: "키 저장됨")
    expect(HealthCheck.key(.chatGPT, saved: false), .unknown, "engine.key.chatgpt not saved", fix: "에이전트 연결")
    expect(HealthCheck.key(.grok, saved: false), .unknown, "engine.key.grok not saved", fix: "에이전트 연결")
    check(HealthCheck.key(.chatGPT, saved: true).id == "engine.key.chatgpt" && HealthCheck.key(.grok, saved: true).id == "engine.key.grok", "key ids")

    let localIDs = ["perm.accessibility", "perm.screen", "perm.microphone", "perm.speech", "perm.calendar", "dialog.blocking",
                    "engine.codex.login", "engine.claude.login", "engine.conversation", "engine.key.chatgpt",
                    "engine.key.grok"]
    DarvisProfile.setGuestForTesting(false)
    let machine = Machine(id: "test", name: "Test Mac", sshHost: "test-host", roles: [.localModel])
    let fake = FakeHealthProbes()
    let report = await HealthCheck.run(probes: fake, budget: .seconds(5), remote: machine)
    let ids = Set(report.items.map { "\($0.machine)/\($0.id)" })
    check(localIDs.allSatisfy { ids.contains("local/\($0)") }, "report has every local id")
    check(studioIDs.allSatisfy { ids.contains("\(HealthCheck.remoteKey)/\($0)") }, "report has every studio id")
    check(report.items.count == ids.count, "no duplicate rows")
    check(report.schema == "darvis.health/1" && report.asOf.hasSuffix("Z") && ISO8601DateFormatter().date(from: report.asOf) != nil,
          "schema darvis.health/1, asOf ISO-8601 UTC")
    check(report.items.allSatisfy { $0.state == .ok || !($0.fix ?? "").isEmpty }, "every non-ok row has a fix")
    check(report.items.allSatisfy { $0.detail.count <= 160 && ($0.fix ?? "").count <= 120 }, "detail ≤ 160, fix ≤ 120")
    let counts = report.counts
    check(counts.ok + counts.blocked + counts.unknown == report.items.count, "counts add up")
    if let data = try? report.encoded(), let json = String(data: data, encoding: .utf8) {
        let asOf = json.range(of: "\"asOf\""), items = json.range(of: "\"items\""), schema = json.range(of: "\"schema\"")
        check(asOf != nil && items != nil && schema != nil && asOf!.lowerBound < items!.lowerBound && items!.lowerBound < schema!.lowerBound,
              "JSON keys sorted")
        check((try? JSONDecoder().decode(HealthReport.self, from: data)) == report, "JSON round-trips")
    } else { check(false, "report encodes") }

    let token = "sk-proj-TESTTOKEN0123456789abcdef"
    let leaky = FakeHealthProbes()
    leaky.dialogValue = .app(name: "ChatGPT", dialog: "sheet: \(token)")
    let leakyReport = await HealthCheck.run(probes: leaky, budget: .seconds(5), remote: machine)
    let leakyJSON = (try? leakyReport.encoded()).flatMap { String(data: $0, encoding: .utf8) } ?? token
    check(!leakyJSON.contains("TESTTOKEN"), "planted token never reaches the JSON")
    check(!ConversationPrompting.containsCredentials(leakyJSON), "JSON has no credential text")
    check(leakyReport.item("local", "engine.codex.login")?.state == .unknown, "logins read as raw values only")
    check(leakyReport.item("local", "dialog.blocking")?.detail.contains("(가림)") == true, "a dialog title with a token is replaced by (가림)")
    check(HealthItem(machine: "local", id: "x", title: "x", state: .blocked, detail: token, fix: "run " + token).fix == "(가림)",
          "a fix line with a token is replaced too")

    let stuck = FakeHealthProbes()
    stuck.calendarHangs = true
    let start = ContinuousClock.now
    let stuckReport = await HealthCheck.run(probes: stuck, budget: .seconds(1), remote: machine)
    let elapsed = ContinuousClock.now - start
    check(elapsed < .seconds(3), "run returns within 3 s with a 1 s budget (\(elapsed))")
    check(stuckReport.item("local", "perm.calendar")?.state == .unknown && stuckReport.item("local", "perm.calendar")?.detail == HealthCheck.lateDetail,
          "the stuck probe's row is unknown: \(HealthCheck.lateDetail)")
    check(stuckReport.item("local", "perm.screen")?.state == .ok, "the other rows still answer")

    let alone = FakeHealthProbes()
    let aloneReport = await HealthCheck.run(probes: alone, budget: .seconds(5), remote: nil)
    check(!aloneReport.items.isEmpty && aloneReport.items.allSatisfy { $0.machine == "local" } && alone.studioCalls == 0,
          "no machine: local rows only, no remote script")

    DarvisProfile.setGuestForTesting(true)
    let guestProbes = FakeHealthProbes()
    let guestReport = await HealthCheck.run(probes: guestProbes, budget: .seconds(5), remote: machine)
    let guestRemote = guestReport.items.filter { $0.machine == HealthCheck.remoteKey }
    check(!guestRemote.isEmpty && guestProbes.studioCalls == 1 && !guestRemote.contains { $0.id == "studio.qwen" },
          "guest: the user's machine gets its remote rows, without Qwen")
    check(DarvisProfile.blockedEstateCalls.isEmpty, "guest: no estate gate call for the user's machine")
    let guestAlone = FakeHealthProbes()
    let guestAloneReport = await HealthCheck.run(probes: guestAlone, budget: .seconds(5), remote: nil)
    check(guestAloneReport.items.allSatisfy { $0.machine == "local" } && guestAlone.studioCalls == 0, "guest without a machine: local rows only")
    DarvisProfile.setGuestForTesting(nil)

    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    for path in ["DarvisHost/HealthCheck.swift", "DarvisMac/HealthProbesLive.swift"] {
        let text = (try? String(contentsOf: sources.appendingPathComponent(path), encoding: .utf8)) ?? ""
        check(!text.isEmpty, "source guard reads \(path)")
        for banned in ["kSecReturnData", "requestAccess", "requestFullAccessToEvents", "CGRequestScreenCaptureAccess", "requestAuthorization",
                       "AXIsProcessTrustedWithOptions"] {
            check(text.components(separatedBy: banned).count == 1, "\(path) has no \(banned)")
        }
    }
    check(!RemoteScripts.health.isEmpty && RemoteScripts.all.contains(RemoteScripts.health), "RemoteScripts.all contains the health script")
    check(!RemoteScripts.health.contains("'"), "health script has no single quote")
    check(RemoteScripts.health.contains("echo up") && RemoteScripts.health.hasSuffix("true"), "health script prints up first and ends with true")
    check(SSHRemote.remote(machine).scriptCommand(RemoteScripts.health, [machine.python]) != nil, "the ssh line for the health script is allowed")
    check(SSHRemote.remote(machine).scriptCommand(RemoteScripts.health, ["/opt/venv/bin/python"]) != nil, "a machine's Python folder fits the ssh line")
    check(RemoteScripts.health.contains(#"command -v "$1""#), "the health script finds a Python on PATH or by path")

    guard failures == 0 else { throw CheckError.failed("health check: \(failures) failed") }
    print("DARVIS_HEALTH_SELFTEST_OK")
}

private final class FakeHealthProbes: HealthProbes, @unchecked Sendable {
    var thisMacIsModelMachine: Bool { false }
    var dialogValue: HealthDialog = .clear
    var calendarHangs = false
    private let lock = NSLock()
    private var studioCount = 0
    var studioCalls: Int { lock.withLock { studioCount } }

    func settings() async -> HealthSettings { HealthSettings(conversation: .gpt, speechUsesRemote: false) }
    func accessibility() async -> HealthPermission { .granted }
    func screen() async -> HealthPermission { .granted }
    func microphone() async -> HealthPermission { .granted }
    func speech() async -> HealthPermission { .granted }
    func calendar() async -> HealthCalendar {
        guard calendarHangs else { return .fullAccess }
        await withCheckedContinuation { continuation in DispatchQueue.global().asyncAfter(deadline: .now() + 600) { continuation.resume() } }
        return .fullAccess
    }
    func dialogs() async -> HealthDialog { dialogValue }
    func logins() async -> HealthLogins { HealthLogins(codex: .installed, claude: .installed) }
    func keys() async -> HealthKeys { HealthKeys(chatGPT: true, grok: false) }
    func studio() async -> Set<String> {
        lock.withLock { studioCount += 1 }
        return ["up", "whisper", "ds4", "qwen-python", "qwen-model", "codex-bin", "claude-bin"]
    }
}
