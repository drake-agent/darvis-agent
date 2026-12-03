import Foundation
import DarvisCore
import DarvisHost

func healthLoginQuietCheck() async throws {
    var failures = 0
    func check(_ ok: Bool, _ label: String) {
        if ok { print("PASS: \(label)") } else { failures += 1; print("FAIL: \(label)") }
    }

    DarvisProfile.setGuestForTesting(false)
    let probes = RecordingProbes()
    let report = await HealthCheck.run(probes: probes, budget: .seconds(5), guest: false,
                                       remote: Machine(id: "test", name: "Test Mac", sshHost: "test-host", roles: [.localModel]))
    DarvisProfile.setGuestForTesting(nil)
    check(!probes.calls.contains("keychain"), "health check: no Keychain read")
    check(!probes.calls.contains("codexHistory"), "health check: no Codex app server (history read)")
    check(probes.calls.contains("logins"), "health check: CLI presence is still read")
    for id in ["engine.codex.login", "engine.claude.login"] {
        let row = report.item("local", id)
        check(row?.state == .unknown && row?.detail.contains("확인하지 않아요") == true, "\(id): installed → unknown, login not checked")
    }
    check(report.item("local", "keychain.quiet") == nil && report.item("local", "engine.codex.history") == nil,
          "no keychain.quiet or engine.codex.history row")
    let conversation = report.item("local", "engine.conversation")
    check(conversation?.state == .unknown && conversation?.detail.contains("확인하지 않아요") == true, "conversation engine: login not checked → unknown")

    let scratch = URL(fileURLWithPath: "/tmp/dq-\(UUID().uuidString.prefix(8))")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let bin = scratch.appendingPathComponent(".local/bin"), ran = scratch.appendingPathComponent("ran")
    for folder in [bin, scratch.appendingPathComponent(".codex"), scratch.appendingPathComponent(".claude")] {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    for name in ["codex", "claude", "security"] {
        let fake = bin.appendingPathComponent(name)
        try "#!/bin/sh\necho \"\(name) $*\" >> \"\(ran.path)\"\n".write(to: fake, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
    }
    try "{}".write(to: scratch.appendingPathComponent(".codex/auth.json"), atomically: true, encoding: .utf8)
    try "cli_auth_credentials_store = \"file\"\n".write(to: scratch.appendingPathComponent(".codex/config.toml"), atomically: true, encoding: .utf8)
    try "{}".write(to: scratch.appendingPathComponent(".claude/.credentials.json"), atomically: true, encoding: .utf8)
    let commands = CommandLog()
    let run: ChildProcess.Run = { command, timeout in
        commands.add(([command.executable.path] + command.arguments).joined(separator: " "))
        return await ChildProcess.executeLocal(command, timeout: timeout)
    }
    let result = await run(.init(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", RemoteScripts.health, "darvis", "/nonexistent"],
                                 environment: ["HOME": scratch.path, "USER": "alex"], input: Data()), 20)
    let markers = Set(result.output.split(whereSeparator: \.isNewline).map(String.init))
    check(markers.contains("up") && markers.contains("codex-bin") && markers.contains("claude-bin"), "real script: both CLIs found")
    check(markers.isDisjoint(with: ["codex-login", "codex-unknown", "codex-late", "claude-login", "claude-unknown", "claude-late"]),
          "real script: no login marker, even with auth.json, a file store and Claude's credentials file")
    check(!FileManager.default.fileExists(atPath: ran.path), "real script: never runs codex, claude or security")
    check(commands.all.count == 1, "real script: one command, the script itself")
    let script = RemoteScripts.health
    for banned in ["security", "login", "auth", "app-server", "config.toml", ".credentials", "CLAUDE_CODE_OAUTH_TOKEN"] {
        check(!script.contains(banned), "Studio script has no \(banned)")
    }
    check(HealthCheck.studioMarkers.isDisjoint(with: ["codex-login", "codex-unknown", "codex-late", "claude-login", "claude-unknown", "claude-late"]),
          "no login marker is accepted from Studio")
    let studio = Dictionary(HealthCheck.studio(["up", "codex-bin", "claude-bin"], isThisMac: false).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    check(studio["studio.codex.login"]?.state == .unknown && studio["studio.claude.login"]?.state == .unknown, "Studio CLIs installed → login unknown")

    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    check(!FileManager.default.fileExists(atPath: sources.appendingPathComponent("DarvisHost/TOMLTopLevel.swift").path), "TOMLTopLevel.swift is gone")
    for file in ["DarvisMac/HealthProbesLive.swift", "DarvisMac/ConnectionChecks.swift", "DarvisMac/DarvisMacApp.swift",
                 "DarvisHost/GuestAgents.swift", "DarvisHost/HealthCheck.swift"] {
        let text = (try? String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)) ?? ""
        check(!text.isEmpty, "\(file) read")
        for banned in ["\"login\", \"status\"", "\"auth\", \"status\"", "AgentLoginProbe", "HealthLoginProbe", "TOMLTopLevel", "CodexSession(",
                       "storedSessions", "KeychainAccess.", "kSecClass", "SecItemCopyMatching", "cli_auth_credentials_store"] {
            check(!text.contains(banned), "\(file) has no \(banned)")
        }
    }

    struct Synthetic: Error {}
    let failing: GuestConversation.Engine = { _ in throw Synthetic() }
    do {
        _ = try await GuestConversation.respond(order: [.gpt, .claude], engines: [.gpt: failing, .claude: failing],
                                                availability: .init(codexInstalled: true, claudeInstalled: true), onDelta: { _ in })
        check(false, "guest: answered with both failing")
    } catch is Synthetic {
        check(true, "guest: logins not checked, both fail → the real error")
    } catch {
        check(false, "guest: logins not checked, both fail → the real error (got \(error))")
    }

    guard failures == 0 else { throw CheckError.failed("health login quiet: \(failures) failed") }
    print("DARVIS_HEALTH_LOGIN_QUIET_OK")
}

private final class RecordingProbes: HealthProbes, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var calls: [String] { lock.withLock { recorded } }
    private func note(_ name: String) { lock.withLock { recorded.append(name) } }

    var thisMacIsModelMachine: Bool { false }
    func settings() async -> HealthSettings { note("settings"); return HealthSettings(conversation: .gpt, speechUsesRemote: false) }
    func accessibility() async -> HealthPermission { note("accessibility"); return .granted }
    func screen() async -> HealthPermission { note("screen"); return .granted }
    func microphone() async -> HealthPermission { note("microphone"); return .granted }
    func speech() async -> HealthPermission { note("speech"); return .granted }
    func calendar() async -> HealthCalendar { note("calendar"); return .fullAccess }
    func dialogs() async -> HealthDialog { note("dialogs"); return .clear }
    func logins() async -> HealthLogins { note("logins"); return HealthLogins(codex: .installed, claude: .installed) }
    func keys() async -> HealthKeys { note("keys"); return HealthKeys(chatGPT: false, grok: false) }
    func studio() async -> Set<String> { note("studio"); return ["up", "codex-bin", "claude-bin"] }
}

private final class CommandLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
