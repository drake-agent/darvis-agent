import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func terminalHandoffCheck() async throws {
        let session = "0E4F2B1C-8D7A-4B3E-9F21-6A5C4D3E2B10"
        let lower = session.lowercased()
        try require(try TerminalResume.arguments(kind: .claude, executable: "/opt/bin/claude", session: session)
                    == ["/opt/bin/claude", "--resume", lower], "Claude: claude --resume <id>")
        try require(try TerminalResume.arguments(kind: .codex, executable: "codex", session: lower)
                    == ["codex", "resume", lower], "Codex: codex resume <id>")
        for bad in ["", "abc", "\(lower); rm -rf ~", "$(touch /tmp/x)", "\(lower)\n", "{\(lower)}", "'\(lower)'"] {
            var refused = false
            do { _ = try TerminalResume.arguments(kind: .claude, executable: "claude", session: bad) } catch { refused = true }
            try require(refused, "a malformed session id is refused: \(bad.debugDescription)")
        }
        var wrongKind = false
        do { _ = try TerminalResume.arguments(kind: .conversation, executable: "x", session: lower) } catch { wrongKind = true }
        try require(wrongKind, "only Claude Code and Codex tasks open in a terminal")
        try require(ShellCommand.quoted("it's $HOME `x` \"q\"") == "'it'\\''s $HOME `x` \"q\"'", "single-quote quoting")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-terminal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await terminalScriptCheck(root: root, session: lower)
        try await terminalHostCheck(root: root, session: lower)
        print("TERMINAL_HANDOFF_OK")
    }

    private static func terminalScriptCheck(root: URL, session: String) async throws {
        let odd = root.appendingPathComponent("my proj 'q' \"d\" $HOME `id` $(touch pwned)", isDirectory: true)
        try FileManager.default.createDirectory(at: odd, withIntermediateDirectories: true)
        let bin = root.appendingPathComponent("bin $x 'y'", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let record = root.appendingPathComponent("seen.txt")
        let locks = root.appendingPathComponent("lock dir $z", isDirectory: true)
        try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
        let wait = locks.appendingPathComponent("\(session).wait.t1")
        let run = locks.appendingPathComponent("\(session).run.t1")
        let other = locks.appendingPathComponent("\(session).run.t2")
        let cli = bin.appendingPathComponent("claude")
        let body = """
        #!/bin/sh
        { pwd; for a in "$@"; do printf '[%s]\\n' "$a"; done; kill -0 "$(cat \(ShellCommand.quoted(run.path)))" && echo locked; } > \(ShellCommand.quoted(record.path))
        exit 3
        """
        try body.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let arguments = try TerminalResume.arguments(kind: .claude, executable: cli.path, session: session)
        var text = TerminalResume.script(folder: odd.path, arguments: arguments, wait: wait.path, run: run.path)
        try require(text.contains("exec \"${SHELL:-/bin/zsh}\" -l"), "the window keeps a shell after the CLI ends")
        text = text.replacingOccurrences(of: "exec \"${SHELL:-/bin/zsh}\" -l", with: "exit 0")
        func runScript() throws -> Int32 {
            try? FileManager.default.removeItem(at: record)
            let script = root.appendingPathComponent("run.command")
            try text.write(to: script, atomically: true, encoding: .utf8)
            let result = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/bin/sh"), arguments: [script.path],
                                                          environment: ["PATH": "/usr/bin:/bin", "HOME": root.path], input: Data()), timeout: 30)
            try require(!FileManager.default.fileExists(atPath: script.path), "the script removes itself")
            return result.status
        }
        let cliRan = { FileManager.default.fileExists(atPath: record.path) }
        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        try Data("1\n".utf8).write(to: other)

        try Data().write(to: wait)
        try require(try runScript() == 0, "the script runs to its end even when the CLI exits non-zero")
        let seen = try String(contentsOf: record, encoding: .utf8).split(separator: "\n").map(String.init)
        let folder = odd.resolvingSymlinksInPath().path
        try require(seen.count == 4 && URL(fileURLWithPath: seen[0]).resolvingSymlinksInPath().path == folder,
                    "the CLI runs in the task folder, spelled as it is: \(seen)")
        try require(Array(seen[1...2]) == ["[--resume]", "[\(session)]"], "the CLI gets exactly --resume and the id: \(seen)")
        try require(seen[3] == "locked", "the run file holds the running shell's pid: \(seen)")
        try require(!exists(odd.appendingPathComponent("pwned")) && !exists(root.appendingPathComponent("pwned"))
                    && !exists(bin.appendingPathComponent("pwned")), "no $(…) in a path ran")
        try require(!exists(wait) && !exists(run), "the script's own files are gone once the CLI ends")

        try require(try runScript() != 0 && !cliRan(), "a script whose wait file is gone (expired or claimed) never runs the CLI")

        try Data().write(to: wait)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: wait.path)
        try require(try runScript() != 0 && !cliRan(), "a script that cannot write its pid stops before the CLI")
        try require(!exists(run) && !exists(wait), "and drops the claim it could not fill")
        try require(try String(contentsOf: other, encoding: .utf8) == "1\n", "another script's run file is never touched")
        try FileManager.default.removeItem(at: other)
    }

    private static func terminalHostCheck(root: URL, session: String) async throws {
        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let store = try TaskStore(directory: root.appendingPathComponent("store", isDirectory: true))
        let host = HostClient(store: store, codexExecutable: URL(fileURLWithPath: "/usr/bin/true"), allowedProjects: [project], approvalDirectory: root)
        func refusal(_ id: UUID) async -> String? {
            do { _ = try await host.openInTerminal(id); return nil } catch { return error.localizedDescription }
        }
        let lockFolder = root.appendingPathComponent("terminal-handoff", isDirectory: true)

        let running = try await store.submit(TaskRequest(kind: .codex, prompt: "고쳐 줘", target: "Codex", projectPath: project.path))
        _ = try await store.update(running.id, generation: running.generation, status: .running, progress: "진행", threadID: session)
        try require(await refusal(running.id)?.contains(TerminalResume.runningHere) == true, "a running task is refused")

        let bad = try await store.submit(TaskRequest(kind: .codex, prompt: "고쳐 줘", target: "Codex", projectPath: project.path))
        _ = try await store.update(bad.id, generation: bad.generation, status: .running, progress: "진행", threadID: "x'; rm -rf ~; '")
        _ = try await store.update(bad.id, generation: bad.generation, status: .completed, progress: "끝", result: "끝")
        try require(await refusal(bad.id)?.contains(TerminalResume.badSession) == true, "a malformed id is refused")

        let done = try await store.submit(TaskRequest(kind: .codex, prompt: "고쳐 줘", target: "Codex", projectPath: project.path))
        _ = try await store.update(done.id, generation: done.generation, status: .running, progress: "진행", threadID: session.uppercased())
        _ = try await store.update(done.id, generation: done.generation, status: .completed, progress: "끝", result: "끝")
        let doneRefusal = await refusal(done.id)
        try require(doneRefusal?.contains(TerminalResume.runningHere) == true,
                    "a finished task is refused while another task on the same session runs: \(String(describing: doneRefusal))")
        try require(!FileManager.default.fileExists(atPath: lockFolder.path), "no refusal writes a script or a lock")

        let parent = try await store.submit(TaskRequest(kind: .claude, prompt: "고쳐 줘", target: "Claude Code", projectPath: project.path))
        let other = UUID().uuidString.lowercased()
        _ = try await store.update(parent.id, generation: parent.generation, status: .running, progress: "진행", threadID: other)
        let parentDone = try await store.update(parent.id, generation: parent.generation, status: .completed, progress: "끝", result: "끝")
        var child = TaskRecord(kind: .claude, title: "이어서", prompt: "더", target: "Claude Code", projectPath: project.path, status: .running)
        child.parentTaskID = parent.id
        try require(TerminalResume.busy(parentDone, in: [parentDone, child]), "a follow-up without a session id yet keeps the session busy")
        child.status = .completed
        try require(!TerminalResume.busy(parentDone, in: [parentDone, child]), "a finished follow-up does not")
        try require(TerminalResume.busy(parentDone, in: [parentDone, child], live: [child.id]), "nor does a finished one whose agent process lives on")

        var unknown = parentDone
        unknown.status = .unknown
        try require(TerminalResume.refusal(unknown, busy: false, held: false) == TerminalResume.unsettled, "an unsettled run is refused")
        unknown.recoveryCheckedAt = Date()
        try require(TerminalResume.refusal(unknown, busy: false, held: false) == TerminalResume.unsettled, "a check that left it unknown does not open it")
        child.status = .unknown
        try require(TerminalResume.busy(parentDone, in: [parentDone, child]), "an unknown follow-up keeps the session busy")

        func git(_ arguments: String...) throws {
            let result = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", project.path] + arguments,
                                                          environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
            try require(result.status == 0, "git \(arguments.joined(separator: " ")): \(result.output)")
        }
        try git("init", "-q")
        try "a\n".write(to: project.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try git("add", ".")
        try git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "a")
        let split = try await store.submit(TaskRequest(kind: .codex, prompt: "고쳐 줘", target: "Codex", projectPath: project.path))
        _ = try await store.update(split.id, generation: split.generation, status: .running, progress: "진행", threadID: UUID().uuidString)
        _ = try await store.update(split.id, generation: split.generation, status: .completed, progress: "끝", result: "끝")
        let made = await AgentWorkspace.create(project: project, root: split.id)
        try require(made != nil, "worktree made")
        try FileManager.default.removeItem(at: made!)
        let gone = await refusal(split.id)
        try require(gone == TerminalResume.noWorkspace, "a removed worktree is refused: \(String(describing: gone))")
        try require(!FileManager.default.fileExists(atPath: lockFolder.path), "no refusal writes a script or a lock")

        let finished = try await store.get(done.id)!
        try require(TerminalResume.refusal(finished, busy: false, held: false) == nil, "a finished task on a free session can open")
        try require(TerminalResume.refusal(try await store.get(running.id)!, busy: false, held: false) == TerminalResume.runningHere, "the card names the running reason")

        try FileManager.default.createDirectory(at: lockFolder, withIntermediateDirectories: true)
        let runFile = lockFolder.appendingPathComponent("\(session).run.a")
        let waitFile = lockFolder.appendingPathComponent("\(session).wait.b")
        let unrelated = lockFolder.appendingPathComponent("\(UUID().uuidString.lowercased()).run.c")
        try Data("\(getpid())\n".utf8).write(to: unrelated)
        try Data("\(getpid())\n".utf8).write(to: runFile)
        try require(TerminalHandoff.isHeld(root, session: session.uppercased()), "a live terminal holds the session")
        do { try await host.refuseTerminalHeld(session); try require(false, "a Darvis run on a held session is refused") }
        catch { try require(error.localizedDescription.contains(TerminalResume.heldInTerminal), "held run reason: \(error)") }
        _ = try await store.update(running.id, generation: running.generation, status: .completed, progress: "끝", result: "끝")
        try require(await refusal(done.id) == TerminalResume.heldInTerminal, "a second terminal on a held session is refused")
        try FileManager.default.removeItem(at: runFile)
        try Data().write(to: waitFile)
        try require(TerminalHandoff.isHeld(root, session: session), "a wait file holds while Terminal starts")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: waitFile.path)
        try require(!TerminalHandoff.isHeld(root, session: session), "an old wait file is stale")
        try require(!FileManager.default.fileExists(atPath: waitFile.path), "a stale wait file is removed, so its late script stops")
        let oldWait = lockFolder.appendingPathComponent("\(session).wait.d")
        try Data().write(to: oldWait)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3_600)], ofItemAtPath: oldWait.path)
        try FileManager.default.moveItem(at: oldWait, to: runFile)
        try require(TerminalHandoff.isHeld(root, session: session), "a fresh claim of an old wait file holds")
        try require(FileManager.default.fileExists(atPath: runFile.path), "and is not removed")
        try Data("\(getpid())\n".utf8).write(to: runFile)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: runFile.path)
        try require(!TerminalHandoff.isHeld(root, session: session), "a pid started after the run file was written is someone else")
        try Data("999999\n".utf8).write(to: runFile)
        try require(!TerminalHandoff.isHeld(root, session: session), "a dead pid is stale")
        try require(!FileManager.default.fileExists(atPath: runFile.path), "a stale run file is removed")
        try require(FileManager.default.fileExists(atPath: unrelated.path), "another session's file is left alone")
        try await host.refuseTerminalHeld(session)
    }
}
