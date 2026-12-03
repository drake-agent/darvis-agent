import Foundation
import Darwin
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func swarmRestartCheck() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("darvis-swarm-restart-\(UUID())", isDirectory: true).resolvingSymlinksInPath()
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func manifest(_ support: URL) throws -> Data { try Data(contentsOf: support.appendingPathComponent("swarm-v2/manifest.json")) }
    func artifacts(_ support: URL) throws -> [String] {
        try fm.contentsOfDirectory(atPath: support.appendingPathComponent("swarm-v2/artifacts").path).sorted()
    }
    func refusedAsClosed(_ label: String, _ body: () throws -> Void) throws {
        var closed = false
        do { try body() } catch SwarmStore.Failure.write { closed = true } catch {}
        try require(closed, label)
    }
    func codingRun(_ job: CallJob, opening: UUID, folder: URL) -> CodingRun {
        CodingRun(session: CodingSession(runtime: "restart-fixture", pane: "restart-pane", instance: "restart-instance",
                                         repository: folder.path, worktree: folder.path), job: job.durableID, opening: opening)
    }

    do {
        let support = try folder("r1")
        let first = try SwarmStore(directory: support)
        first.release()
        first.release()
        try require(first.isClosed, "R1 release twice leaves the store closed without a crash")
        let second = try SwarmStore(directory: support)
        try require(second.namespace == first.namespace, "R1 a new owner opens the folder while the first object is still held")
        withExtendedLifetime(first) {}
        withExtendedLifetime(second) {}
        print("PASS R1 release")
    }

    do {
        let support = try folder("r2")
        let store = try SwarmStore(directory: support)
        try store.migrate([])
        let registry = CallJobRegistry()
        try registry.attach(store)
        let job = registry.add(text: "weather")
        let entry = store.entries.first { $0.job.id == job.id }!
        var changed = registry.jobs
        changed[0].state = .cancelled
        let controlBefore = try manifest(support)
        _ = try store.save(changed, research: registry.swarm.research, coding: registry.swarm.coding)
        try require(try manifest(support) != controlBefore, "R2 control: the same save on an open store changes manifest.json")
        let bytes = try manifest(support)
        let files = try artifacts(support)
        store.release()
        try refusedAsClosed("R2 read refuses after release") { _ = try store.read(entry.input, for: entry.identity) }
        try refusedAsClosed("R2 save refuses after release") {
            _ = try store.save(registry.jobs, research: registry.swarm.research, coding: registry.swarm.coding)
        }
        try refusedAsClosed("R2 stopReplay refuses after release") { _ = try store.stopReplay(of: job.durableID) }
        try refusedAsClosed("R2 migrate refuses after release") { try store.migrate([]) }
        try refusedAsClosed("R2 recover refuses after release") { _ = try store.recover() }
        try require(try manifest(support) == bytes && (try artifacts(support)) == files,
                    "R2 manifest.json bytes and the artifacts list are identical before and after the refused calls")
        print("PASS R2 closed store refuses")
    }

    do {
        let support = try folder("r3")
        let owner = try SwarmStore(directory: support)
        var locked = false
        do { _ = try SwarmStore(directory: support) } catch SwarmStore.Failure.locked { locked = true }
        try require(locked, "R3 a second owner in this process is refused while the first is open")
        try require(try await swarmRestartLockProbe(support) == "locked", "R3 a child process is refused while the first owner is open")
        owner.release()
        try require(try await swarmRestartLockProbe(support) == "acquired", "R3 after release the same child acquires the namespace")
        print("PASS R3 live second owner")
    }

    let formatSupport: URL
    do {
        let support = try folder("r4")
        formatSupport = support
        let registry = CallJobRegistry()
        try registry.configurePersistence(directory: support)
        let job = registry.add(text: "테스트 수정해 줘", codingFolder: support.path)
        let handoff = registry.handoff(for: job.id)!
        let bytes = try manifest(support)
        registry.closePersistence()
        registry.closePersistence()
        try require(registry.persistenceError != nil, "R4 closePersistence twice is safe and sets persistenceError")
        try require(!registry.prepareRequest(id: job.id, openingID: handoff.openingID, requestID: UUID()),
                    "R4 prepareRequest returns false after the close")
        try require(try manifest(support) == bytes, "R4 manifest.json bytes are unchanged after the refused writes")
        try require(registry.job(job.id) != nil, "R4 jobs stay in memory after the close")
        let fresh = CallJobRegistry()
        try fresh.configurePersistence(directory: support)
        let restored = fresh.job(job.id)
        try require(restored?.interrupted == true && restored?.state == .failed,
                    "R4 a new registry opens the folder with the old one still held and recovers the job")
        withExtendedLifetime(registry) {}
        print("PASS R4 registry close")
    }

    do {
        let support = try folder("r6")
        let registry = CallJobRegistry()
        try registry.configurePersistence(directory: support)
        let job = registry.add(text: "테스트 수정해 줘", codingFolder: support.path)
        _ = registry.handoff(for: job.id)!
        registry.closePersistence()
        _ = registry.finishCoding(job.id, summary: "late")
        let fresh = CallJobRegistry()
        try fresh.configurePersistence(directory: support)
        try require(fresh.job(job.id)?.state == .failed && fresh.job(job.id)?.result == nil,
                    "R6 a fresh registry does not see the late finish")
        withExtendedLifetime(registry) {}
        print("PASS R6 late write")
    }

    do {
        let support = try folder("r8")
        let registry = CallJobRegistry()
        try registry.configurePersistence(directory: support)
        let job = registry.add(text: "테스트 수정해 줘", codingFolder: support.path)
        let handoff = registry.handoff(for: job.id)!
        registry.closePersistence()
        var run = codingRun(job, opening: handoff.openingID, folder: support)
        run.phase = .running
        run.providerSession = "legacy-thread"
        try writeLegacyCodingManifest(support.appendingPathComponent("swarm-v2"), job: job.durableID, run: run)
        let fresh = CallJobRegistry()
        try fresh.configurePersistence(directory: support)
        let restored = fresh.job(job.id)
        try require(restored?.interrupted == true && restored?.state == .failed && restored?.codingRun == run,
                    "R8 an old manifest with a bound coding run, transcript and laneQueued opens and recovers the job")
        withExtendedLifetime(registry) {}
        print("PASS R8 old manifest")
    }

    do {
        let envelope = try JSONSerialization.jsonObject(with: try manifest(formatSupport)) as? [String: Any]
        let payload = (envelope?["payload"] as? String).flatMap { Data(base64Encoded: $0) }
        let decoded = try payload.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        try require(decoded?["version"] as? Int == 2, "R7 the manifest written by this build decodes with version 2")
        print("PASS R7 format")
    }
    print("DARVIS_SWARM_RESTART_OK")
}

func writeLegacyCodingManifest(_ swarm: URL, job: UUID, run: CodingRun) throws {
    let url = swarm.appendingPathComponent("manifest.json")
    guard var envelope = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
          let payload = (envelope["payload"] as? String).flatMap({ Data(base64Encoded: $0) }),
          var manifest = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
          var entries = manifest["jobs"] as? [[String: Any]],
          let index = entries.firstIndex(where: { (($0["identity"] as? [String: Any])?["job"] as? String) == job.uuidString }),
          var saved = entries[index]["job"] as? [String: Any],
          var legacyRun = try JSONSerialization.jsonObject(with: JSONEncoder().encode(run)) as? [String: Any]
    else { throw CheckError.failed("legacy manifest: job entry not found") }
    legacyRun["transcript"] = ["relativePath": "sessions/legacy.jsonl", "device": 1, "inode": 2, "byteOffset": 0, "isAtEnd": false,
                               "sessionID": "legacy-thread", "matchedRequest": true, "completed": false, "aborted": false,
                               "pendingMarker": false] as [String: Any]
    saved["codingRun"] = legacyRun
    saved["laneQueued"] = true
    saved["state"] = "running"
    saved["interrupted"] = false
    entries[index]["job"] = saved
    entries[index]["receipt"] = "bound"
    manifest["jobs"] = entries
    let bytes = try JSONSerialization.data(withJSONObject: manifest)
    envelope["payload"] = bytes.base64EncodedString()
    envelope["digest"] = bytes.sha256Hex
    try JSONSerialization.data(withJSONObject: envelope).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

@MainActor
private func swarmRestartLockProbe(_ support: URL) async throws -> String {
    let result = support.appendingPathComponent("lock-probe.txt")
    try? FileManager.default.removeItem(at: result)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    process.arguments = ["--swarm-child", "lock-probe", support.path]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() } }
    for _ in 0..<1000 {
        if !process.isRunning { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    guard !process.isRunning, process.terminationStatus == 0 else { throw CheckError.failed("lock-probe child did not exit cleanly") }
    return try String(contentsOf: result, encoding: .utf8)
}
