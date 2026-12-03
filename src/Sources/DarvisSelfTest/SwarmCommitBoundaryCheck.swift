import Foundation
import DarvisCore
import DarvisUI

@MainActor
func swarmCommitBoundaryCheck() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("swarm-commit-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func folder(_ name: String) throws -> URL {
        let path = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }
    func settle(_ model: DarvisViewModel) async throws {
        for _ in 0..<100 {
            if model.callJobs.jobs.allSatisfy({ $0.state.isTerminal }) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CheckError.failed("committed job did not settle")
    }

    for point in [SwarmStore.WritePoint.directorySync, .cleanup] {
        let path = try folder("\(point)")
        do {
            let store = try SwarmStore(directory: path)
            try store.migrate([])
            let model = DarvisViewModel()
            try model.callJobs.attach(store)
            store.beforeWrite = { if $0 == point { throw SwarmStore.Failure.write } }
            let id = model.launchCallJob("테스트 수정해 줘")
            try require(id == "1" && model.callJobs.persistenceError != nil
                        && model.callNotice != nil,
                        "\(point): post-commit degradation acknowledges the accepted job in the production UI")
            try require(store.entries.count == 1 && store.entries[0].receipt == .accepted,
                        "\(point): memory retains the manifest generation that rename made visible")
            try await Task.sleep(for: .milliseconds(30))
            try require(model.callJobs.job("1")?.state == .queued && model.callJobs.swarm.messages.isEmpty,
                        "\(point): unconfirmed storage cannot dispatch or turn acceptance into rejection")
        }
        let effects = 0
        for _ in 0..<2 {
            let model = DarvisViewModel()
            try model.callJobs.configurePersistence(directory: path)
            model.isConnected = true
            model.resumeCallJobs()
            try await settle(model)
            try require(model.callJobs.job("1")?.state == .failed && model.callJobs.job("1")?.summary == "연결되지 않았어요",
                        "\(point): accepted coding work settles after recovery: no Mac to open its prompt on")
        }
        try require(effects == 0, "\(point): the acknowledged coding job never runs across two recoveries")
    }

    let stray = try folder("stray")
    do {
        let store = try SwarmStore(directory: stray)
        try store.migrate([])
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        let file = store.directory.appendingPathComponent("artifacts/foreign-file")
        try Data("not owned by the store".utf8).write(to: file)
        let job = jobs.add(text: "weather")
        try require(job.state == .queued && jobs.persistenceError != nil,
                    "a foreign cleanup entry cannot retroactively refuse a committed request")
        try require(jobs.handoff(for: job.id) == nil && jobs.job(job.id)?.state == .queued
                    && store.entries[0].receipt == .accepted,
                    "failed pre-dispatch maintenance holds the accepted job without calling an adapter")
        try require(try Data(contentsOf: file) == Data("not owned by the store".utf8),
                    "cleanup never deletes a foreign file")
        try fm.removeItem(at: file)
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: stray)
        try require(jobs.job("1")?.state == .queued && jobs.jobs.count == 1,
                    "the held request remains one accepted job after the cleanup obstruction is removed")
    }

    let dispatch = try folder("dispatch")
    do {
        let store = try SwarmStore(directory: dispatch)
        try store.migrate([])
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        let job = jobs.add(text: "weather")
        store.beforeWrite = { if $0 == .directorySync { throw SwarmStore.Failure.write } }
        try require(jobs.handoff(for: job.id) == nil && jobs.swarm.messages.isEmpty,
                    "an unconfirmed dispatch receipt never crosses the adapter boundary")
        try require(store.entries[0].receipt == .dispatching && jobs.job(job.id)?.interrupted == true,
                    "a renamed dispatch receipt is retained as uncertain instead of replayable acceptance")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: dispatch)
        try require(jobs.job("1")?.interrupted == true && jobs.releaseNext() == nil,
                    "restart never replays an uncertain dispatch")
    }

    let precommit = try folder("precommit")
    do {
        let store = try SwarmStore(directory: precommit)
        try store.migrate([])
        let model = DarvisViewModel()
        try model.callJobs.attach(store)
        store.beforeWrite = { if $0 == .manifest { throw SwarmStore.Failure.write } }
        try require(model.launchCallJob("테스트 수정해 줘") == nil && store.entries.isEmpty,
                    "a genuine pre-commit failure still refuses the request")
    }
    do {
        let jobs = CallJobRegistry()
        try jobs.configurePersistence(directory: precommit)
        try require(jobs.jobs.isEmpty, "a refused request cannot appear after restart")
    }
}
