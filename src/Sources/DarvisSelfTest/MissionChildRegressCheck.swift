import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func missionChildRegressCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-mission-child-regress-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await missionChildCancelOrderCheck(root: root)
        try await missionChildLiveFolderSweepCheck(root: root)
    }

    private static func missionChildCancelOrderCheck(root: URL) async throws {
        let fm = FileManager.default
        let folders = root.appendingPathComponent("order"), pids = root.appendingPathComponent("order-pids")
        try fm.createDirectory(at: folders, withIntermediateDirectories: true)
        try fm.createDirectory(at: pids, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("blocking-codex")
        try Data("""
        #!/usr/bin/python3
        import os, sys
        open(os.path.join("\(pids.path)", str(os.getpid())), "w").close()
        sys.stdin.read()
        """.utf8).write(to: script)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        func agent() -> MissionAgent {
            MissionAgent(executable: script, state: MissionState(goal: "취소 순서", browser: "public"), browser: MissionChildRegressBrowser(),
                         logDirectory: root.appendingPathComponent("logs"), update: { _, _ in }, temporaryRoot: folders)
        }
        func entries(_ url: URL) -> [String] { (try? fm.contentsOfDirectory(atPath: url.path)) ?? [] }
        func alive() -> [pid_t] { entries(pids).compactMap { pid_t($0) }.filter { kill($0, 0) == 0 || errno != ESRCH } }

        let early = agent()
        await early.cancel()
        await early.startForTesting()
        try await Task.sleep(for: .milliseconds(500))
        try require(entries(folders).isEmpty && entries(pids).isEmpty, "R1 a mission cancelled before launch creates no folder and starts no child")

        let late = agent()
        let task = Task { await late.run() }
        for _ in 0..<100 where entries(pids).isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try require(entries(pids).count == 1 && entries(folders).count == 1, "R2 the blocking child is running with its folder")
        await late.cancel()
        _ = await task.value
        for _ in 0..<50 where !entries(folders).isEmpty || !alive().isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        let living = alive()
        for pid in living { kill(pid, SIGKILL) }
        try require(entries(folders).isEmpty && living.isEmpty, "R2 cancelling a mission with a live child removes its folder and stops the child")
    }

    private static func missionChildLiveFolderSweepCheck(root: URL) async throws {
        let fm = FileManager.default
        let folders = root.appendingPathComponent("live"), fixture = root.appendingPathComponent("live-fixture")
        try fm.createDirectory(at: folders, withIntermediateDirectories: true)
        func script(_ name: String, _ scenario: [[String: Any]]) throws -> URL {
            let directory = fixture.appendingPathComponent(name)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let scenarioFile = directory.appendingPathComponent("scenario.json")
            try JSONSerialization.data(withJSONObject: scenario).write(to: scenarioFile)
            let url = directory.appendingPathComponent("fake-mission-codex")
            try Data(MissionRun.script.replacingOccurrences(of: "LOGPATH", with: directory.appendingPathComponent("fake.log").path)
                .replacingOccurrences(of: "SCENARIOPATH", with: scenarioFile.path).utf8).write(to: url)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url
        }
        func missionFolders() -> [String] { ((try? fm.contentsOfDirectory(atPath: folders.path)) ?? []).filter { $0.hasPrefix("darvis-mission-") } }
        let long = MissionAgent(executable: try script("long", [["hang": true]]), state: MissionState(goal: "긴 임무", browser: "public"),
                                browser: MissionChildRegressBrowser(), budgets: .init(wallClock: 8 * 3600, inactivity: 8 * 3600),
                                logDirectory: fixture.appendingPathComponent("logs"), update: { _, _ in }, temporaryRoot: folders)
        let task = Task { await long.run() }
        for _ in 0..<100 where missionFolders().isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        guard let live = missionFolders().first else { throw CheckError.failed("R3 the long mission never created its folder") }
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-7 * 3600)], ofItemAtPath: folders.appendingPathComponent(live).path)
        let next = MissionAgent(executable: try script("next", [["finish": "끝났어요."]]), state: MissionState(goal: "다음 임무", browser: "public"),
                                browser: MissionChildRegressBrowser(), logDirectory: fixture.appendingPathComponent("logs"),
                                update: { _, _ in }, temporaryRoot: folders)
        let outcome = await next.run()
        guard case .completed = outcome else { throw CheckError.failed("R3 the second mission did not complete: \(outcome)") }
        for _ in 0..<50 where missionFolders() != [live] { try await Task.sleep(for: .milliseconds(100)) }
        try require(missionFolders() == [live], "R3 a running mission's folder older than 6 h survives another mission's sweep")
        await long.cancel()
        _ = await task.value
        for _ in 0..<50 where !missionFolders().isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        try require(missionFolders().isEmpty, "R3 the long mission's folder goes when it is cancelled")
    }
}

private actor MissionChildRegressBrowser: MissionBrowser {
    func open(_ url: URL, note: String) async throws -> MissionPage { MissionPage(url: url.absoluteString, title: "", text: "", atEnd: true) }
    func scroll() async throws -> MissionPage { MissionPage(url: "", title: "", text: "", atEnd: true) }
    func checkNetwork(host: String) async throws {}
    func mark(quote: String, label: String) async throws -> Bool { false }
    func note(_ text: String, count: Int?, countLabel: String?) async throws -> Bool { false }
    func release(_ note: String) async {}
}
