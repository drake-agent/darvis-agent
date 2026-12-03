import Foundation
import DarvisCore

extension SelfTest {
    static func taskMigrationCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-migration-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let task = try await store.submit(.init(kind: .codex, prompt: "synthetic migration", target: "Codex", projectPath: root.path))
        _ = try await store.update(task.id, generation: 0, status: .running, threadID: "fixture-thread", turnID: "fixture-turn")
        let approval = CodexApprovalRequest(kind: .command, command: "echo fixture", cwd: root.path, reason: "synthetic migration")
        try await store.awaitApproval(task.id, generation: 0, approval: approval)
        let file = root.appendingPathComponent("tasks.json")
        let before = try Data(contentsOf: file)
        let archived = try await store.migrationArchive()
        let repeated = try await store.migrationArchive()
        try require(archived.sourceData == repeated.sourceData && archived.sourceSHA256 == repeated.sourceSHA256,
                    "unchanged owner snapshots have stable bytes and digest")
        let live = await store.get(task.id)
        try require(archived.records.first?.status == .awaitingApproval && archived.records.first?.generation == 0 &&
                    archived.records.first?.pendingApproval?.id == approval.id && live?.pendingApproval?.id == approval.id,
                    "owner snapshot keeps live generation and pending approval without recovery")
        try require(try Data(contentsOf: file) == before && archived.requiresReconciliation == [task.id],
                    "migration snapshot does not write tasks.json or authorize pending execution")
        let decoded = try TaskMigrationArchive(data: before)
        try require(decoded.records == archived.records && decoded.sourceData == before && decoded.sourceSHA256.count == 64,
                    "pure archive decode preserves stored state and exact source bytes")

        var raw = try JSONSerialization.jsonObject(with: before) as! [[String: Any]]
        raw[0]["futureOptionalField"] = ["revision": 2]
        let futureData = try JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys])
        let future = try TaskMigrationArchive(data: futureData)
        try require(future.sourceData == futureData && future.sourceSHA256 != decoded.sourceSHA256 && future.records == decoded.records,
                    "unknown fields survive in raw archive and affect source identity")
        raw[0]["status"] = "future-unknown-status"
        do { _ = try TaskMigrationArchive(data: JSONSerialization.data(withJSONObject: raw)); throw CheckError.failed("unknown status accepted") }
        catch is CheckError { throw CheckError.failed("unknown status accepted") }
        catch { print("PASS: unknown state fails without an empty replacement archive") }

        var parent = task, child = task, orphan = task, unknown = task
        parent.status = .completed; parent.result = "kept result"
        parent.messages = [.init(role: .user, text: "kept original")]
        parent.botReference = .init(namespace: UUID(), botID: UUID())
        child.id = UUID(); child.requestID = UUID(); child.parentTaskID = parent.id; child.status = .completed
        child.botReference = .init(namespace: UUID(), botID: parent.botReference!.botID)
        orphan.id = UUID(); orphan.requestID = UUID(); orphan.parentTaskID = UUID(); orphan.status = .failed
        unknown.id = UUID(); unknown.requestID = UUID(); unknown.status = .unknown
        let records = [parent, child, orphan, unknown]
        let inventory = try TaskMigrationArchive(data: JSONEncoder().encode(records))
        try require(inventory.records == records && inventory.requiresReconciliation == [unknown.id],
                    "terminal history and message IDs retained; unknown needs reconciliation")
        try require(inventory.issues.contains { $0.taskID == child.id && $0.kind == .parentBotMismatch } &&
                    inventory.issues.contains { $0.taskID == orphan.id && $0.kind == .missingParent },
                    "missing parent and cross-namespace parent reported without repair")
        parent.parentTaskID = child.id; child.botReference = parent.botReference
        let cycle = try TaskMigrationArchive(data: JSONEncoder().encode([parent, child]))
        try require(Set(cycle.issues.filter { $0.kind == .parentCycle }.map(\.taskID)) == Set([parent.id, child.id]),
                    "parent cycle is detected and never silently reparented")
        var duplicateRequest = task; duplicateRequest.id = UUID()
        var negative = task; negative.generation = -1
        let rejected: [([TaskRecord], TaskMigrationArchive.Failure)] = [
            ([task, task], .duplicateTaskID), ([task, duplicateRequest], .duplicateRequestID), ([negative], .invalidGeneration)
        ]
        for (records, expected) in rejected {
            do { _ = try TaskMigrationArchive(data: JSONEncoder().encode(records)); throw CheckError.failed("invalid identity accepted") }
            catch let error as TaskMigrationArchive.Failure { try require(error == expected, "invalid migration identity rejected") }
        }
        var limitRecords: [TaskRecord] = []
        for _ in 0..<2_000 { var item = parent; item.id = UUID(); item.requestID = UUID(); item.parentTaskID = nil; limitRecords.append(item) }
        try require(try TaskMigrationArchive(data: JSONEncoder().encode(limitRecords)).records.count == 2_000, "2,000-record archive accepted")
        var extra = parent; extra.id = UUID(); extra.requestID = UUID(); limitRecords.append(extra)
        do { _ = try TaskMigrationArchive(data: JSONEncoder().encode(limitRecords)); throw CheckError.failed("oversized count accepted") }
        catch TaskMigrationArchive.Failure.tooManyRecords { print("PASS: 2,001 records refused") }
        do { _ = try TaskMigrationArchive(data: Data(repeating: 32, count: 32_000_001)); throw CheckError.failed("oversized bytes accepted") }
        catch TaskMigrationArchive.Failure.tooLarge { print("PASS: source byte limit checked before decoding") }
        try require(try TaskMigrationArchive(data: Data("[]".utf8)).records.isEmpty, "explicit empty legacy array remains valid")
        print("TASK_MIGRATION_OK")
    }
}
