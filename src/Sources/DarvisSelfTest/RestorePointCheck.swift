import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func restorePointCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        @discardableResult func git(_ arguments: String..., in folder: URL? = nil) throws -> String {
            let result = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                                          arguments: ["-C", (folder ?? repo).path, "-c", "user.name=t", "-c", "user.email=t@t"] + arguments,
                                                          environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
            try require(result.status == 0, "git \(arguments.joined(separator: " ")): \(result.output)")
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        @discardableResult func side(_ arguments: String...) throws -> String {
            let result = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                                          arguments: ["--git-dir", repo.appendingPathComponent(".git/darvis-restore.git").path] + arguments,
                                                          environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
            try require(result.status == 0, "side git \(arguments.joined(separator: " ")): \(result.output)")
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func write(_ text: String, _ name: String) throws {
            try Data(text.utf8).write(to: repo.appendingPathComponent(name))
        }
        func read(_ name: String) -> String? {
            (try? Data(contentsOf: repo.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) }
        }

        let store = try TaskStore(directory: root.appendingPathComponent("store", isDirectory: true))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [repo], approvalDirectory: root)
        func build(_ parent: UUID? = nil) async throws -> TaskRecord {
            try await store.submit(TaskRequest(kind: .codex, prompt: "고쳐 줘", target: "Codex", projectPath: repo.path, parentTaskID: parent))
        }
        try git("init", "-q", "-b", "main")
        let empty = try await build()
        try await host.recordBuildStart(empty, directory: repo)
        try require(await store.get(empty.id)?.restorePoint == nil, "a repository with no commit gets no restore point")
        _ = try await store.update(empty.id, generation: empty.generation, status: .cancelled, progress: "멈춤")

        try write("ignored.log\n", ".gitignore")
        try write("tracked 1\n", "tracked.txt")
        try write("staged 1\n", "staged.txt")
        try write("keep 1\n", "keep.txt")
        try write("gone 1\n", "gone.txt")
        try git("add", ".")
        try git("commit", "-qm", "start")
        try write("tracked 1\nAlex's edit\n", "tracked.txt")
        try write("staged 2\n", "staged.txt")
        try git("add", "staged.txt")
        try write("staged 2\nnot staged\n", "staged.txt")
        try write("Alex's notes\n", "notes.txt")
        try write("build output 1\n", "ignored.log")
        let startHead = try git("rev-parse", "HEAD")
        let startStatus = try git("status", "--porcelain=v1", "--untracked-files=all")
        let startUntracked = try git("ls-files", "--others", "--exclude-standard")
        let startFiles = Dictionary(uniqueKeysWithValues: ["tracked.txt", "staged.txt", "keep.txt", "gone.txt", "notes.txt", ".gitignore"].map { ($0, read($0)) })
        let indexFile = repo.appendingPathComponent(".git/index")

        let before = (status: try git("status", "--porcelain"), stash: try git("stash", "list"), index: try Data(contentsOf: indexFile),
                      head: try git("rev-parse", "HEAD"), branch: try git("symbolic-ref", "HEAD"))
        let record = try await build()
        try await host.recordBuildStart(record, directory: repo)
        let index = try Data(contentsOf: indexFile)
        let after = (stash: try git("stash", "list"), head: try git("rev-parse", "HEAD"), branch: try git("symbolic-ref", "HEAD"))
        try require(after.stash == before.stash && index == before.index && after.head == before.head && after.branch == before.branch,
                    "taking the restore point leaves stash, index and HEAD as they were")
        try require(try git("status", "--porcelain") == before.status, "taking the restore point leaves git status as it was")
        guard let point = await store.get(record.id)?.restorePoint else { throw CheckError.failed("the run's restore point is on its record") }
        try require(try side("rev-parse", point.ref) == point.commit && point.head == startHead && point.branch == "refs/heads/main",
                    "the restore point is kept under its own ref in the private repository, with the start HEAD and branch")
        try require(try git("for-each-ref").split(separator: "\n").count == 1, "the project gets no new ref")
        let notesBlob = try git("hash-object", "notes.txt")
        let inProject = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                                         arguments: ["-C", repo.path, "cat-file", "-e", notesBlob],
                                                         environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
        try require(inProject.status != 0 && (try side("cat-file", "-t", notesBlob)) == "blob",
                    "an untracked file's content goes to the private repository only, not the project's store")
        let mirror = root.appendingPathComponent("mirror.git", isDirectory: true)
        try git("init", "-q", "--bare", mirror.path)
        try git("push", "-q", "--mirror", mirror.path)
        let leaked = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                                      arguments: ["--git-dir", mirror.path, "cat-file", "-e", point.commit],
                                                      environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
        try require(leaked.status != 0, "a mirror push of the project does not carry the restore point")

        _ = try await store.update(record.id, generation: record.generation, status: .running, progress: "진행", threadID: UUID().uuidString.lowercased())
        try require(!RestorePoint.offersUndo(try await requireRecord(store, record.id)), "a running task offers no 되돌리기")
        try write("keep 1\nthe run's edit\n", "keep.txt")
        try FileManager.default.removeItem(at: repo.appendingPathComponent("gone.txt"))
        try write("made by the run\n", "new.txt")
        try git("add", "-A")
        try git("commit", "-qm", "the run")
        let runCommit = try git("rev-parse", "HEAD")
        try write("build output 2\n", "ignored.log")
        _ = try await store.update(record.id, generation: record.generation, status: .completed, progress: "끝", result: "끝")
        try require(RestorePoint.offersUndo(try await requireRecord(store, record.id)), "a finished run with a restore point offers 되돌리기")

        func refused(_ label: String) async throws {
            let state = try folderState(repo)
            var thrown = false
            do { _ = try await host.undoRun(record.id) } catch { thrown = true }
            try require(thrown, "\(label): refused")
            try require(try folderState(repo) == state, "\(label): nothing in the folder changed")
            try require(await store.get(record.id)?.restorePoint?.undo == nil, "\(label): the record still offers 되돌리기")
        }

        let other = try await build()
        try await refused("another unfinished coding task in the folder")
        _ = try await store.update(other.id, generation: other.generation, status: .cancelled, progress: "멈춤")

        try git("switch", "-q", "-c", "other")
        try await refused("the branch is not the one the run started on")
        try git("switch", "-q", "main")

        try side("update-ref", "-d", point.ref)
        try await refused("the restore point ref is missing")
        try side("update-ref", point.ref, point.commit)

        let lock = repo.appendingPathComponent(".git/index.lock")
        FileManager.default.createFile(atPath: lock.path, contents: Data())
        try await refused("another git command holds the index")
        try FileManager.default.removeItem(at: lock)

        let original = root.appendingPathComponent("repo-original", isDirectory: true)
        try FileManager.default.moveItem(at: repo, to: original)
        try git("clone", "-q", "--branch", "main", original.path, repo.path, in: root)
        try await refused("the folder is another repository now")
        try FileManager.default.removeItem(at: repo)
        try FileManager.default.moveItem(at: original, to: repo)

        try write("ignored.log\ngone.txt\n", ".gitignore")
        try write("ignored, made after the run\n", "gone.txt")
        try await refused("an ignored file sits where a start file goes back")
        try write("ignored.log\n", ".gitignore")
        try FileManager.default.removeItem(at: repo.appendingPathComponent("gone.txt"))

        let blocker = try await build()
        let split = try await build()
        let worktree = try await host.codingDirectory(split)
        try require(worktree != repo, "the second task works in its own worktree")
        try await host.recordBuildStart(split, directory: worktree)
        _ = try await store.update(blocker.id, generation: blocker.generation, status: .cancelled, progress: "멈춤")
        _ = try await store.update(split.id, generation: split.generation, status: .completed, progress: "끝", result: "끝")
        let splitRecord = try await requireRecord(store, split.id)
        try require(splitRecord.restorePoint == nil && !RestorePoint.offersUndo(splitRecord), "a worktree run has no restore point and no 되돌리기")
        let worktreeState = try folderState(repo)
        var worktreeRefused = false
        do { _ = try await host.undoRun(split.id) } catch { worktreeRefused = true }
        try require(worktreeRefused && (try folderState(repo)) == worktreeState, "a worktree run's 되돌리기 is refused and changes nothing")

        try git("reflog", "expire", "--expire=now", "--all")
        try git("gc", "-q", "--prune=now")

        let undone = try await host.undoRun(record.id)
        try require(try git("cat-file", "-p", ":staged.txt") == "staged 2", "the restored index reads its staged file with plain git")
        for (name, text) in startFiles { try require(read(name) == text, "\(name) is back as it was at the start") }
        try require(read("new.txt") == nil, "the file the run made is gone")
        try require(try git("ls-files", "--others", "--exclude-standard") == startUntracked, "the untracked files are the start's")
        let (endHead, endBranch) = (try git("rev-parse", "HEAD"), try git("symbolic-ref", "HEAD"))
        try require(endHead == startHead && endBranch == "refs/heads/main", "HEAD and branch are the start's")
        try require(try git("status", "--porcelain=v1", "--untracked-files=all") == startStatus, "git status is the start's")
        try require(read("ignored.log") == "build output 2\n", "the ignored file is left as it is")
        guard let undo = undone.restorePoint?.undo, undo.state == .done else { throw CheckError.failed("the record says the run was undone") }
        try require(try side("rev-parse", undo.ref) == undo.commit, "the second restore point has its own ref")
        try require(try side("show", "\(undo.commit):new.txt") == "made by the run", "the second restore point holds the run's new file")
        try require(try side("rev-parse", "\(undo.commit)^1") == runCommit && (try side("cat-file", "-t", runCommit)) == "commit",
                    "the run's commit is kept with the second restore point")
        try require(!RestorePoint.offersUndo(undone), "an undone run offers no 되돌리기")
        var again = false
        do { _ = try await host.undoRun(record.id) } catch { again = true }
        try require(again, "되돌리기 cannot run twice")

        let encoded = try JSONEncoder().encode(splitRecord)
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { throw CheckError.failed("record json") }
        object.removeValue(forKey: "restorePoint")
        let old = try JSONDecoder().decode(TaskRecord.self, from: try JSONSerialization.data(withJSONObject: object))
        try require(old.restorePoint == nil && !RestorePoint.offersUndo(old), "an older record decodes and offers no 되돌리기")
        try await restorePointEdgeCheck(root)
        try await restorePointNoLeakCheck(root)
        print("RESTORE_POINT_OK")
    }

    private static func restorePointNoLeakCheck(_ root: URL) async throws {
        let repo = root.appendingPathComponent("no-leak", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        func gitRaw(_ arguments: [String]) -> (status: Int32, output: String) {
            let result = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                                          arguments: ["-c", "user.name=t", "-c", "user.email=t@t"] + arguments,
                                                          environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 60)
            return (result.status, result.output)
        }
        func checked(_ arguments: [String]) throws -> String {
            let result = gitRaw(arguments)
            try require(result.status == 0, "git \(arguments.joined(separator: " ")): \(result.output)")
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        @discardableResult func git(_ arguments: String..., in folder: URL? = nil) throws -> String {
            try checked(["-C", (folder ?? repo).path] + arguments)
        }
        func side(_ arguments: String...) throws -> String {
            try checked(["--git-dir", repo.appendingPathComponent(".git/darvis-restore.git").path] + arguments)
        }
        func objects(_ folder: URL) throws -> Set<String> {
            Set(try git("cat-file", "--batch-all-objects", "--batch-check=%(objectname)", in: folder).split(separator: "\n").map(String.init))
        }
        func holds(_ folder: URL, _ marker: String) throws -> Bool {
            try git("cat-file", "--batch-all-objects", "--batch", in: folder).contains(marker)
        }
        func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: repo.appendingPathComponent(name)) }
        let store = try TaskStore(directory: root.appendingPathComponent("no-leak-store", isDirectory: true))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [repo], approvalDirectory: root)

        let markerA = "no-leak-marker-a-\(UUID().uuidString)", markerB = "no-leak-marker-b-\(UUID().uuidString)"
        try git("init", "-q", "-b", "main")
        try write("app 1\n", "app.txt")
        try write("staged 1\n", "staged.txt")
        try git("add", ".")
        try git("commit", "-qm", "start")
        try write("staged 2\n", "staged.txt")
        try git("add", "staged.txt")
        try write("staged 2\nnot staged\n", "staged.txt")
        let stagedBlob = try git("rev-parse", ":staged.txt")
        let envStart = Data("MARKER=\(markerA)\n".utf8)
        try envStart.write(to: repo.appendingPathComponent(".env"))
        let startHead = try git("rev-parse", "HEAD")
        let startStatus = try git("status", "--porcelain=v1", "--untracked-files=all")
        try require(!FileManager.default.fileExists(atPath: repo.appendingPathComponent(".git/objects/info/alternates").path),
                    "no-leak: the project reads no other store")

        let beforeFirst = try objects(repo)
        let record = try await store.submit(TaskRequest(kind: .codex, prompt: "고쳐 줘", target: "Codex", projectPath: repo.path))
        try await host.recordBuildStart(record, directory: repo)
        guard let point = await store.get(record.id)?.restorePoint else { throw CheckError.failed("no-leak: the run has a restore point") }
        try require(try objects(repo) == beforeFirst, "no-leak: the first restore point adds no object to the project's store")
        try require(!(try holds(repo, markerA)), "no-leak: the project's store does not hold the start .env")

        _ = try await store.update(record.id, generation: record.generation, status: .running, progress: "진행", threadID: UUID().uuidString.lowercased())
        try Data("MARKER=\(markerB)\n".utf8).write(to: repo.appendingPathComponent(".env"))
        try git("reset", "-q", "--", "staged.txt")
        try write("app 1\nthe run's edit\n", "app.txt")
        try git("add", "app.txt")
        try git("commit", "-qm", "the run")
        _ = try await store.update(record.id, generation: record.generation, status: .completed, progress: "끝", result: "끝")

        try git("reflog", "expire", "--expire=now", "--all")
        try git("gc", "-q", "--prune=now")
        try require(gitRaw(["-C", repo.path, "cat-file", "-e", stagedBlob]).status != 0, "no-leak: the gc really dropped the staged blob")

        let beforeUndo = try objects(repo)
        let undone = try await host.undoRun(record.id)
        let added = try objects(repo).subtracting(beforeUndo)
        let indexTree = try git("write-tree")
        let indexObjects = Set(try git("rev-list", "--objects", indexTree).split(separator: "\n").map { String($0.prefix(while: { $0 != " " })) })
        try require(added.isSubset(of: indexObjects), "no-leak: 되돌리기 adds only the start index's objects to the project's store")
        try require(!(try holds(repo, markerA)) && !(try holds(repo, markerB)), "no-leak: the project's store holds neither .env")

        let clone = root.appendingPathComponent("no-leak-clone", isDirectory: true)
        try git("clone", "-q", repo.path, clone.path, in: root)
        try require(!(try holds(clone, markerA)) && !(try holds(clone, markerB)), "no-leak: a local clone holds neither .env")
        try require(gitRaw(["-C", repo.path, "fsck", "--no-progress"]).status == 0, "no-leak: git fsck in the project reports no error")
        try git("gc", "-q", "--prune=now")
        try require(gitRaw(["-C", repo.path, "fsck", "--no-progress"]).status == 0, "no-leak: git gc after both points keeps the project whole")

        try require(try Data(contentsOf: repo.appendingPathComponent(".env")) == envStart, "no-leak: .env is back byte for byte")
        try require(try git("cat-file", "-p", ":staged.txt") == "staged 2", "no-leak: the staged change is back in the index")
        try require(try git("rev-parse", "HEAD") == startHead, "no-leak: HEAD is the start's")
        try require(try git("status", "--porcelain=v1", "--untracked-files=all") == startStatus, "no-leak: git status is the start's")
        guard let undo = undone.restorePoint?.undo, undo.state == .done else { throw CheckError.failed("no-leak: the run was undone") }
        try require(try side("show", "\(undo.commit):.env") == "MARKER=\(markerB)", "no-leak: the second restore point holds the run's .env")
        try require(try side("show", "\(point.commit):.env") == "MARKER=\(markerA)", "no-leak: the first restore point holds the start .env")
        print("RESTORE_POINT_NO_LEAK_OK")
    }

    private static func restorePointEdgeCheck(_ root: URL) async throws {
        let repo = root.appendingPathComponent("edge", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        @discardableResult func git(_ arguments: String...) throws -> String {
            let result = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                                          arguments: ["-C", repo.path, "-c", "user.name=t", "-c", "user.email=t@t"] + arguments,
                                                          environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
            try require(result.status == 0, "git \(arguments.joined(separator: " ")): \(result.output)")
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let store = try TaskStore(directory: root.appendingPathComponent("edge-store", isDirectory: true))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [repo], approvalDirectory: root)
        func build() async throws -> TaskRecord {
            try await store.submit(TaskRequest(kind: .codex, prompt: "고쳐 줘", target: "Codex", projectPath: repo.path))
        }
        try git("init", "-q", "-b", "main")
        try Data("# readme\n".utf8).write(to: repo.appendingPathComponent("README.md"))
        try git("add", ".")
        try git("commit", "-qm", "start")

        let rename = try await build()
        try await host.recordBuildStart(rename, directory: repo)
        _ = try await store.update(rename.id, generation: rename.generation, status: .running, progress: "진행")
        try git("mv", "README.md", "tmp.md")
        try git("mv", "tmp.md", "readme.md")
        try git("commit", "-qm", "lower case")
        _ = try await store.update(rename.id, generation: rename.generation, status: .completed, progress: "끝", result: "끝")
        _ = try await host.undoRun(rename.id)
        let names = try FileManager.default.contentsOfDirectory(atPath: repo.path).filter { $0 != ".git" }
        try require(names == ["README.md"] && (try git("status", "--porcelain")).isEmpty, "a case-only rename is undone: README.md is back")

        try Data("*.txt text\n".utf8).write(to: repo.appendingPathComponent(".gitattributes"))
        try git("add", ".gitattributes")
        try git("commit", "-qm", "attributes")
        try Data("draft\r\nline\r\n".utf8).write(to: repo.appendingPathComponent("draft.txt"))
        let crlf = try await build()
        try await host.recordBuildStart(crlf, directory: repo)
        try require(await store.get(crlf.id)?.restorePoint == nil, "a CRLF file under a text rule: no restore point, the run goes on")
    }

    private static func requireRecord(_ store: TaskStore, _ id: UUID) async throws -> TaskRecord {
        guard let record = await store.get(id) else { throw CheckError.failed("task \(id) is stored") }
        return record
    }

    private static func folderState(_ folder: URL) throws -> [String: String] {
        var state: [String: String] = [:]
        let base = folder.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return state }
        for case let file as URL in walker {
            let path = String(file.resolvingSymlinksInPath().path.dropFirst(base.count + 1))
            if path.hasPrefix(".git/objects") || path.hasPrefix(".git/darvis-restore.git/objects") || path.hasPrefix(".git/logs")
                || path == ".git/ORIG_HEAD" { continue }
            guard (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            state[path] = (try Data(contentsOf: file)).sha256Hex
        }
        return state
    }
}
