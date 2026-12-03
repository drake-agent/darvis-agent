import Foundation
import DarvisCore
import DarvisHost

func healthCheckRegressCheck() async throws {
    var failures = 0
    func check(_ ok: Bool, _ label: String) {
        if ok { print("PASS: \(label)") } else { failures += 1; print("FAIL: \(label)") }
    }

    let cutToken = "sheet: " + String(repeating: "x", count: 40) + " sk-proj-TESTTOKEN0123456789abcdef"
    let dialog = HealthCheck.dialog(.app(name: "ChatGPT", dialog: cutToken))
    check(!dialog.detail.contains("sk-proj") && !dialog.detail.contains("TEST") && dialog.detail.contains("(가림)"),
          "a token the 60-character cut would split is hidden, not shown in part")

    let timedOut = HealthCheck.studio([HealthCheck.studioTimedOut], isThisMac: false)
    check(timedOut.count == 7 && timedOut.allSatisfy { $0.state == .unknown && $0.detail == HealthCheck.lateDetail },
          "Studio script timeout → every studio row unknown")
    let probes = RegressProbes()
    let report = await HealthCheck.run(probes: probes, budget: .seconds(5), guest: false,
                                       remote: Machine(id: "test", name: "Test Mac", sshHost: "test-host", roles: [.localModel]))
    check(report.item(HealthCheck.remoteKey, "studio.ssh")?.state == .unknown, "run: Studio timeout → studio.ssh unknown")
    check(report.item("local", "engine.conversation")?.state == .unknown, "run: Studio timeout → local conversation engine unknown")

    let live = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("DarvisMac/HealthProbesLive.swift"), encoding: .utf8)) ?? ""
    check(live.contains("mergeLoginShellPath") && live.contains("AgentAvailability.update"), "guest: login PATH and availability before the reads")
    check(live.contains("HealthCheck.studioTimedOut"), "live Studio probe reports a timed-out script")

    guard failures == 0 else { throw CheckError.failed("health check regress: \(failures) failed") }
    print("DARVIS_HEALTH_REGRESS_OK")
}

private struct RegressProbes: HealthProbes {
    var thisMacIsModelMachine: Bool { false }
    func settings() async -> HealthSettings { HealthSettings(conversation: .local, speechUsesRemote: true) }
    func accessibility() async -> HealthPermission { .granted }
    func screen() async -> HealthPermission { .granted }
    func microphone() async -> HealthPermission { .granted }
    func speech() async -> HealthPermission { .granted }
    func calendar() async -> HealthCalendar { .fullAccess }
    func dialogs() async -> HealthDialog { .clear }
    func logins() async -> HealthLogins { HealthLogins(codex: .installed, claude: .installed) }
    func keys() async -> HealthKeys { HealthKeys(chatGPT: false, grok: false) }
    func studio() async -> Set<String> { [HealthCheck.studioTimedOut] }
}
