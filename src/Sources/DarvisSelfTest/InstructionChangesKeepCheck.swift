import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func instructionChangesKeepUnknownCheck() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("darvis-keep-unknown-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true)
        let changes = support.appendingPathComponent("instruction-changes", isDirectory: true)
        try manager.createDirectory(at: changes, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let rows = [InstructionChange(path: "AGENTS.md", kind: .modified, added: 1, lines: [.init(.added, "run swift build first")])]
        let file = changes.appendingPathComponent(UUID().uuidString.lowercased() + ".json")
        let bytes = try JSONEncoder().encode(rows)
        try bytes.write(to: file)
        let store = try TaskStore(directory: root.appendingPathComponent("store", isDirectory: true))
        _ = try await store.submit(.init(kind: .launchApp, prompt: "메모 열어", target: "Notes"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: support)
        let listed = try await host.listTasks()
        try require(listed.count == 1 && listed.allSatisfy { $0.instructionChanges == nil }, "keep unknown ids: the unknown file shows on no task")
        try require((try? Data(contentsOf: file)) == bytes, "keep unknown ids: listTasks() leaves an instruction-changes file of an unknown task on disk, byte for byte")
    }
}
