import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func missionChildCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-mission-child-check-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var failures: [String] = []
        func step(_ name: String, _ body: () async throws -> Void) async {
            do { try await body() } catch { print("FAIL: \(name): \(error)"); failures.append(name) }
        }
        await step("C1") { try missionChildEnvironmentCheck() }
        await step("C2") { try await missionChildLiveCheck(root: root) }
        await step("C3") { try await missionChildSweepCheck(root: root) }
        await step("C4") { try await missionChildRaceCheck(root: root) }
        guard failures.isEmpty else { throw CheckError.failed("mission child: " + failures.joined(separator: ", ")) }
        print("DARVIS_MISSION_CHILD_OK")
    }

    static let missionChildAllowed: Set<String> = [
        "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "LC_MESSAGES", "__CF_USER_TEXT_ENCODING",
        "CODEX_HOME", "SSL_CERT_FILE", "SSL_CERT_DIR",
        "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "ALL_PROXY", "https_proxy", "http_proxy", "no_proxy", "all_proxy"]

    private static func missionChildEnvironmentCheck() throws {
        try require(MissionAgent.childEnvironmentKeys == missionChildAllowed, "C1 childEnvironmentKeys is exactly the decided allow list")
        var base = Dictionary(uniqueKeysWithValues: missionChildAllowed.map { ($0, "canary-\($0)") })
        let dropped = ["PATH", "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "GITHUB_TOKEN", "AWS_SECRET_ACCESS_KEY", "DYLD_INSERT_LIBRARIES",
                       "DARVIS_TRACE", "TMUX_PANE", "CODEX_API_KEY"]
        for key in dropped { base[key] = "canary-\(key)" }
        base["PATH"] = "/evil/bin"
        let filtered = MissionAgent.childEnvironment(base)
        try require(filtered == Dictionary(uniqueKeysWithValues: missionChildAllowed.map { ($0, "canary-\($0)") }),
                    "C1 childEnvironment keeps the allow-listed keys with their values and drops PATH, API keys, tokens, AWS_*, DYLD_*, DARVIS_*, TMUX_PANE, CODEX_API_KEY")
    }

    private static func missionChildLiveCheck(root: URL) async throws {
        setenv("DARVIS_MISSION_CHILD_CANARY", "canary-child", 1)
        setenv("OPENAI_API_KEY", "canary-openai", 1)
        let previousOpenAI = ProcessInfo.processInfo.environment["OPENAI_API_KEY"]
        defer {
            unsetenv("DARVIS_MISSION_CHILD_CANARY")
            unsetenv("OPENAI_API_KEY")
            if let previousOpenAI, previousOpenAI != "canary-openai" { setenv("OPENAI_API_KEY", previousOpenAI, 1) }
        }
        let run = try MissionRun(root: root, name: "child-env", scenario: [["finish": "환경을 확인했어요."]], browser: MissionChildBrowser(), mode: "public")
        let record = try await run.host.submit(.init(kind: .mission, prompt: "임무: 자식 환경 확인하기", target: "Chrome"))
        let finished = try await run.waitTerminal(record.id)
        try require(finished.status == .completed, "C2 the fake-Codex mission completes")
        let keys = try run.logLines().first { $0["kind"] as? String == "env" }?["value"] as? [String] ?? []
        try require(keys.contains("HOME") && keys.contains("PATH"), "C2 the child sees HOME and PATH")
        try require(!keys.contains("DARVIS_MISSION_CHILD_CANARY") && !keys.contains("OPENAI_API_KEY"),
                    "C2 the child sees no canary variable planted in the parent")
    }

    private static func missionChildSweepCheck(root: URL) async throws {
        let fm = FileManager.default
        let sweep = root.appendingPathComponent("sweep")
        let outside = root.appendingPathComponent("outside-target")
        try fm.createDirectory(at: sweep, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let old = Date().addingTimeInterval(-7 * 3600), fresh = Date().addingTimeInterval(-10 * 60)
        let a = sweep.appendingPathComponent("darvis-mission-\(UUID().uuidString)")
        let b = sweep.appendingPathComponent("darvis-mission-\(UUID().uuidString)")
        let c = sweep.appendingPathComponent("darvis-mission-notauuid")
        let d = sweep.appendingPathComponent("darvis-mission-\(UUID().uuidString)")
        let e = sweep.appendingPathComponent("darvis-luna-\(UUID().uuidString)")
        let f = sweep.appendingPathComponent("darvis-mission-\(UUID().uuidString)")
        for directory in [a, b, c, e] { try fm.createDirectory(at: directory, withIntermediateDirectories: false) }
        try Data("x".utf8).write(to: d)
        try fm.createSymbolicLink(at: f, withDestinationURL: outside)
        for (url, date) in [(a, old), (b, fresh), (c, old), (d, old), (e, old)] { try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: outside.path)
        var times = [timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0), timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0)]
        guard lutimes(f.path, &times) == 0 else { throw CheckError.failed("C3 could not age the symlink") }

        let fixture = root.appendingPathComponent("sweep-fixture")
        try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
        let script = try missionChildScript(in: fixture, scenario: [["finish": "청소를 확인했어요."]])
        let agent = MissionAgent(executable: script, state: MissionState(goal: "청소 확인", browser: "public"), browser: MissionChildBrowser(),
                                 logDirectory: fixture.appendingPathComponent("logs"), update: { _, _ in }, temporaryRoot: sweep)
        let outcome = await agent.run()
        guard case .completed = outcome else { throw CheckError.failed("C3 the sweep mission did not complete: \(outcome)") }
        func exists(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }
        func missionDirectories() -> [String] {
            ((try? fm.contentsOfDirectory(atPath: sweep.path)) ?? []).filter { name in
                guard name.hasPrefix("darvis-mission-") else { return false }
                let values = try? sweep.appendingPathComponent(name).resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return values?.isDirectory == true && values?.isSymbolicLink != true
            }
        }
        let keep = Set([b, c].map(\.lastPathComponent))
        for _ in 0..<50 where Set(missionDirectories()) != keep || exists(a) { try await Task.sleep(for: .milliseconds(100)) }
        try require(!exists(a), "C3 a darvis-mission-<UUID> directory older than 6 h is swept")
        try require(exists(b) && exists(c) && exists(d) && exists(e) && exists(f) && exists(outside),
                    "C3 the fresh folder, a bad name, a file, a darvis-luna-* folder, a symlink and its target are kept")
        try require(Set(missionDirectories()) == keep, "C3 the mission's own folder is gone after it finishes")
    }

    private static func missionChildRaceCheck(root: URL) async throws {
        let fm = FileManager.default
        let race = root.appendingPathComponent("race")
        let pids = race.appendingPathComponent("pids")
        try fm.createDirectory(at: pids, withIntermediateDirectories: true)
        let fixture = root.appendingPathComponent("race-fixture")
        try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
        let script = fixture.appendingPathComponent("blocking-codex")
        let source = """
        #!/usr/bin/python3
        import os, sys
        open(os.path.join("\(pids.path)", str(os.getpid())), "w").close()
        sys.stdin.read()
        """
        try Data(source.utf8).write(to: script)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        for index in 0..<30 {
            var agent: MissionAgent? = MissionAgent(executable: script, state: MissionState(goal: "취소 경주 \(index)", browser: "public"),
                                                    browser: MissionChildBrowser(), logDirectory: fixture.appendingPathComponent("logs"),
                                                    update: { _, _ in }, temporaryRoot: race)
            let running = agent!
            let task = Task { await running.run() }
            await running.cancel()
            _ = await task.value
            agent = nil
        }
        func leftovers() -> [String] { ((try? fm.contentsOfDirectory(atPath: race.path)) ?? []).filter { $0.hasPrefix("darvis-mission-") } }
        func alive() -> [pid_t] {
            ((try? fm.contentsOfDirectory(atPath: pids.path)) ?? []).compactMap { pid_t($0) }.filter { kill($0, 0) == 0 || errno != ESRCH }
        }
        for _ in 0..<50 where !leftovers().isEmpty || !alive().isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        let left = leftovers(), living = alive()
        for pid in living { kill(pid, SIGKILL) }
        try require(left.isEmpty, "C4 after 30 run-then-cancel races no darvis-mission-* folder is left (left \(left.count))")
        try require(living.isEmpty, "C4 after 30 run-then-cancel races no child process is left (alive \(living.count))")
    }

    private static func missionChildScript(in directory: URL, scenario: [[String: Any]]) throws -> URL {
        let log = directory.appendingPathComponent("fake.log"), scenarioFile = directory.appendingPathComponent("scenario.json")
        try JSONSerialization.data(withJSONObject: scenario).write(to: scenarioFile)
        let script = directory.appendingPathComponent("fake-mission-codex")
        let source = MissionRun.script.replacingOccurrences(of: "LOGPATH", with: log.path).replacingOccurrences(of: "SCENARIOPATH", with: scenarioFile.path)
        try Data(source.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }
}

private actor MissionChildBrowser: MissionBrowser {
    func open(_ url: URL, note: String) async throws -> MissionPage { MissionPage(url: url.absoluteString, title: "", text: "", atEnd: true) }
    func scroll() async throws -> MissionPage { MissionPage(url: "", title: "", text: "", atEnd: true) }
    func checkNetwork(host: String) async throws {}
    func mark(quote: String, label: String) async throws -> Bool { false }
    func note(_ text: String, count: Int?, countLabel: String?) async throws -> Bool { false }
    func release(_ note: String) async {}
}
