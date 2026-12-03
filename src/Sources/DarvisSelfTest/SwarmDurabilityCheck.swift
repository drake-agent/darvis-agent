import Foundation
import Darwin
import DarvisCore
import DarvisHost
import DarvisUI
#if canImport(SQLite3)
import SQLite3
#endif

private let swarmTaskID = UUID(uuidString: "12121212-1212-1212-1212-121212121212")!

@MainActor
func swarmDurabilityChild(_ mode: String, directory: URL) async throws {
    guard directory.standardizedFileURL.path.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path + "/") else {
        throw CheckError.failed("swarm crash child requires isolated temporary storage")
    }
    setenv("DARVIS_MEMORY_DIRECTORY", directory.appendingPathComponent("memory").path, 1)
    if try await swarmPersistenceFailureChild(mode, directory: directory) { return }
    if mode == "lock-probe" {
        let outcome: String
        do { _ = try SwarmStore(directory: directory); outcome = "acquired" } catch SwarmStore.Failure.locked { outcome = "locked" }
        try outcome.write(to: directory.appendingPathComponent("lock-probe.txt"), atomically: true, encoding: .utf8)
        return
    }
    func crash() -> Never { kill(getpid(), SIGKILL); _exit(99) }
    func effect() throws {
        let file = directory.appendingPathComponent("effects.txt")
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try (old + "effect\n").write(to: file, atomically: true, encoding: .utf8)
    }
    #if canImport(SQLite3)
    if mode == "legacy-hot" || mode == "legacy-lock" || mode == "legacy-wal" {
        do {
            let log = CallJobSQLiteLog(directory: directory)!
            log.save(CallJobCheckpoint(id: "7", phase: "start", lane: .research, kind: "conversation",
                                      text: "legacy weather " + String(repeating: "original ", count: 2000), usesScreen: false, state: .running))
        }
        var db: OpaquePointer?
        guard sqlite3_open(directory.appendingPathComponent("call-jobs/jobs.sqlite").path, &db) == SQLITE_OK else { throw CheckError.failed("legacy fixture open") }
        defer { sqlite3_close(db) }
        if mode == "legacy-wal" {
            guard sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; UPDATE checkpoints SET payload=replace(payload,'legacy weather','WAL weather');", nil, nil, nil) == SQLITE_OK else { throw CheckError.failed("legacy WAL fixture") }
            crash()
        }
        guard sqlite3_exec(db, "PRAGMA cache_size=5; BEGIN IMMEDIATE; UPDATE checkpoints SET payload='uncommitted damage';", nil, nil, nil) == SQLITE_OK else { throw CheckError.failed("legacy fixture transaction") }
        if mode == "legacy-lock" {
            try Data("ready".utf8).write(to: directory.appendingPathComponent("ready"))
            while true { try await Task.sleep(for: .milliseconds(50)) }
        }
        guard sqlite3_db_cacheflush(db) == SQLITE_OK else { throw CheckError.failed("legacy fixture spill") }
        crash()
    }
    if mode == "legacy-snapshot-crash" {
        CallJobSQLiteLog.migrationSnapshotReady = { crash() }
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: directory) { try CallJobSQLiteLog.migrationRows(directory: directory) }
        throw CheckError.failed("snapshot did not crash")
    }
    #endif
    if mode == "retention-before-crash" || mode == "retention-after-crash" {
        let store = try SwarmStore(directory: directory, quota: 256 * 1024)
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        store.beforeWrite = { point in
            if point == (mode == "retention-before-crash" ? .reclamation : .reclaimed) { crash() }
        }
        _ = jobs.add(text: String(repeating: "large input ", count: 18_000))
        throw CheckError.failed("retention did not crash")
    }
    if mode == "migration-crash" {
        let store = try SwarmStore(directory: directory)
        store.beforeWrite = { point in if point == .migration { crash() } }
        try store.migrate([legacySwarmRow()])
        throw CheckError.failed("migration did not crash")
    }
    let model = DarvisViewModel()
    try model.callJobs.configurePersistence(directory: directory)
    model.isConnected = true
    switch mode {
    case "accepted-crash":
        _ = model.callJobs.add(text: "테스트 수정해 줘")
        crash()
    case "bound-crash":
        let job = model.callJobs.add(text: "weather")
        _ = model.callJobs.handoff(for: job.id)
        try effect()
        model.callJobs.bind(id: job.id, taskID: swarmTaskID, requestID: UUID())
        crash()
    case "complete":
        let research = model.callJobs.add(text: "weather")
        _ = model.callJobs.handoff(for: research.id)
        let record = TaskRecord(id: swarmTaskID, kind: .conversation, title: "weather", prompt: "weather", target: "Darvis",
                                status: .completed, result: "research detail retained")
        model.callJobs.bind(id: research.id, taskID: record.id, requestID: record.requestID)
        _ = model.callJobs.apply(record)
        _ = model.launchCallJob("테스트 수정해 줘")
        for _ in 0..<300 {
            if model.callJobs.job("2")?.state.isTerminal == true { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CheckError.failed("coding did not settle")
    case "recover":
        model.resumeCallJobs()
        for _ in 0..<300 {
            if !model.callJobs.jobs.contains(where: { $0.state.isActive }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(!model.callJobs.jobs.contains(where: { $0.state.isActive }), "relaunch settles accepted work")
        let states = model.callJobs.jobs.map { $0.state.rawValue + ($0.interrupted ? ":interrupted" : "") }.joined(separator: ",")
        try states.write(to: directory.appendingPathComponent("recovered.txt"), atomically: true, encoding: .utf8)
    default: throw CheckError.failed("unknown swarm child")
    }
}

private func legacySwarmRow() -> CallJobCheckpoint {
    CallJobCheckpoint(id: "7", phase: "start", lane: .research, kind: "conversation", text: "legacy work",
                      usesScreen: true, state: .running, parentTaskID: swarmTaskID)
}

@MainActor
func swarmDurabilityCheck() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("swarm-m2-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func rejects(_ label: String, _ action: () throws -> Void) throws {
        var rejected = false
        do { try action() } catch { rejected = true }
        try require(rejected, label)
    }
    func child(_ mode: String, _ directory: URL, crash: Bool = false) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = ["--swarm-child", mode, directory.path]
        process.standardOutput = FileHandle.nullDevice
        let diagnostic = directory.appendingPathComponent("child-\(mode).log")
        _ = fm.createFile(atPath: diagnostic.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let errors = try FileHandle(forWritingTo: diagnostic)
        defer { try? errors.close() }
        process.standardError = errors
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() } }
        for _ in 0..<1000 {
            if !process.isRunning { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(!process.isRunning, "\(mode) child exits within deadline")
        let expected = crash ? process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL
                             : process.terminationStatus == 0
        if !expected { print("Child failure: " + String(((try? String(contentsOf: diagnostic, encoding: .utf8)) ?? "").prefix(2000))) }
        try require(expected, "\(mode) actual subprocess outcome")
    }
    func effects(_ directory: URL) -> String {
        (try? String(contentsOf: directory.appendingPathComponent("effects.txt"), encoding: .utf8)) ?? ""
    }

    let accepted = try folder("accepted")
    try await child("accepted-crash", accepted, crash: true)
    try await child("recover", accepted)
    try await child("recover", accepted)
    try require(effects(accepted).isEmpty && (try String(contentsOf: accepted.appendingPathComponent("recovered.txt"), encoding: .utf8)) == "failed",
                "accepted coding work survives SIGKILL and fails closed across two relaunches, with no external effect")
    for mode in ["bound-crash"] {
        let path = try folder(mode)
        try await child(mode, path, crash: true)
        try await child("recover", path)
        try await child("recover", path)
        try require(effects(path) == "effect\n" && (try String(contentsOf: path.appendingPathComponent("recovered.txt"), encoding: .utf8)) == "failed:interrupted",
                    "\(mode): ambiguous external effect is exposed as interrupted, never replayed")
    }

    let completed = try folder("completed")
    try await child("complete", completed)
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: completed)
        try require(jobs.startPlan(for: "1") == .followUpResearch(swarmTaskID), "relaunched research dispatch plans use retained host context")
        try require(jobs.researchFollowUpID == swarmTaskID && jobs.swarm.coding.contextArtifact == nil,
                    "successful research host reference survives a process relaunch; the unstarted coding job leaves no context")
        try require(jobs.jobs.map(\.result) == ["research detail retained", nil] && jobs.job("2")?.state == .failed
                    && jobs.job("2")?.summary == "연결되지 않았어요" && jobs.nextSpokenID == "3",
                    "immutable output pointers restore the research detail, the unstarted coding job and spoken numbering")
        try require(try jobs.readDetail(for: "1") == "research detail retained", "production detail retrieval follows the validated pointer")
        let report = CallJobReport.make(id: "1", text: "research detail retained", artifact: jobs.job("1")?.detailArtifact)
        try require(fm.fileExists(atPath: completed.appendingPathComponent(report.detailPath).path), "durable report points to a written artifact")
        try require(jobs.swarm.research.contextArtifact == jobs.job("1")?.detailArtifact,
                    "research manifest points to its completed detail artifact")
        let durableID = jobs.job("1")?.durableID
        _ = jobs.reopen("1", parent: swarmTaskID)
        try require(jobs.job("1")?.durableID == durableID, "correction keeps durable identity and creates a new message")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: completed)
        try require(jobs.job("1")?.interrupted == true && jobs.researchFollowUpID == swarmTaskID,
                    "restart during a correction retains the previous successful research context")
    }

    let earlyRecord = try folder("early-record")
    let earlyTask = TaskRecord(kind: .conversation, title: "early", prompt: "weather", target: "Darvis",
                               status: .completed, result: "early result")
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: earlyRecord)
        let job = jobs.add(text: "weather")
        _ = jobs.handoff(for: job.id)
        try require(jobs.prepareRequest(id: job.id, openingID: job.openingID, requestID: earlyTask.requestID), "host correlation commits before submission")
        try require(jobs.apply(earlyTask) && jobs.job(job.id)?.taskID == earlyTask.id && jobs.researchFollowUpID == earlyTask.id,
                    "a host refresh before submit returns retains the correlated task and successful context")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: earlyRecord)
        try require(jobs.researchFollowUpID == earlyTask.id, "early host completion retains context across restart")
    }
    for status in [TaskStatus.awaitingApproval, .awaitingInput] {
        let path = try folder("early-\(status.rawValue)")
        let record = TaskRecord(kind: .conversation, title: "early approval", prompt: "weather", target: "Darvis", status: status)
        do {
            let store = try SwarmStore(directory: path)
            try store.migrate([])
            let jobs = CallJobRegistry()
            try jobs.attach(store)
            let job = jobs.add(text: "weather")
            _ = jobs.handoff(for: job.id)
            try require(jobs.prepareRequest(id: job.id, openingID: job.openingID, requestID: record.requestID),
                        "\(status): request correlation commits before host approval")
            _ = jobs.apply(record)
            try require(jobs.job(job.id)?.state == .needsApproval && jobs.job(job.id)?.taskID == record.id
                        && jobs.persistenceError == nil && store.entries[0].receipt == .bound,
                        "\(status): refresh before bind commits a valid bound approval receipt")
        }
        for _ in 0..<2 {
            let jobs = CallJobRegistry()
            try jobs.configurePersistence(directory: path)
            try require(jobs.job("1")?.interrupted == true && jobs.job("1")?.taskID == record.id
                        && jobs.job("1")?.requestID == record.requestID && jobs.persistenceError == nil
                        && jobs.releaseNext() == nil && jobs.handoff(for: "1") == nil,
                        "\(status): repeated restart retains the binding without replay or corruption")
        }
    }

    for (text, expected) in [("13번 멈춰", "13"), ("23 번에 추가해", "23"), (" 123 ", "123"),
                             ("작업13번", "13"), ("0013번", "13"), ("\(Int.max)번", String(Int.max))] {
        try require(CallJobRef.explicitID(text) == expected, "unbounded spoken numeric reference: \(text)")
    }
    for text in ["0", "0번", "-13", "+13", "-13번", "+13번", "1.13번", "x13번", "13번2", "13번째",
                 "\(Int.max)0", "\(Int.max)0번", "99999999999999999999999999999999999999999913번"] {
        try require(CallJobRef.explicitID(text) == nil, "invalid or overflowing number cannot select a suffix: \(text)")
    }
    let numbered = try folder("numbered")
    var thirteenth: SwarmJobIdentity!
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: numbered)
        for _ in 1...12 {
            let job = jobs.add(text: "테스트 수정해 줘")
            _ = jobs.handoff(for: job.id)
            _ = jobs.finishCoding(job.id, summary: "saved result")
        }
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: numbered)
        let job = jobs.add(text: "테스트 수정해 줘")
        _ = jobs.add(text: "함수 수정해 줘")
        try require(job.id == "13", "spoken numbering continues beyond twelve after restart")
        thirteenth = SwarmJobIdentity(namespace: jobs.namespace!, job: job.durableID)
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: numbered)
        let snapshots = jobs.snapshots(activeOnly: false)
        let action = CallFrontDesk.decide(CallFrontDesk.rules("13번 멈춰", jobs: snapshots), jobs: snapshots)
        guard case .cancel(let id, _) = action, id == "13" else { throw CheckError.failed("spoken cancellation missed job 13") }
        jobs.markCancelled(id)
        try require(jobs.job("13")?.state == .cancelled && jobs.job("14")?.state == .queued
                    && jobs.job("13")?.durableID == thirteenth.job && jobs.namespace == thirteenth.namespace,
                    "spoken cancellation after restart targets job 13 and preserves its durable identity")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: numbered)
        try require(jobs.job("13")?.state == .cancelled && jobs.job("13")?.durableID == thirteenth.job
                    && jobs.nextSpokenID == "15" && jobs.jobs.count == 14,
                    "cancellation, complete history and stable numbering survive another restart")
    }
    let numberLimit = try folder("number-limit")
    do {
        let store = try SwarmStore(directory: numberLimit)
        try store.migrate([CallJobCheckpoint(id: String(Int.max - 1), phase: "done", lane: .coding, kind: "conversation",
                                             text: "old", usesScreen: false, state: .done)])
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        let refused = jobs.add(text: "weather")
        try require(refused.state == .failed && jobs.persistenceError != nil && jobs.jobs.isEmpty
                    && jobs.handoff(for: refused.id) == nil && store.entries.isEmpty,
                    "exhausted spoken counter fails closed without overflow, wraparound or a new receipt")
    }
    let growth = try folder("retention-growth")
    var retainedCoding: SwarmArtifact!
    var lastCoding = ""
    var highWater = ""
    func ownedSize(_ path: URL) throws -> Int {
        let manifest = path.appendingPathComponent("swarm-v2/manifest.json")
        let files = try fm.contentsOfDirectory(at: path.appendingPathComponent("swarm-v2/artifacts"), includingPropertiesForKeys: [.fileSizeKey])
        return try files.reduce(Data(contentsOf: manifest).count) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
    }
    do {
        let store = try SwarmStore(directory: growth, quota: 256 * 1024)
        try store.migrate([])
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        let research = jobs.add(text: "weather")
        _ = jobs.handoff(for: research.id)
        let completed = TaskRecord(id: swarmTaskID, kind: .conversation, title: "weather", prompt: "weather", target: "Darvis",
                                   status: .completed, result: "pinned research result")
        jobs.bind(id: research.id, taskID: completed.id, requestID: completed.requestID)
        _ = jobs.apply(completed)
        let bound = jobs.add(text: "in flight research")
        _ = jobs.handoff(for: bound.id)
        jobs.bind(id: bound.id, taskID: UUID(), requestID: UUID())
        _ = jobs.add(text: "accepted pending research")
        for index in 0..<96 {
            let job = jobs.add(text: "테스트 수정해 줘")
            guard jobs.handoff(for: job.id) != nil else { throw CheckError.failed("retention blocked admitted work at \(index)") }
            _ = jobs.finishCoding(job.id, summary: "result \(index) " + String(repeating: "c", count: 8_000))
            guard jobs.persistenceError == nil else { throw CheckError.failed("retention completion failed at \(index)") }
            guard jobs.markDelivered(job.id) else { throw CheckError.failed("retention delivery failed at \(index)") }
            lastCoding = job.id
        }
        for index in 0..<40 {
            guard jobs.reopen(lastCoding) != nil else { throw CheckError.failed("retention blocked correction \(index)") }
            _ = jobs.finishCoding(lastCoding, summary: "correction \(index) " + String(repeating: "d", count: 8_000))
            guard jobs.persistenceError == nil else { throw CheckError.failed("retention correction failed \(index)") }
        }
        retainedCoding = jobs.job(lastCoding)?.detailArtifact
        highWater = jobs.nextSpokenID
        try require(jobs.jobs.count <= SwarmStore.retainedTerminalJobs + 4 && jobs.job("1")?.result == "pinned research result"
                    && store.entries.first(where: { $0.job.id == "2" })?.receipt == .bound
                    && store.entries.first(where: { $0.job.id == "3" })?.receipt == .accepted,
                    "bounded repeated completions and corrections preserve pinned context, in-flight and accepted work")
        try require(try ownedSize(growth) < 200_000, "terminal artifacts and correction history stay bounded below quota")
        jobs.markDelivered(lastCoding)
        jobs.markPushed(lastCoding, state: .done)
        jobs.markDecisionNotified(lastCoding)
        store.beforeWrite = { _ in throw CheckError.failed("unchanged state wrote again") }
        jobs.markDelivered(lastCoding)
        jobs.markPushed(lastCoding, state: .done)
        jobs.markDecisionNotified(lastCoding)
        _ = jobs.apply(completed)
        try require(jobs.persistenceError == nil, "unchanged delivery flags and task updates perform no writes")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: growth)
        try require(jobs.researchFollowUpID == swarmTaskID && jobs.swarm.coding.contextArtifact == retainedCoding
                    && jobs.job("2")?.interrupted == true && jobs.job("3")?.state == .queued
                    && jobs.nextSpokenID == highWater && (try jobs.readDetail(for: lastCoding))?.hasPrefix("correction 39 ") == true,
                    "restart after retention preserves both contexts, ambiguous work, pending work, result pointers and numbering")
    }
    let pressure = try folder("retention-pressure")
    try fm.copyItem(at: growth.appendingPathComponent("swarm-v2"), to: pressure.appendingPathComponent("swarm-v2"))
    do {
        let store = try SwarmStore(directory: pressure, quota: 256 * 1024)
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        let job = jobs.add(text: String(repeating: "large input ", count: 18_000))
        try require(jobs.persistenceError == nil && jobs.handoff(for: job.id) != nil && (try ownedSize(pressure)) <= 256 * 1024,
                    "quota pressure reclaims only settled history and admits a new job within the ordinary quota")
        try require(jobs.job("3")?.state == .queued && jobs.job("2")?.interrupted == true
                    && jobs.swarm.coding.contextArtifact == retainedCoding,
                    "pressure reclamation keeps accepted, interrupted and successful context references")
    }
    let readOnlyRetention = try folder("retention-write-blocked")
    try fm.copyItem(at: growth.appendingPathComponent("swarm-v2"), to: readOnlyRetention.appendingPathComponent("swarm-v2"))
    do {
        let directory = readOnlyRetention.appendingPathComponent("swarm-v2")
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        let store = try SwarmStore(directory: readOnlyRetention, quota: 128 * 1024)
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        try require(try jobs.readDetail(for: "1") == "pinned research result" && jobs.persistenceError == nil,
                    "startup retention write failure leaves validated saved results readable")
        let job = jobs.add(text: "weather")
        try require(job.state == .failed && jobs.handoff(for: job.id) == nil,
                    "blocked maintenance cannot bypass the acceptance write guard")
    }
    for mode in ["retention-before-crash", "retention-after-crash"] {
        let path = try folder(mode)
        try fm.copyItem(at: growth.appendingPathComponent("swarm-v2"), to: path.appendingPathComponent("swarm-v2"))
        try await child(mode, path, crash: true)
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: path)
        try require(jobs.job("2")?.interrupted == true && jobs.job("3")?.state == .queued
                    && jobs.researchFollowUpID == swarmTaskID && jobs.swarm.coding.contextArtifact == retainedCoding
                    && (try jobs.readDetail(for: "1")) == "pinned research result" && jobs.nextSpokenID == highWater,
                    "\(mode): transactional reclamation preserves all pinned work across SIGKILL")
        try require(jobs.add(text: "테스트 수정해 줘").state == .running && jobs.persistenceError == nil,
                    "\(mode): a subsequent launch can still accept work")
    }
    for point in [SwarmStore.WritePoint.reclamation, .reclaimed, .directorySync] {
        let path = try folder("retention-failure-\(point)")
        try fm.copyItem(at: growth.appendingPathComponent("swarm-v2"), to: path.appendingPathComponent("swarm-v2"))
        do {
            let store = try SwarmStore(directory: path, quota: 256 * 1024)
            let jobs = CallJobRegistry()
            try jobs.attach(store)
            store.beforeWrite = { if $0 == point { throw CocoaError(.fileWriteOutOfSpace) } }
            let job = jobs.add(text: String(repeating: "large input ", count: 18_000))
            try require(job.state == .failed && jobs.persistenceError != nil && jobs.handoff(for: job.id) == nil,
                        "\(point): reclamation failure cannot acknowledge or dispatch new work")
            let readable = try jobs.jobs.filter { $0.detailArtifact != nil }.allSatisfy { try jobs.readDetail(for: $0.id) != nil }
            try require(readable, "\(point): a failed write leaves no live pointers to reclaimed artifacts")
        }
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: path)
        try require(jobs.job("3")?.state == .queued && jobs.job("2")?.interrupted == true
                    && jobs.swarm.coding.contextArtifact == retainedCoding && jobs.add(text: "weather").id == highWater,
                    "\(point): failed reclamation leaves pinned work and acceptance recoverable")
    }

    let steering = try folder("steering")
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: steering)
        _ = jobs.add(text: "first research")
        let pending = jobs.add(text: "second research")
        jobs.noteSteer(pending.id, "corrected research")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: steering)
        try require(jobs.job("2")?.text == "second research" && jobs.job("2")?.steerText == "corrected research",
                    "accepted work and its pending correction both survive restart")
        _ = jobs.releaseNext()
        let handoff = jobs.handoff(for: "1")
        try require(handoff?.identity?.namespace == jobs.namespace && handoff?.identity?.job == jobs.job("1")?.durableID,
                    "production handoff carries the stable namespace and job UUID")
    }
    let security = try folder("security")
    var reference: SwarmArtifact!
    var identity: SwarmJobIdentity!
    do {
        let store = try SwarmStore(directory: security)
        try store.migrate([])
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        let job = jobs.add(text: "테스트 수정해 줘")
        _ = jobs.handoff(for: job.id)
        let fakeKeyKind = "PRIVATE KEY"
        _ = jobs.finishCoding(job.id, summary: "detail password=supersecret123\n-----BEGIN \(fakeKeyKind)-----\nnot-for-disk\n-----END \(fakeKeyKind)-----")
        reference = jobs.job(job.id)?.detailArtifact
        identity = store.entries[0].identity
        let body = try store.read(reference, for: identity)
        try require(!body.contains("supersecret") && !body.contains("not-for-disk") && body.contains(SecretText.mark), "shared credential filter runs before artifact creation")
        try rejects("foreign namespace rejected") {
            _ = try store.read(reference, for: SwarmJobIdentity(namespace: UUID(), job: identity.job))
        }
        try rejects("foreign job rejected") {
            _ = try store.read(reference, for: SwarmJobIdentity(namespace: identity.namespace, job: UUID()))
        }
        try rejects("a concurrent process owner cannot acquire the namespace") { _ = try SwarmStore(directory: security) }
        let pending = jobs.add(text: "weather original")
        let input = store.entries.first { $0.job.id == pending.id }!.input
        jobs.noteSteer(pending.id, "weather correction")
        let updated = store.entries.first { $0.job.id == pending.id }!
        try require(updated.input == input && (try store.read(input, for: updated.identity)) == "weather original"
                    && updated.steering != nil, "a correction retains the immutable accepted payload and a separate pointer")
        let sensitive = jobs.add(text: "password=supersecret123")
        try require(sensitive.state == .failed && jobs.handoff(for: sensitive.id) == nil,
                    "credential-bearing input is refused before external dispatch")
        for url in [store.directory, store.directory.appendingPathComponent("artifacts")] {
            let mode = (try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue
            try require(mode == 0o700, "namespace directories are private")
        }
        let files = try fm.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)
            + fm.contentsOfDirectory(at: store.directory.appendingPathComponent("artifacts"), includingPropertiesForKeys: nil)
        for url in files {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            if attributes[.type] as? FileAttributeType == .typeRegular {
                try require((attributes[.posixPermissions] as! NSNumber).intValue == 0o600, "stored file is private")
                let bytes = try Data(contentsOf: url)
                let decoded: Data
                if url.lastPathComponent == "manifest.json" {
                    let envelope = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
                    decoded = Data(base64Encoded: envelope["payload"] as! String)!
                } else { decoded = bytes }
                let text = String(decoding: decoded, as: UTF8.self)
                try require(!text.contains("supersecret123") && !text.contains("not-for-disk"), "no credential bytes in stored files or decoded manifests")
            }
        }
    }
    let artifactURL = security.appendingPathComponent("swarm-v2/artifacts/\(reference.id.uuidString)")
    try Data("tampered".utf8).write(to: artifactURL)
    try rejects("corrupt immutable artifact prevents opening the namespace") { _ = try SwarmStore(directory: security) }
    try fm.removeItem(at: artifactURL)
    try fm.createSymbolicLink(at: artifactURL, withDestinationURL: accepted.appendingPathComponent("effects.txt"))
    try rejects("artifact symlink rejected without reading its target") { _ = try SwarmStore(directory: security) }

    let missing = try folder("missing-manifest")
    try fm.copyItem(at: completed.appendingPathComponent("swarm-v2"), to: missing.appendingPathComponent("swarm-v2"))
    try fm.removeItem(at: missing.appendingPathComponent("swarm-v2/manifest.json"))
    try rejects("missing manifest with existing artifacts cannot reset the namespace") { _ = try SwarmStore(directory: missing) }
    let foreign = try folder("foreign")
    try fm.copyItem(at: completed.appendingPathComponent("swarm-v2"), to: foreign.appendingPathComponent("swarm-v2"))
    try Data(UUID().uuidString.utf8).write(to: foreign.appendingPathComponent("swarm-v2/namespace"))
    try rejects("manifest from another namespace is rejected") { _ = try SwarmStore(directory: foreign) }
    let corrupt = try folder("corrupt")
    try fm.copyItem(at: completed.appendingPathComponent("swarm-v2"), to: corrupt.appendingPathComponent("swarm-v2"))
    try Data("broken".utf8).write(to: corrupt.appendingPathComponent("swarm-v2/manifest.json"))
    let disabled = DarvisViewModel()
    try rejects("corrupt manifest fails production configuration") { try disabled.callJobs.configurePersistence(directory: corrupt) }
    var dispatched = false
    try require(disabled.launchCallJob("테스트 수정해 줘") == nil && !dispatched, "storage initialization failure disables dispatch")

    let quota = try folder("quota")
    do {
        let store = try SwarmStore(directory: quota, quota: 12_000)
        try store.migrate([])
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        let job = jobs.add(text: String(repeating: "large input ", count: 2000))
        try require(job.state == .failed && jobs.persistenceError != nil && jobs.handoff(for: job.id) == nil,
                    "quota exhaustion cannot acknowledge or dispatch work")
    }
    do {
        let store = try SwarmStore(directory: quota)
        try require(store.entries.isEmpty, "failed acceptance leaves the committed mailbox unchanged")
    }

    let fullQuota = try folder("full-quota-restart")
    try await child("complete", fullQuota)
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: fullQuota)
        _ = jobs.add(text: "함수 수정해 줘")
    }
    let fullManifest = fullQuota.appendingPathComponent("swarm-v2/manifest.json")
    var committedBytes = try Data(contentsOf: fullManifest)
    let artifacts = try fm.contentsOfDirectory(at: fullQuota.appendingPathComponent("swarm-v2/artifacts"), includingPropertiesForKeys: [.fileSizeKey])
    let fullBudget = try artifacts.reduce(committedBytes.count) { total, file in
        total + (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }
    for attempt in [1, 0] {
        let store = try SwarmStore(directory: fullQuota, quota: fullBudget)
        store.beforeWrite = { _ in throw CheckError.failed("startup must not write") }
        let model = DarvisViewModel()
        try model.callJobs.attach(store)
        store.beforeWrite = nil
        try require(model.callJobs.persistenceError == nil && model.callJobs.job("3")?.state == .queued
                    && model.callJobs.jobs.filter({ $0.id != "2" }).count == 2 && (try Data(contentsOf: fullManifest)) == committedBytes,
                    "at quota, restart loads all history and accepted work without rewriting the manifest")
        let dispatches = 0
        if attempt == 0 {
            model.isConnected = true
            model.resumeCallJobs()
            for _ in 0..<100 {
                if model.callJobs.persistenceError != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
        } else {
            try require(model.launchCallJob("테스트 수정해 줘") == nil, "at quota, new work is not acknowledged")
        }
        try require(model.callJobs.persistenceError != nil && dispatches == 0 && store.entries.first(where: { $0.job.id == "3" })?.receipt == .accepted,
                    "at quota, both accepted dispatch and new acceptance fail closed without external effects")
        try require(try model.callJobs.readDetail(for: "1") == "research detail retained"
                    && model.callJobs.researchFollowUpID == swarmTaskID,
                    "saved results and the research context remain readable after a quota failure")
        committedBytes = try Data(contentsOf: fullManifest)
    }
    try await child("recover", fullQuota)
    try require(effects(fullQuota).isEmpty, "with write capacity restored, previously accepted coding work fails closed without effects")

    for point in [SwarmStore.WritePoint.artifact, .manifest] {
        let path = try folder("write-\(point)")
        do {
            let store = try SwarmStore(directory: path)
            try store.migrate([])
            let jobs = CallJobRegistry()
            try jobs.attach(store)
            store.beforeWrite = { if $0 == point { throw CocoaError(.fileWriteOutOfSpace) } }
            let job = jobs.add(text: "weather")
            try require(job.state == .failed && jobs.handoff(for: job.id) == nil, "\(point) write failure closes dispatch")
        }
        do {
            let store = try SwarmStore(directory: path)
            try require(store.entries.isEmpty, "\(point) write failure retains the previous atomic manifest")
        }
    }
    let realWriteFailure = try folder("rename-failure")
    do {
        let store = try SwarmStore(directory: realWriteFailure)
        try store.migrate([])
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        let manifest = store.directory.appendingPathComponent("manifest.json")
        let preserved = store.directory.appendingPathComponent("test-preserved.json")
        store.beforeWrite = { point in
            if point == .manifest {
                try fm.moveItem(at: manifest, to: preserved)
                try fm.createDirectory(at: manifest, withIntermediateDirectories: false)
            }
        }
        defer { try? fm.removeItem(at: manifest); try? fm.moveItem(at: preserved, to: manifest) }
        let job = jobs.add(text: "weather")
        try require(job.state == .failed && jobs.handoff(for: job.id) == nil, "real filesystem write failure prevents dispatch")
    }
    do {
        let store = try SwarmStore(directory: realWriteFailure)
        try require(store.entries.isEmpty, "real filesystem failure preserves committed work")
    }
    let completionQuota = try folder("completion-quota")
    do {
        let store = try SwarmStore(directory: completionQuota, quota: 16_000)
        try store.migrate([])
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        let job = jobs.add(text: "테스트 수정해 줘")
        _ = jobs.handoff(for: job.id)
        _ = jobs.finishCoding(job.id, summary: String(repeating: "large output ", count: 2000))
        try require(jobs.persistenceError != nil && store.entries[0].receipt == .dispatching,
                    "quota exhaustion at completion retains the uncertain external-effect receipt")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: completionQuota)
        try require(jobs.job("1")?.interrupted == true && jobs.swarm.coding.contextArtifact == nil,
                    "failed completion write cannot claim success or replay work after restart")
    }
    let beforeDispatch = try folder("before-dispatch")
    do {
        let store = try SwarmStore(directory: beforeDispatch)
        try store.migrate([])
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        let job = jobs.add(text: "weather")
        store.beforeWrite = { if $0 == .manifest { throw CocoaError(.fileWriteNoPermission) } }
        try require(jobs.handoff(for: job.id) == nil && store.entries[0].receipt == .accepted,
                    "dispatch receipt write failure prevents adapter invocation and retains accepted work")
    }

    let migration = try folder("migration")
    try await child("migration-crash", migration, crash: true)
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: migration, legacy: { [legacySwarmRow()] })
        try require(jobs.job("7")?.interrupted == true && jobs.handoff(for: "7") == nil && jobs.researchFollowUpID == swarmTaskID,
                    "interrupted migration retries once and exposes legacy work without replay")
        let artifacts = try fm.contentsOfDirectory(atPath: migration.appendingPathComponent("swarm-v2/artifacts").path)
        try require(artifacts.count == 1, "interrupted migration removes its uncommitted artifact before retrying")
        let queued = jobs.add(text: "크롬 열어줘")
        try require(queued.state == .queued && jobs.handoff(for: queued.id) == nil, "interrupted screen work keeps the screen reserved")
        jobs.markCancelled("7")
        try require(jobs.releaseNext() == queued.id, "explicit cancellation releases the interrupted screen reservation")
        jobs.markCancelled(queued.id)
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: migration, legacy: { throw CheckError.failed("migration replayed") })
        try require(jobs.jobs.count == 2 && jobs.nextSpokenID == "9", "completed migration never rereads or duplicates legacy rows")
    }
    let degradedMigration = try folder("migration-directory-sync")
    do {
        let store = try SwarmStore(directory: degradedMigration)
        store.beforeWrite = { if $0 == .directorySync { throw CocoaError(.fileWriteOutOfSpace) } }
        try rejects("a degraded migration reports failure to startup") { try store.migrate([legacySwarmRow()]) }
        try require(store.migrationComplete && store.entries.count == 1 && store.entries[0].receipt == .interrupted,
                    "post-rename migration failure retains the committed marker and interrupted receipt")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: degradedMigration) { throw CheckError.failed("committed migration repeated") }
        try require(jobs.job("7")?.interrupted == true && jobs.releaseNext() == nil,
                    "restart after degraded migration neither imports twice nor dispatches legacy work")
    }
    #if canImport(SQLite3)
    let legacy = try folder("legacy")
    do {
        let log = CallJobSQLiteLog(directory: legacy)!
        log.save(legacySwarmRow())
        log.save(CallJobCheckpoint(id: "20", phase: "done", lane: .coding, kind: "conversation", text: "done", usesScreen: false, state: .done))
    }
    let legacyBytes = try Data(contentsOf: legacy.appendingPathComponent("call-jobs/jobs.sqlite"))
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: legacy) { try CallJobSQLiteLog.migrationRows(directory: legacy) }
        try require(jobs.jobs.count == 1 && jobs.nextSpokenID == "21", "real SQLite migration preserves the spoken-number high water mark")
        try require(try Data(contentsOf: legacy.appendingPathComponent("call-jobs/jobs.sqlite")) == legacyBytes,
                    "migration leaves the legacy source untouched")
    }
    let legacyContext = try folder("legacy-context")
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: legacyContext) {
            [CallJobCheckpoint(id: "30", phase: "done", lane: .research, kind: "conversation", text: "done",
                               usesScreen: false, state: .done, parentTaskID: swarmTaskID)]
        }
        try require(jobs.jobs.isEmpty && jobs.researchFollowUpID == swarmTaskID && jobs.nextSpokenID == "31",
                    "legacy completed research retains its available context without replaying an old result")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: legacyContext)
        try require(jobs.researchFollowUpID == swarmTaskID, "migrated completed research context survives the next restart")
    }
    for initialized in [false, true] {
        let emptyLegacy = try folder(initialized ? "legacy-no-checkpoints" : "legacy-zero-byte")
        try fm.createDirectory(at: emptyLegacy.appendingPathComponent("call-jobs"), withIntermediateDirectories: true)
        let source = emptyLegacy.appendingPathComponent("call-jobs/jobs.sqlite")
        try Data().write(to: source)
        if initialized {
            var db: OpaquePointer?
            guard sqlite3_open(source.path, &db) == SQLITE_OK else { throw CheckError.failed("empty schema fixture opens") }
            defer { sqlite3_close(db) }
            try require(sqlite3_exec(db, "CREATE TABLE unrelated (id INTEGER);", nil, nil, nil) == SQLITE_OK,
                        "readable legacy fixture has no checkpoints table")
        }
        let original = try Data(contentsOf: source)
        do {
            let jobs = CallJobRegistry()
            try jobs.configurePersistence(directory: emptyLegacy) { try CallJobSQLiteLog.migrationRows(directory: emptyLegacy) }
            try require(jobs.jobs.isEmpty && jobs.persistenceError == nil, "empty legacy database migrates without blocking work")
            _ = jobs.add(text: "테스트 수정해 줘")
        }
        try await child("recover", emptyLegacy)
        try await child("recover", emptyLegacy)
        try require(effects(emptyLegacy).isEmpty && (try Data(contentsOf: source)) == original,
                    "empty legacy source stays unchanged and newly accepted coding work fails closed across restarts")
    }
    let badLegacy = try folder("bad-legacy")
    try fm.createDirectory(at: badLegacy.appendingPathComponent("call-jobs"), withIntermediateDirectories: true)
    try Data("corrupt sqlite".utf8).write(to: badLegacy.appendingPathComponent("call-jobs/jobs.sqlite"))
    let badJobs = CallJobRegistry()
    try rejects("corrupt legacy SQLite blocks migration instead of silently dropping checkpoints") {
        try badJobs.configurePersistence(directory: badLegacy) { try CallJobSQLiteLog.migrationRows(directory: badLegacy) }
    }
    let hot = try folder("legacy-hot")
    try await child("legacy-hot", hot, crash: true)
    let hotSource = hot.appendingPathComponent("call-jobs/jobs.sqlite")
    let journalSource = hot.appendingPathComponent("call-jobs/jobs.sqlite-journal")
    let hotBytes = try Data(contentsOf: hotSource)
    let journalBytes = try Data(contentsOf: journalSource)
    do {
        var db: OpaquePointer?
        try require(sqlite3_open_v2(hotSource.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, "real hot journal opens read-only")
        defer { sqlite3_close(db) }
        let status = sqlite3_exec(db, "SELECT * FROM checkpoints", nil, nil, nil)
        try require(status == SQLITE_READONLY && sqlite3_extended_errcode(db) == (SQLITE_READONLY | (3 << 8)),
                    "real crashed pre-M2 SQLite needs rollback, reproducing READONLY_ROLLBACK")
    }
    try await child("legacy-snapshot-crash", hot, crash: true)
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: hot) { try CallJobSQLiteLog.migrationRows(directory: hot) }
        try require(jobs.job("7")?.interrupted == true && jobs.job("7")?.text.hasPrefix("legacy weather original") == true
                    && jobs.persistenceError == nil && jobs.add(text: "weather").id == "8",
                    "private snapshot rollback recovers accepted legacy work and enables new work after a migration crash")
        try require(try Data(contentsOf: hotSource) == hotBytes && Data(contentsOf: journalSource) == journalBytes
                    && !fm.fileExists(atPath: hot.appendingPathComponent("swarm-v2/legacy-snapshot").path),
                    "hot migration leaves original database/journal bytes intact and removes its private snapshot")
    }
    let wal = try folder("legacy-wal")
    try await child("legacy-wal", wal, crash: true)
    let walFiles = try fm.contentsOfDirectory(at: wal.appendingPathComponent("call-jobs"), includingPropertiesForKeys: nil)
    let walOriginals = try Dictionary(uniqueKeysWithValues: walFiles.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: wal) { try CallJobSQLiteLog.migrationRows(directory: wal) }
        try require(jobs.job("7")?.text.hasPrefix("WAL weather original") == true && jobs.job("7")?.interrupted == true,
                    "legacy WAL snapshot includes committed sidecar work")
        let unchanged = try walFiles.allSatisfy { try Data(contentsOf: $0) == walOriginals[$0.lastPathComponent] }
        try require(unchanged, "WAL migration leaves the original database, WAL and shared-memory bytes unchanged")
    }
    let malformed = try folder("legacy-malformed")
    do {
        let log = CallJobSQLiteLog(directory: malformed)!
        log.save(legacySwarmRow())
    }
    do {
        var db: OpaquePointer?
        try require(sqlite3_open(malformed.appendingPathComponent("call-jobs/jobs.sqlite").path, &db) == SQLITE_OK, "malformed fixture opens")
        defer { sqlite3_close(db) }
        let sql = #"INSERT INTO checkpoints VALUES ('8','start','{"id":"8","phase":"start","text":"recover this accepted prompt","state":"running","usesScreen":false}');"#
        try require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "malformed legacy row is written alongside valid work")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: malformed) { try CallJobSQLiteLog.migrationRows(directory: malformed) }
        try require(jobs.job("7")?.interrupted == true && jobs.job("9")?.interrupted == true
                    && jobs.job("9")?.text == "recover this accepted prompt" && jobs.job("9")?.summary?.contains("원본 번호 8, 행 2") == true
                    && jobs.persistenceError == nil && jobs.add(text: "weather").id == "10",
                    "malformed row becomes a visible interrupted placeholder without dropping valid or accepted work")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: malformed) { throw CheckError.failed("malformed rows migrated twice") }
        try require(jobs.job("9")?.interrupted == true && jobs.job("9")?.summary?.contains("원본 번호 8") == true,
                    "malformed-row notice survives restart without repeated imports")
    }
    let lockedLegacy = try folder("legacy-locked")
    let writer = Process()
    writer.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    writer.arguments = ["--swarm-child", "legacy-lock", lockedLegacy.path]
    writer.standardOutput = FileHandle.nullDevice
    writer.standardError = FileHandle.nullDevice
    try writer.run()
    defer { if writer.isRunning { kill(writer.processIdentifier, SIGKILL); writer.waitUntilExit() } }
    for _ in 0..<300 {
        if fm.fileExists(atPath: lockedLegacy.appendingPathComponent("ready").path) { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try require(fm.fileExists(atPath: lockedLegacy.appendingPathComponent("ready").path), "legacy writer holds a real SQLite transaction")
    do {
        let jobs = CallJobRegistry()
        try rejects("snapshot refuses an active legacy SQLite writer instead of copying inconsistent sidecars") {
            try jobs.configurePersistence(directory: lockedLegacy) { try CallJobSQLiteLog.migrationRows(directory: lockedLegacy) }
        }
    }
    kill(writer.processIdentifier, SIGKILL)
    writer.waitUntilExit()
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: lockedLegacy) { try CallJobSQLiteLog.migrationRows(directory: lockedLegacy) }
        try require(jobs.job("7")?.interrupted == true, "legacy migration retries after the writer releases its lock")
    }
    #endif
}
