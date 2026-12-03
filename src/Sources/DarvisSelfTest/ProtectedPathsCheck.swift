import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func protectedRootCheck() throws {
        let worktree = "/Users/a/.codex/worktrees/1a2b/darvis"
        try require(!ProtectedPaths.contains([worktree + "/src/a.py", "src/a.py"], below: [worktree])
            && ProtectedPaths.contains([worktree + "/.git/config"], below: [worktree])
            && ProtectedPaths.contains(["/elsewhere/.codex/x"], below: [worktree]),
            "only the part below a Codex worktree counts")
        let ssh = "/Users/a/.ssh"
        try require(ProtectedPaths.contains([ssh + "/authorized_keys", ssh + "/id_rsa"], below: [ssh]),
                    "a project rooted on .ssh stays protected")
        let gitdir = "/Users/a/proj/.git"
        try require(ProtectedPaths.contains([gitdir + "/hooks/pre-commit", gitdir + "/config"], below: [gitdir]),
                    "a project rooted on .git stays protected")
        let repo = "/Users/a/proj"
        try require(ProtectedPaths.contains([repo + "/.git/config", repo + "/.env"], below: [repo])
            && !ProtectedPaths.contains([repo + "/src/a.py"], below: [repo]),
                    "a normal project still edits its own files and not .git or .env")
        try require(ProtectedPaths.contains("/p/AGENTS.override.md") && ProtectedPaths.contains("/p/sub/agents.OVERRIDE.md")
            && ProtectedPaths.contains("/p/CLAUDE.local.md") && ProtectedPaths.contains("/p/sub/Claude.Local.md")
            && !ProtectedPaths.contains("/p/notes-agents.override.md") && !ProtectedPaths.contains("/p/CLAUDE.local.md.bak"),
            "agent override and local instruction files are protected by exact name in any case")
        print("PROTECTED_ROOT_OK")
    }

    static func protectedPathsCheck(root: URL, script: URL, host: HostClient, store: TaskStore, project: URL) async throws {
        let effect = project.appendingPathComponent("effect")
        func watch(_ id: UUID) async throws -> (sawCard: Bool, final: TaskRecord) {
            var sawCard = false
            for _ in 0..<500 {
                guard let current = await store.get(id) else { throw CheckError.failed("missing task") }
                if let card = current.pendingApproval {
                    sawCard = true
                    _ = try? await host.decideApproval(id, submission: .init(approval: card, decision: .decline))
                }
                if current.status.isTerminal { return (sawCard, current) }
                try await Task.sleep(for: .milliseconds(10))
            }
            throw CheckError.failed("task did not finish")
        }
        let protected: [(String, String, String?)] = [
            ("update", ".git/hooks/pre-commit", nil), ("add", ".codex/config.toml", nil), ("add", ".env.local", nil),
            ("add", "AGENTS.md", nil), ("add", ".GIT/config", nil), ("move", "README.md", ".git/config"),
            ("add", ".envrc", nil), ("update", "sub/.envrc", nil), ("add", ".ENVRC", nil),
            ("add", "AGENTS.override.md", nil), ("update", "sub/AGENTS.override.md", nil), ("add", "AGENTS.OVERRIDE.MD", nil),
            ("add", "CLAUDE.local.md", nil)
        ]
        var failures: [String] = []
        for (kind, path, move) in protected {
            try? FileManager.default.removeItem(at: effect)
            let task = try await host.submit(.init(kind: .codex, prompt: "protect \(kind) \(path) \(move ?? "")", projectPath: project.path))
            let (sawCard, final) = try await watch(task.id)
            let entry = final.approvalHistory?.first
            if !(!sawCard && final.status == .completed && final.pendingApproval == nil && entry?.automatic == true
                && entry?.submission.decision == .decline && (entry?.note ?? "").contains("보호된 경로")
                && !FileManager.default.fileExists(atPath: effect.path)) {
                failures.append("\(kind) \(path) \(move ?? "") -> card \(sawCard), \(entry?.automatic == true ? "automatic" : "manual") \(entry?.submission.decision.rawValue ?? "none"), written \(FileManager.default.fileExists(atPath: effect.path))")
            }
        }
        try require(failures.isEmpty, "protected paths are declined without a card under a file rule: " + failures.joined(separator: "; "))

        try? FileManager.default.removeItem(at: effect)
        let notes = try await host.submit(.init(kind: .codex, prompt: "protect add envrc.md", projectPath: project.path))
        let (notesCard, notesFinal) = try await watch(notes.id)
        try require(!notesCard && notesFinal.status == .completed && notesFinal.approvalHistory?.first?.automatic == true
            && notesFinal.approvalHistory?.first?.submission.decision == .accept && FileManager.default.fileExists(atPath: effect.path),
            "envrc.md is still auto-approved under a file rule")
        try? FileManager.default.removeItem(at: effect)
        let overrideNotes = try await host.submit(.init(kind: .codex, prompt: "protect add notes-agents.override.md", projectPath: project.path))
        let (overrideCard, overrideFinal) = try await watch(overrideNotes.id)
        try require(!overrideCard && overrideFinal.status == .completed && overrideFinal.approvalHistory?.first?.automatic == true
            && overrideFinal.approvalHistory?.first?.submission.decision == .accept && FileManager.default.fileExists(atPath: effect.path),
            "notes-agents.override.md is still auto-approved under a file rule")

        let session = root.appendingPathComponent("protected-session")
        let sessionStore = try TaskStore(directory: session)
        let sessionHost = HostClient(store: sessionStore, codexExecutable: script, allowedProjects: [session], approvalDirectory: session)
        for (mode, asksAgain) in [("session move README.md elsewhere.md", true), ("session update .git/hooks/pre-commit", false),
                                  ("session move README.md .codex/config.toml", false)] {
            for name in ["effect", "effect2"] { try? FileManager.default.removeItem(at: session.appendingPathComponent(name)) }
            let task = try await sessionHost.submit(.init(kind: .codex, prompt: mode, projectPath: session.path))
            let first = try await inputRecord(sessionStore, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
            guard let card = first.pendingApproval else { throw CheckError.failed("\(mode): first patch asks") }
            _ = try await sessionHost.decideApproval(task.id, submission: .init(approval: card, decision: .acceptForSession))
            let next = try await inputRecord(sessionStore, id: task.id) {
                ($0.pendingApproval != nil && $0.pendingApproval?.id != card.id) || $0.status.isTerminal
            }
            if asksAgain {
                guard let again = next.pendingApproval, again.files.first?.operation == "move" else {
                    throw CheckError.failed("\(mode): a move after 이 작업 동안 허용 shows a card again")
                }
                try require(!again.offersStandingDecisions(conversation: false), "\(mode): the move card offers no standing decision")
                _ = try await sessionHost.decideApproval(task.id, submission: .init(approval: again, decision: .accept))
                let final = try await inputRecord(sessionStore, id: task.id) { $0.status.isTerminal }
                try require(final.status == .completed && FileManager.default.fileExists(atPath: session.appendingPathComponent("effect2").path),
                            "\(mode): the move can still be accepted once")
            } else {
                let final = next.status.isTerminal ? next : try await inputRecord(sessionStore, id: task.id) { $0.status.isTerminal }
                let entry = final.approvalHistory?.last
                try require(next.pendingApproval == nil && final.status == .completed && entry?.automatic == true
                    && entry?.submission.decision == .decline && (entry?.note ?? "").contains("보호된 경로")
                    && !FileManager.default.fileExists(atPath: session.appendingPathComponent("effect2").path),
                    "\(mode): declined without a card under a session grant")
            }
        }

        let folder = project.resolvingSymlinksInPath().standardizedFileURL.path
        let rule = ApprovalRule(id: UUID(), kind: .fileChange, command: nil, cwd: nil, project: folder, createdAt: Date())
        let move = CodexApprovalRequest(kind: .fileChange, files: [.init(path: folder + "/a.py", operation: "move", diff: "@@\n+x", movePath: folder + "/b.py")])
        let update = CodexApprovalRequest(kind: .fileChange, files: [.init(path: folder + "/src/a.py", operation: "update", diff: "@@\n+x")])
        try require(!ApprovalRules.rule(rule, matches: move, project: folder) && !move.offersStandingDecisions(conversation: false),
                    "a file rule never covers a move and a move card offers no standing decision")
        try require(ApprovalRules.rule(rule, matches: update, project: folder) && update.offersStandingDecisions(conversation: false),
                    "an ordinary update still matches the file rule")

        try protectedRootCheck()

        try await claudeProtectedCheck()
        print("PASS: protected-paths \(protected.count + 2 + 3 + 2 + 3) codex cases (.envrc, AGENTS.override.md, CLAUDE.local.md declined; envrc.md, notes-agents.override.md allowed)")
    }

    static func claudeProtectedCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-claude-protected-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fixture.py")
        try Data(claudePermissionFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [root], claudeExecutable: script, approvalDirectory: root.appendingPathComponent("store"))
        let paths = [".git/x", "CLAUDE.md", ".Git/x",
                     ".envrc", ".ENVRC", "sub/.envrc",
                     "CLAUDE.local.md", "sub/CLAUDE.local.md", "Claude.Local.md", "AGENTS.override.md"]
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: false)
        for path in paths {
            let prompt = "protect " + path
            var request = TaskRequest(kind: .claude, prompt: prompt, target: "Claude Code", projectPath: root.path)
            request.codexPrompt = .init(original: prompt, text: prompt)
            let task = try await host.submit(request)
            var sawCard = false
            var final: TaskRecord?
            for _ in 0..<500 {
                guard let current = await store.get(task.id) else { throw CheckError.failed("missing task") }
                if current.pendingApproval != nil { sawCard = true; _ = try? await host.cancel(task.id) }
                if current.status.isTerminal { final = current; break }
                try await Task.sleep(for: .milliseconds(20))
            }
            try require(final != nil && !sawCard && !FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path),
                        "Claude Write to \(path) is refused without a card")
        }
        print("PASS: protected-paths \(paths.count) claude cases (.envrc, CLAUDE.local.md, AGENTS.override.md refused)")
    }
}
