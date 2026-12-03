import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    @MainActor static func storageStartupCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-storage-startup-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let tasks = try TaskStore(directory: source)
        let jobs = CallJobRegistry()
        try require(jobs.migrationIdle, "an empty registry is idle before configuring")
        var legacyReads = 0
        try await jobs.configurePersistence(taskStore: tasks) { legacyReads += 1; return [] }
        try require(jobs.isDurable && jobs.migrationIdle && legacyReads == 1, "JSON startup runs the legacy closure once")
        let manifest = source.appendingPathComponent("swarm-v2/manifest.json")
        try require(FileManager.default.fileExists(atPath: manifest.path), "a JSON task store gives today's swarm folder")
        print("PASS: a JSON task store gives today's swarm folder")

        let catalogBefore = jobs.botCatalog
        let manifestBefore = try Data(contentsOf: manifest)
        try await jobs.withMigrationDrain { _ in
            do {
                try jobs.saveBotProfile(BotProfile(name: "while draining"))
                throw CheckError.failed("catalog saved while draining")
            } catch MigrationPreparationFailure.frozen { }
            return true
        }
        try require(jobs.botCatalog == catalogBefore, "a refused catalog save keeps the registry catalog")
        try require(try Data(contentsOf: manifest) == manifestBefore, "a refused catalog save writes nothing")
        print("PASS: a bot-catalog save while draining is refused and changes nothing")

        let jobsBefore = jobs.jobs.count
        do {
            try await jobs.configurePersistence(taskStore: tasks) { throw CheckError.failed("second configuration read legacy rows") }
            throw CheckError.failed("second configuration accepted")
        } catch SwarmStore.Failure.locked { }
        try require(jobs.isDurable, "a configured registry refuses again and keeps its store and jobs")
        try require(jobs.jobs.count == jobsBefore, "a refused configuration keeps the jobs")
        print("PASS: a registry that already has a store refuses configuration and keeps both")
        print("STORAGE_STARTUP_OK")
    }
}
