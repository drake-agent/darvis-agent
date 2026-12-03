import Foundation
import Darwin
import DarvisCore

extension SelfTest {
    static func taskStoreArchiveRegressCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-task-store-archive-regress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let old = Date().addingTimeInterval(-10 * 24 * 60 * 60)
        func singles(_ count: Int) -> [TaskRecord] {
            (0..<count).map { index in
                TaskRecord(kind: .conversation, title: "기록 \(index)", prompt: "기록 \(index)", target: "Darvis", status: .completed,
                           result: "답", createdAt: old.addingTimeInterval(Double(index)), updatedAt: old.addingTimeInterval(Double(index)))
            }
        }
        func fixture(_ name: String, _ records: [TaskRecord]) throws -> URL {
            let directory = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(records).write(to: directory.appendingPathComponent("tasks.json"))
            return directory
        }

        let fixtureRecords = singles(1799)
        let parent = fixtureRecords[0]
        let store = try TaskStore(directory: fixture("follow-up", fixtureRecords))
        _ = try await store.submit(.init(kind: .conversation, prompt: "다른 요청", target: "Darvis"))
        let followUp = try await store.submit(.init(kind: .conversation, prompt: "이어서", target: "Darvis", parentTaskID: parent.id))
        let count = await store.all().count
        try require(count <= 1502, "the follow-up's submit archived the store down to \(count)")
        let kept = await store.get(parent.id)
        try require(kept != nil && followUp.parentTaskID == parent.id,
                    "a conversation follow-up keeps its parent in the store")

        let archived = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("follow-up/tasks-archive"), includingPropertiesForKeys: nil)
            .flatMap { try JSONDecoder().decode([TaskRecord].self, from: Data(contentsOf: $0)) }
        guard let gone = archived.first?.id else { throw CheckError.failed("no archived record to follow up") }
        do {
            _ = try await store.submit(.init(kind: .conversation, prompt: "보관된 대화", target: "Darvis", parentTaskID: gone))
            throw CheckError.failed("a follow-up to an archived parent was saved")
        } catch DarvisError.missingTask { print("PASS: a follow-up to an archived parent is refused with missingTask") }

        let linked = try fixture("dangling-link", singles(1801))
        let link = linked.appendingPathComponent("tasks-archive")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: root.appendingPathComponent("missing-volume/archive").path)
        let before = try Data(contentsOf: linked.appendingPathComponent("tasks.json"))
        let opened = try TaskStore(directory: linked)
        let stillThere = (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil
        try require(stillThere, "a failed archival keeps the existing tasks-archive symlink")
        let openedCount = await opened.all().count
        try require(try Data(contentsOf: linked.appendingPathComponent("tasks.json")) == before && openedCount == 1801,
                    "tasks.json byte-identical and all 1801 records kept")
        try require(!FileManager.default.fileExists(atPath: root.appendingPathComponent("missing-volume").path),
                    "nothing was written through the dangling link")

        print("DARVIS_TASK_STORE_ARCHIVE_REGRESS_OK")
    }
}
