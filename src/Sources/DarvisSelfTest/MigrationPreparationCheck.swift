import Foundation
import DarvisCore

private actor MigrationSignal {
    private var ready = false
    private var waiting: CheckedContinuation<Void, Never>?
    func arrive() { ready = true; waiting?.resume(); waiting = nil }
    func wait() async {
        if ready { return }
        await withCheckedContinuation { waiting = $0 }
    }
}

extension SelfTest {
    @MainActor static func freezeBoth(tasks: TaskStore, swarm: SwarmStore) async throws -> TaskMigrationArchive {
        try await swarm.withMigrationArchive { _ in
            try await tasks.withMigrationArchive { archive in
                try Task.checkCancellation()
                return archive
            }
        }
    }

    @MainActor static func migrationPreparationCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-freeze-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let tasks = try TaskStore(directory: root)
        let swarm = try SwarmStore(directory: root)
        try swarm.migrate([])
        let jobs = CallJobRegistry()
        try jobs.attach(swarm)
        let job = jobs.add(text: "합성 코드 변경", destination: .coding)
        let request = TaskRequest(kind: .codex, prompt: "synthetic", target: "Codex")
        let task = try await tasks.submit(request)
        jobs.bind(id: job.id, taskID: task.id, requestID: task.requestID)
        do {
            _ = try await freezeBoth(tasks: tasks, swarm: swarm)
            throw CheckError.failed("running swarm accepted")
        } catch MigrationPreparationFailure.busy { print("PASS: unfinished M2 blocks preparation without cancellation") }
        try require(jobs.finishCoding(job.id, summary: "fixture result"), "finish M2 fixture")
        do {
            _ = try await freezeBoth(tasks: tasks, swarm: swarm)
            throw CheckError.failed("queued TaskStore accepted")
        } catch MigrationPreparationFailure.busy { print("PASS: unfinished TaskStore blocks preparation") }
        try swarm.migrate([])
        _ = try await tasks.update(task.id, generation: 0, status: .unknown, threadID: "fixture-thread", turnID: "fixture-turn")
        do {
            _ = try await freezeBoth(tasks: tasks, swarm: swarm)
            throw CheckError.failed("unknown execution accepted")
        } catch MigrationPreparationFailure.busy { print("PASS: unknown terminal state still requires reconciliation") }
        _ = try await tasks.recover(task.id, generation: 0, status: .completed, note: "synthetic reconciliation", result: "fixture result")
        let taskFile = root.appendingPathComponent("tasks.json")
        let swarmFile = swarm.directory.appendingPathComponent("manifest.json")
        var forward = try JSONSerialization.jsonObject(with: Data(contentsOf: taskFile)) as! [[String: Any]]
        forward[0]["futureField"] = "preserved"
        try JSONSerialization.data(withJSONObject: forward, options: [.sortedKeys]).write(to: taskFile)
        let taskBytes = try Data(contentsOf: taskFile), swarmBytes = try Data(contentsOf: swarmFile)

        try await swarm.withMigrationArchive { _ in
            do { try swarm.migrate([]); throw CheckError.failed("M2 write admitted during freeze") }
            catch MigrationPreparationFailure.frozen { print("PASS: M2 mutation blocked while archive is held") }
            do {
                _ = try await swarm.withMigrationArchive { _ in true }
                throw CheckError.failed("second M2 freeze admitted")
            } catch MigrationPreparationFailure.frozen { print("PASS: overlapping M2 preparation rejected") }
            try await tasks.withMigrationArchive { archive in
                try require(archive.records.first?.id == task.id, "Task snapshot keeps original identity")
                do { _ = try await tasks.submit(request); throw CheckError.failed("replay admission during freeze") }
                catch MigrationPreparationFailure.frozen { print("PASS: Task admission including replay blocked") }
                do {
                    try await tasks.setCodexSummary(task.id, result: "fixture result", summary: .init(state: .unavailable, note: "fixture"))
                    throw CheckError.failed("late metadata write during freeze")
                } catch MigrationPreparationFailure.frozen { print("PASS: terminal metadata writes blocked at persistence boundary") }
                do {
                    _ = try await tasks.withMigrationArchive { _ in true }
                    throw CheckError.failed("second Task freeze admitted")
                } catch MigrationPreparationFailure.frozen { print("PASS: overlapping Task preparation rejected") }
                try require(await tasks.get(task.id)?.generation == 0, "reads remain available without generation changes")
            }
        }
        let snapshot = try await freezeBoth(tasks: tasks, swarm: swarm)
        try require(snapshot.records.count == 1, "both idle owners freeze together")
        try require(try await freezeBoth(tasks: tasks, swarm: swarm).sourceData == snapshot.sourceData,
                    "released owners can freeze the same snapshot again")
        try require(snapshot.sourceData == taskBytes, "the frozen snapshot preserves unknown fields and original task bytes")
        forward[0]["futureField"] = "changed"
        try JSONSerialization.data(withJSONObject: forward, options: [.sortedKeys]).write(to: taskFile)
        try require(try await freezeBoth(tasks: tasks, swarm: swarm).sourceData != snapshot.sourceData,
                    "unknown-field source drift shows in the next frozen snapshot")
        forward[0]["title"] = "external change"
        try JSONSerialization.data(withJSONObject: forward, options: [.sortedKeys]).write(to: taskFile)
        do {
            _ = try await freezeBoth(tasks: tasks, swarm: swarm)
            throw CheckError.failed("stale owner memory exported")
        } catch MigrationPreparationFailure.sourceChanged { print("PASS: disk and owner disagreement blocks export") }
        try taskBytes.write(to: taskFile)
        do {
            try await tasks.withMigrationArchive { _ in
                try Data("[]".utf8).write(to: taskFile)
            }
            throw CheckError.failed("external mutation while frozen ignored")
        } catch MigrationPreparationFailure.sourceChanged { print("PASS: source change during held archive is detected before success") }
        try taskBytes.write(to: taskFile)
        try require(try await freezeBoth(tasks: tasks, swarm: swarm).sourceData == snapshot.sourceData,
                    "failed checks release both owners")
        try require(try Data(contentsOf: taskFile) == taskBytes && Data(contentsOf: swarmFile) == swarmBytes,
                    "a freeze leaves both original files unchanged")
        try swarm.migrate([])
        try await tasks.setCodexSummary(task.id, result: "fixture result", summary: .init(state: .unavailable, note: "after failure"))

        let signal = MigrationSignal()
        let pending = Task { @MainActor in
            try await swarm.withMigrationArchive { _ in
                try await tasks.withMigrationArchive { _ in
                    await signal.arrive()
                    try await Task.sleep(for: .seconds(30))
                }
            }
        }
        await signal.wait()
        pending.cancel()
        do { try await pending.value; throw CheckError.failed("cancelled preparation succeeded") }
        catch is CancellationError { print("PASS: cancellation unwinds both held archives") }
        try swarm.migrate([])
        let after = try await tasks.submit(.init(kind: .conversation, prompt: "after release", target: "Darvis"))
        try require(after.status == .queued, "normal admission resumes after cancellation")
        print("MIGRATION_PREPARATION_OK")
    }
}
