import Foundation
import DarvisCore

extension SelfTest {
    static func secretDiffCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-secret-diff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let task = try await store.submit(.init(kind: .codex, prompt: "diff", target: "Codex", projectPath: root.path))
        _ = try await store.update(task.id, generation: 0, status: .running)
        let secret = "password=hunter2secret"
        let keyLine = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA0Z3VS5JJcds3xfn/ygWyF6P2"
        let diff = """
        @@ -1 +1 @@
        -hello
        +\(secret)
        \(keyLine)
        abcd1234
        -----BEGIN PRIVATE KEY-----
        QUJDREVGR0g=
        -----END PRIVATE KEY-----
        """
        let approval = CodexApprovalRequest(kind: .fileChange, reason: "because \(secret)", files: [
            .init(path: "README.md", operation: "update", diff: diff)
        ])
        try approval.validate()
        try await store.awaitApproval(task.id, generation: 0, approval: approval)
        let live = await store.get(task.id)
        try require(live?.pendingApproval == approval, "live approval still shows the diff")
        let file = root.appendingPathComponent("tasks.json")
        func stored() throws -> String { try String(contentsOf: file, encoding: .utf8) }
        let persisted = try stored()
        for needle in ["hunter2secret", keyLine, "-----BEGIN PRIVATE KEY-----", "QUJDREVGR0g="] {
            try require(!persisted.contains(needle), "tasks.json omits \(needle)")
        }
        try require(persisted.contains("abcd1234"), "a short hex line stays")
        try require(persisted.contains(SecretText.mark), "tasks.json keeps the redaction mark")
        try require(persisted.contains("-hello"), "an ordinary diff line stays")
        let command = CodexApprovalRequest(kind: .command, command: "echo \(secret)", cwd: root.path, reason: secret)
        try await store.recordAutomaticApproval(task.id, generation: 0, approval: command, decision: .decline, note: "note \(secret)")
        let after = try stored()
        try require(!after.contains("hunter2secret"), "history command, reason and note are scrubbed")
        let memory = await store.get(task.id)
        try require(memory?.pendingApproval == approval && memory?.approvalHistory?.first?.approval.command == command.command,
                    "memory keeps the exact approval and history")
        let reloaded = try TaskStore(directory: root)
        let diskCommand = await reloaded.get(task.id)?.approvalHistory?.first?.approval.command ?? ""
        try require(!diskCommand.contains("hunter2secret") && diskCommand.contains(SecretText.mark),
                    "reopen reads the scrubbed history")
        print("SECRET_DIFF_OK")
    }
}
