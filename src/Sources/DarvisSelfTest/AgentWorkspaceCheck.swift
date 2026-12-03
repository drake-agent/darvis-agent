import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func agentWorkspaceCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-workspace-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("sub"), withIntermediateDirectories: true)
        func git(_ arguments: String...) throws {
            let result = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", repo.path] + arguments,
                                                          environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
            try require(result.status == 0, "git \(arguments.joined(separator: " ")): \(result.output)")
        }
        let task = UUID()
        try git("init", "-q")
        let marker = root.appendingPathComponent("hook-ran")
        try "#!/bin/sh\ntouch \"\(marker.path)\"\n".write(to: repo.appendingPathComponent(".git/hooks/post-checkout"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.appendingPathComponent(".git/hooks/post-checkout").path)
        let excludeFile = repo.appendingPathComponent(".git/info/exclude")
        let before = Data([0xFF, 0x0A]) + Data("/local-only\n".utf8)
        try before.write(to: excludeFile)
        try require(await AgentWorkspace.create(project: repo, root: task) == nil, "a repository without a commit gets no worktree")
        try "a\n".write(to: repo.appendingPathComponent("sub/a.txt"), atomically: true, encoding: .utf8)
        try git("add", ".")
        try git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "a")
        try require(await AgentWorkspace.create(project: repo.appendingPathComponent("sub"), root: task) == nil,
                    "a folder inside a repository is not split")
        let made = await AgentWorkspace.create(project: repo, root: task)
        try require(made == AgentWorkspace.folder(project: repo, root: task) && made.map(AgentWorkspace.exists) == true,
                    "the worktree is made at .worktrees/darvis-<id>")
        try require(FileManager.default.fileExists(atPath: made!.appendingPathComponent("sub/a.txt").path), "the worktree holds HEAD")
        try require(await AgentWorkspace.create(project: repo, root: task) == made, "the same root finds its worktree again")
        _ = await AgentWorkspace.create(project: repo, root: UUID())
        let exclude = try Data(contentsOf: excludeFile)
        try require(exclude == before + Data("/.worktrees/\n".utf8), "exclude keeps old bytes and gets the line once")
        try require(!FileManager.default.fileExists(atPath: marker.path), "no git hook ran while making the worktree")
        let status = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", repo.path, "status", "--porcelain"],
                                                      environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
        try require(status.status == 0 && status.output.isEmpty, "the main checkout stays clean: \(status.output)")
        let branch = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", made!.path, "branch", "--show-current"],
                                                      environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
        try require(branch.output.trimmingCharacters(in: .whitespacesAndNewlines) == AgentWorkspace.branch(root: task), "the worktree is on darvis/<id>")
        try await agentWorkspaceHostCheck(root: root, repo: repo)
        print("AGENT_WORKSPACE_OK")
    }

    static func agentWorkspaceHostCheck(root: URL, repo: URL) async throws {
        let store = try TaskStore(directory: root.appendingPathComponent("store", isDirectory: true))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [repo], approvalDirectory: root)
        func task(_ parent: UUID? = nil) async throws -> TaskRecord {
            try await store.submit(TaskRequest(kind: .codex, prompt: "고쳐 줘", target: "Codex", projectPath: repo.path, parentTaskID: parent))
        }
        let first = try await store.submit(TaskRequest(kind: .codex, prompt: "고쳐 줘", target: "Codex", projectPath: repo.path + "/."))
        try require(try await host.codingDirectory(first).standardizedFileURL == repo.standardizedFileURL,
                    "a lone coding task works in the project folder")
        let second = try await task()
        let split = try await host.codingDirectory(second)
        try require(split == AgentWorkspace.folder(project: repo, root: second.id) && AgentWorkspace.exists(split),
                    "a second coding task on a busy folder (busy under another spelling) gets its own worktree")
        var review = TaskRequest(kind: .codex, prompt: "봐 줘", target: "Codex", projectPath: repo.path)
        review.agentMode = AgentMode.review.rawValue
        try require(try await host.codingDirectory(try await store.submit(review)) == repo,
                    "리뷰 reads the checkout as it is, even when the folder is busy")
        _ = try await store.update(second.id, generation: second.generation, status: .running, progress: "진행", threadID: "thread-second")
        _ = try await store.update(second.id, generation: second.generation, status: .completed, progress: "끝", result: "끝")
        let follow = try await task(second.id)
        try require(try await host.codingDirectory(follow) == split, "a follow-up finds its root task's worktree")
        try FileManager.default.removeItem(at: split)
        var refused = false
        do { _ = try await host.codingDirectory(follow) } catch { refused = true }
        try require(refused, "a follow-up whose worktree was removed is refused, not sent to the project folder")
    }
}
