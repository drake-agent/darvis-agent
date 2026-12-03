import Foundation
import Darwin
import DarvisCore
import DarvisUI

@MainActor
func swarmPersistenceFailureChild(_ mode: String, directory: URL) async throws -> Bool {
    guard mode.hasPrefix("failure-") else { return false }
    if try await swarmReopenFailureChild(mode, directory: directory) { return true }
    let fm = FileManager.default
    var quota = 32 * 1024 * 1024
    if mode.hasSuffix("-fullquota") {
        do {
            let jobs = CallJobRegistry()
            try jobs.configurePersistence(directory: directory)
            for _ in 0..<(mode == "failure-multiple-fullquota" ? 3 : 1) {
                _ = jobs.add(text: "테스트 수정해 줘 " + String(repeating: "input ", count: 2_000))
            }
        }
        let manifest = directory.appendingPathComponent("swarm-v2/manifest.json")
        let files = try fm.contentsOfDirectory(at: directory.appendingPathComponent("swarm-v2/artifacts"), includingPropertiesForKeys: [.fileSizeKey])
        quota = try files.reduce(Data(contentsOf: manifest).count) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
    }
    let store = try SwarmStore(directory: directory, quota: quota)
    try store.migrate([])
    let model = DarvisViewModel()
    try model.callJobs.attach(store)
    let effects = 0
    func fault(_ point: SwarmStore.WritePoint, occurrence: Int = 1, crash: Bool = false) {
        var seen = 0
        store.beforeWrite = {
            if $0 == point {
                seen += 1
                if seen == occurrence {
                    if crash { kill(getpid(), SIGKILL); _exit(99) }
                    throw CocoaError(.fileWriteOutOfSpace)
                }
            }
        }
    }
    if mode == "failure-steer-recover" {
        model.isConnected = true
        let output = directory.appendingPathComponent("steer-effects.json")
        let prompts = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: output))) ?? []
        model.resumeCallJobs()
        for _ in 0..<300 {
            if !model.callJobs.jobs.contains(where: { $0.state.isActive }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(!model.callJobs.jobs.contains(where: { $0.state.isActive }), "correction recovery settles all accepted jobs")
        try JSONEncoder().encode(prompts).write(to: output)
        return true
    }
    var observed: String
    if mode.hasPrefix("failure-accept-") {
        let boundary = String(mode.dropFirst("failure-accept-".count))
        let stray = store.directory.appendingPathComponent("artifacts/stray")
        if boundary == "cleanup" { try Data().write(to: stray) }
        defer { if boundary == "cleanup" { try? fm.removeItem(at: stray) } }
        switch boundary {
        case "artifact": fault(.artifact)
        case "manifest": fault(.manifest)
        case "sync": fault(.directorySync)
        case "cleanup-hook": fault(.cleanup)
        default: break
        }
        let id = model.launchCallJob("테스트 수정해 줘")
        for _ in 0..<10 { await Task.yield() }
        observed = "\(id ?? "refused"),\(model.callJobs.job("1")!.state.rawValue),\(effects)"
        try require(model.callJobs.persistenceError != nil && effects == 0, "\(mode): persistence error blocks the live adapter")
    } else if mode == "failure-multiple-fullquota" {
        try require(model.callJobs.job("3")?.state == .queued, "multiple full-quota fixture includes queued acceptance")
        try require(model.callJobs.markCancelled("1"), "first full-quota cancellation commits its replay barrier")
        model.callJobs.fail("2", "failed work")
        try require(model.callJobs.finishCoding("3", summary: "output"), "later full-quota completion also commits its replay barrier")
        try require(model.callJobs.jobs.allSatisfy { $0.state.isTerminal } && store.entries.allSatisfy { $0.receipt != .accepted },
                    "the reserve protects every accepted job after earlier terminal writes enlarged the manifest")
        observed = "all terminal"
    } else if mode.hasPrefix("failure-steer-") {
        _ = model.callJobs.add(text: "첫 번째 테스트 수정해 줘")
        _ = model.callJobs.add(text: "두 번째 테스트 수정해 줘")
        if mode.contains("degraded") { fault(.directorySync) }
        let job = model.callJobs.add(text: "원래 테스트 수정해 줘")
        let saved = mode.hasSuffix("-saved")
        if saved { model.callJobs.noteSteer(job.id, "저장된 테스트 수정해 줘") }
        if mode.contains("sticky") {
            fault(.manifest)
            model.callJobs.markDelivered("1")
        } else if mode.contains("commit-sync") { fault(.directorySync) }
        else if !mode.contains("degraded") { fault(.manifest) }
        model.noteCallSteer(job.id, "새 테스트 수정해 줘")
        for _ in 0..<10 { await Task.yield() }
        let notice = model.callNotice != nil && model.callNotice == model.callJobs.persistenceError ? "shown" : "missing"
        observed = "\(model.callJobs.job(job.id)!.steerText ?? "none")|\(notice)|\(effects)"
    } else if mode == "failure-cancel" {
        let job = model.callJobs.add(text: "테스트 수정해 줘")
        fault(.manifest)
        model.cancelCallJob(job.id)
        observed = model.callJobs.job(job.id)!.state.rawValue
        try require(model.callJobs.swarm.messages.isEmpty && model.callJobs.persistenceError != nil,
                    "uncommitted cancellation produces no terminal reply and exposes the storage failure")
    } else if mode.hasPrefix("failure-dispatch-") {
        let job = model.callJobs.add(text: "테스트 수정해 줘")
        fault(mode.hasSuffix("-sync") ? .directorySync : .manifest)
        try require(model.callJobs.handoff(for: job.id) == nil, "\(mode): failed or degraded dispatch never hands work to an adapter")
        observed = model.callJobs.job(job.id)!.state.rawValue
    } else if mode.hasPrefix("failure-gate-") {
        let job = model.callJobs.add(text: "테스트 수정해 줘")
        let action = mode.split(separator: "-")[2]
        if action != "reopen" { _ = model.callJobs.handoff(for: job.id) }
        fault(mode.hasSuffix("-sync") ? .directorySync : .manifest)
        let permitted: Bool
        switch action {
        case "request": permitted = model.callJobs.prepareRequest(id: job.id, openingID: job.openingID, requestID: UUID())
        case "live": permitted = model.callJobs.prepareLiveSteer(id: job.id, openingID: job.openingID)
        default: permitted = model.callJobs.reopen(job.id) != nil
        }
        try require(!permitted && model.callJobs.persistenceError != nil, "\(mode): uncommitted and degraded outcomes both refuse external effects")
        observed = model.callJobs.job(job.id)!.state.rawValue
    } else if mode.hasPrefix("failure-terminal-") {
        let pieces = mode.split(separator: "-")
        let action = String(pieces[2]), boundary = pieces.dropFirst(3).joined(separator: "-")
        let job = model.callJobs.job("1") ?? model.callJobs.add(text: "테스트 수정해 줘")
        let host = ["completed", "failed", "cancelled", "unknown"].contains(action)
        let record = TaskRecord(kind: .conversation, title: "terminal", prompt: "terminal", target: "Darvis",
                                status: TaskStatus(rawValue: action) ?? .completed, result: "saved output")
        if host {
            _ = model.callJobs.handoff(for: job.id)
            model.callJobs.bind(id: job.id, taskID: record.id, requestID: record.requestID)
        }
        if boundary == "sticky" {
            fault(.manifest)
            model.callJobs.noteSteer(job.id, "pending change")
            try require(model.callJobs.persistenceError != nil, "\(mode): earlier write already disabled persistence")
            store.beforeWrite = nil
        }
        let terminalWrite = host ? 1 : 2
        switch boundary {
        case "manifest": fault(.manifest, occurrence: terminalWrite)
        case "sync": fault(.directorySync, occurrence: terminalWrite)
        case "cleanup": fault(.cleanup)
        case "artifact": fault(.artifact)
        case "fence-write": fault(.manifest)
        case "fence-sync": fault(.directorySync)
        case "crash": fault(.manifest, occurrence: terminalWrite, crash: true)
        default: break
        }
        switch action {
        case "cancel": _ = model.callJobs.markCancelled(job.id)
        case "fail": model.callJobs.fail(job.id, "failed work")
        case "coding": _ = model.callJobs.finishCoding(job.id, summary: "saved output")
        default: _ = model.callJobs.apply(record)
        }
        guard let current = model.callJobs.job(job.id) else { throw CheckError.failed("terminal job vanished") }
        observed = current.state.rawValue
        try require(model.callJobs.persistenceError != nil && effects == 0, "\(mode): terminal persistence fault stops external effects")
        if boundary == "fence-write" {
            try require(current.state == .queued && model.callJobs.swarm.messages.isEmpty && store.entries[0].receipt == .accepted,
                        "\(mode): an uncommitted terminal request remains visibly pending, without a false terminal reply")
        } else {
            try require(current.state.isTerminal && store.entries[0].receipt != .accepted,
                        "\(mode): a reported terminal result has no replayable acceptance")
        }
    } else {
        throw CheckError.failed("unknown persistence failure child")
    }
    try observed.write(to: directory.appendingPathComponent("observed.txt"), atomically: true, encoding: .utf8)
    return true
}

@MainActor
func swarmPersistenceFailureCheck() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("swarm-failures-\(UUID())")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func child(_ mode: String, at path: URL, crash: Bool = false) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        process.arguments = ["--swarm-child", mode, path.path]
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() } }
        for _ in 0..<1000 {
            if !process.isRunning { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let expected = !process.isRunning && (crash ? process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL : process.terminationStatus == 0)
        try require(expected, "\(mode): subprocess has the expected exit")
    }
    var modes = ["failure-accept-cleanup", "failure-accept-sync", "failure-accept-cleanup-hook",
                 "failure-accept-artifact", "failure-accept-manifest", "failure-cancel",
                 "failure-dispatch-manifest", "failure-dispatch-sync", "failure-multiple-fullquota"]
    for action in ["cancel", "fail", "coding"] {
        for boundary in ["manifest", "sync", "cleanup", "fence-write", "fence-sync", "sticky", "fullquota", "crash"] {
            modes.append("failure-terminal-\(action)-\(boundary)")
        }
    }
    modes.append("failure-terminal-coding-artifact")
    for action in ["completed", "failed", "cancelled", "unknown"] {
        for boundary in ["manifest", "sync", "cleanup", "sticky"] { modes.append("failure-terminal-\(action)-\(boundary)") }
    }
    modes.append("failure-terminal-completed-artifact")
    for action in ["request", "live", "reopen"] {
        for boundary in ["manifest", "sync"] { modes.append("failure-gate-\(action)-\(boundary)") }
    }
    let steerModes = ["failure-steer-manifest", "failure-steer-manifest-saved", "failure-steer-sticky",
                      "failure-steer-sticky-saved", "failure-steer-degraded", "failure-steer-commit-sync"]
    modes += ["failure-reopen-bound", "failure-reopen-completed"]
    modes += steerModes
    if CommandLine.arguments.contains("--reopen-only") { modes = ["failure-reopen-bound", "failure-reopen-completed"] }
    if CommandLine.arguments.contains("--steer-only") { modes = steerModes }
    if CommandLine.arguments.contains("--cancel-only") { modes = ["failure-cancel"] }
    for mode in modes {
        let path = root.appendingPathComponent(mode)
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        let crash = mode.hasSuffix("-crash")
        try await child(mode, at: path, crash: crash)
        let observed = crash ? "crashed" : try String(contentsOf: path.appendingPathComponent("observed.txt"), encoding: .utf8)
        if mode.hasPrefix("failure-reopen-") {
            let verification = mode.replacingOccurrences(of: "failure-reopen-", with: "failure-reopen-verify-")
            try await child(verification, at: path)
            try await child(verification, at: path)
            continue
        }
        if mode.hasPrefix("failure-steer-") {
            try await child("failure-steer-recover", at: path)
            try await child("failure-steer-recover", at: path)
            let committed = mode.contains("commit-sync")
            let saved = mode.hasSuffix("-saved")
            let correction = committed ? "새 테스트 수정해 줘" : (saved ? "저장된 테스트 수정해 줘" : "none")
            let prompts = try JSONDecoder().decode([String].self, from: Data(contentsOf: path.appendingPathComponent("steer-effects.json")))
            try require(observed == "\(correction)|shown|0",
                        "\(mode): correction reflects committed text and displays the storage error; observed \(observed)")
            try require(prompts.isEmpty, "\(mode): two restarts never run the coding prompt (coding fails closed)")
            continue
        }
        try await child("recover", at: path)
        try await child("recover", at: path)
        let effects = (try? String(contentsOf: path.appendingPathComponent("effects.txt"), encoding: .utf8)) ?? ""
        let recovered = try String(contentsOf: path.appendingPathComponent("recovered.txt"), encoding: .utf8)
        if mode == "failure-multiple-fullquota" {
            try require(effects.isEmpty && recovered == "failed:interrupted,failed:interrupted,failed:interrupted",
                        "all full-quota terminal transitions remain non-replayable across two restarts")
        } else if ["failure-accept-cleanup", "failure-accept-sync", "failure-accept-cleanup-hook"].contains(mode) {
            try require(observed == "1,queued,0" && effects.isEmpty && recovered == "failed",
                        "\(mode): committed acceptance is acknowledged, paused and resumed once, and fails closed")
        } else if mode.hasPrefix("failure-accept-") {
            try require(observed == "refused,failed,0" && effects.isEmpty && recovered.isEmpty,
                        "\(mode): an uncommitted refused request never appears or executes on restart")
        } else if ["failure-cancel", "failure-dispatch-manifest", "failure-gate-reopen-manifest"].contains(mode) || mode.hasSuffix("-fence-write") {
            try require(observed == "queued" && effects.isEmpty && recovered == "failed",
                        "\(mode): refused mutation preserves pending acceptance and never falsely reports the work as terminal")
        } else {
            let committedTerminal = mode.hasPrefix("failure-terminal-") && (mode.hasSuffix("-sync") && !mode.hasSuffix("-fence-sync") || mode.hasSuffix("-cleanup"))
            let expectedState = committedTerminal ? observed : "failed:interrupted"
            try require(effects.isEmpty && recovered == expectedState,
                        "\(mode): terminal or interrupted work never dispatches across two fresh-process restarts")
        }
    }
}
