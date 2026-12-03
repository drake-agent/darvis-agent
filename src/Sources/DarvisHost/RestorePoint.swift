import Foundation
import CryptoKit
import Darwin
import DarvisCore

public enum RestorePoints {
    static let timeout: TimeInterval = 120
    static let git = URL(fileURLWithPath: "/usr/bin/git")
    static let inProgress = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "rebase-merge", "rebase-apply", "sequencer"]
    static let sideName = "darvis-restore.git"

    struct Snapshot { let commit: String, head: String, branch: String, tree: String, indexTree: String, gitDir: URL }

    enum Refusal: Error {
        case ineligible
        case failed
    }

    static func environment(index: URL?, objects: URL? = nil, writes: (store: URL, project: URL)? = nil) -> [String: String] {
        var environment = GitHubCLI.commandEnvironment()
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        for role in ["AUTHOR", "COMMITTER"] {
            environment["GIT_\(role)_NAME"] = "Darvis"
            environment["GIT_\(role)_EMAIL"] = "darvis@localhost"
        }
        if let index { environment["GIT_INDEX_FILE"] = index.path }
        if let objects { environment["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = objects.path }
        if let writes {
            environment["GIT_OBJECT_DIRECTORY"] = writes.store.path
            environment["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = writes.project.path
        }
        return environment
    }

    static let options = ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "commit.gpgSign=false", "-c", "core.quotepath=off"]

    static func run(_ folder: URL, _ arguments: [String], index: URL? = nil, objects: URL? = nil, writes: (store: URL, project: URL)? = nil,
                    input: Data = Data()) async -> (status: Int32, output: String) {
        var command = ChildProcess.Command(executable: git, arguments: ["-C", folder.path] + options + arguments,
                                           environment: environment(index: index, objects: objects, writes: writes), input: input)
        command.discardsStderr = true
        return await ChildProcess.executeLocal(command, timeout: timeout)
    }

    static func value(_ folder: URL, _ arguments: [String], index: URL? = nil, objects: URL? = nil,
                      writes: (store: URL, project: URL)? = nil) async -> String? {
        let result = await run(folder, arguments, index: index, objects: objects, writes: writes)
        return result.status == 0 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    static func fields(_ folder: URL, _ arguments: [String], index: URL? = nil, objects: URL? = nil,
                       writes: (store: URL, project: URL)? = nil) async -> [String]? {
        let result = await run(folder, arguments, index: index, objects: objects, writes: writes)
        return result.status == 0 ? result.output.split(separator: "\0", omittingEmptySubsequences: true).map(String.init) : nil
    }

    static func pack(_ folder: URL, _ tips: [String], base: String, into: URL, objects: URL) async -> Bool {
        guard let list = await value(folder, ["rev-list", "--objects"] + tips + ["--not", base], objects: objects) else { return false }
        return await run(folder, ["pack-objects", "-q", into.appendingPathComponent("pack/pack").path],
                         objects: objects, input: Data((list + "\n").utf8)).status == 0
    }

    static func side(_ repository: URL, _ arguments: [String]) async -> String? {
        var command = ChildProcess.Command(executable: git, arguments: ["--git-dir", repository.path] + options + arguments,
                                           environment: environment(index: nil), input: Data())
        command.discardsStderr = true
        let result = await ChildProcess.executeLocal(command, timeout: timeout)
        return result.status == 0 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    static func sideRepository(_ gitDir: URL) -> URL { gitDir.appendingPathComponent(sideName, isDirectory: true) }
    static func sideObjects(_ gitDir: URL) -> URL { sideRepository(gitDir).appendingPathComponent("objects", isDirectory: true) }

    static func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }

    static func primaryGitDirectory(_ folder: URL) async -> URL? {
        guard let top = await value(folder, ["rev-parse", "--show-toplevel"]), AgentWorkspace.normalized(top) == AgentWorkspace.normalized(folder.path),
              let gitDir = await value(folder, ["rev-parse", "--absolute-git-dir"]),
              let common = await value(folder, ["rev-parse", "--path-format=absolute", "--git-common-dir"]),
              AgentWorkspace.normalized(gitDir) == AgentWorkspace.normalized(common) else { return nil }
        return URL(fileURLWithPath: gitDir, isDirectory: true)
    }

    static func operationInProgress(_ gitDir: URL) -> Bool {
        inProgress.contains { FileManager.default.fileExists(atPath: gitDir.appendingPathComponent($0).path) }
    }

    static func indexBlocks(_ folder: URL) async -> Bool? {
        guard let entries = await fields(folder, ["ls-files", "-s", "-z"]) else { return nil }
        return entries.contains { entry in
            entry.hasPrefix("160000 ") || entry.split(separator: "\t", maxSplits: 1).first.map { !$0.hasSuffix(" 0") } == true
        }
    }

    static func rewritesBytes(_ folder: URL) async -> Bool? {
        if let crlf = await value(folder, ["config", "--get", "core.autocrlf"]), ["true", "input"].contains(crlf.lowercased()) { return true }
        if await value(folder, ["config", "--get", "core.eol"])?.lowercased() == "crlf" { return true }
        if await value(folder, ["config", "--bool", "core.sparseCheckout"]) == "true" { return true }
        let script = "\"$1\" -C \"$2\" ls-files -z --cached --others --exclude-standard"
            + " | \"$1\" -C \"$2\" check-attr -z --stdin filter eol working-tree-encoding ident text"
        var command = ChildProcess.Command(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script, "sh", git.path, folder.path],
                                           environment: environment(index: nil), input: Data())
        command.discardsStderr = true
        let result = await ChildProcess.executeLocal(command, timeout: timeout)
        guard result.status == 0 else { return nil }
        let parts = result.output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        while index + 2 < parts.count {
            let (path, attribute, setting) = (parts[index], parts[index + 1], parts[index + 2])
            index += 3
            guard !["unspecified", "unset"].contains(setting) else { continue }
            guard attribute == "text" else { return true }
            guard !path.contains("\u{FFFD}") else { return true }
            let file = folder.appendingPathComponent(path)
            var info = stat()
            guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
            guard let data = try? Data(contentsOf: file) else { return true }
            if data.contains(0x0D) { return true }
        }
        return false
    }

    static func ensureSide(_ folder: URL, _ gitDir: URL) async -> Bool {
        let repository = sideRepository(gitDir)
        if FileManager.default.fileExists(atPath: repository.appendingPathComponent("HEAD").path) { return true }
        return await value(folder, ["init", "-q", "--bare", repository.path]) != nil
    }

    static func snapshot(_ folder: URL) async -> Result<Snapshot, Refusal> {
        guard let gitDir = await primaryGitDirectory(folder),
              let head = await value(folder, ["rev-parse", "--verify", "-q", "HEAD^{commit}"]),
              let branch = await value(folder, ["symbolic-ref", "-q", "HEAD"]), branch.hasPrefix("refs/heads/"),
              !operationInProgress(gitDir) else { return .failure(.ineligible) }
        guard let blocked = await indexBlocks(folder), let rewrites = await rewritesBytes(folder) else { return .failure(.failed) }
        guard !blocked, !rewrites else { return .failure(.ineligible) }
        guard await ensureSide(folder, gitDir) else { return .failure(.failed) }
        let writes = (store: sideObjects(gitDir), project: gitDir.appendingPathComponent("objects", isDirectory: true))
        guard let scratch = try? scratch() else { return .failure(.failed) }
        defer { try? FileManager.default.removeItem(at: scratch) }
        let index = scratch.appendingPathComponent("index")
        guard let path = await value(folder, ["rev-parse", "--git-path", "index"]) else { return .failure(.failed) }
        let real = path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
        if let bytes = try? Data(contentsOf: real) {
            do { try bytes.write(to: index) } catch { return .failure(.failed) }
        } else if FileManager.default.fileExists(atPath: real.path) {
            return .failure(.failed)
        } else {
            guard await value(folder, ["read-tree", head], index: index) != nil else { return .failure(.failed) }
        }
        guard let indexTree = await value(folder, ["write-tree"], index: index, writes: writes),
              await value(folder, ["add", "-A", "--", ":/"], index: index, writes: writes) != nil,
              let tree = await value(folder, ["write-tree"], index: index, writes: writes),
              let entries = await fields(folder, ["ls-tree", "-r", "-z", tree], writes: writes) else { return .failure(.failed) }
        guard !entries.contains(where: { $0.hasPrefix("160000 ") }) else { return .failure(.ineligible) }
        guard let indexCommit = await value(folder, ["commit-tree", indexTree, "-p", head, "-m", "Darvis restore point: index"], writes: writes),
              let commit = await value(folder, ["commit-tree", tree, "-p", head, "-p", indexCommit, "-m", "Darvis restore point"],
                                       writes: writes)
        else { return .failure(.failed) }
        return .success(Snapshot(commit: commit, head: head, branch: branch, tree: tree, indexTree: indexTree, gitDir: gitDir))
    }

    static func pin(_ folder: URL, _ snapshot: Snapshot, id: String, base: String) async -> Bool {
        let repository = sideRepository(snapshot.gitDir), objects = sideObjects(snapshot.gitDir)
        guard await pack(folder, [snapshot.commit], base: base, into: objects, objects: objects) else { return false }
        _ = await side(repository, ["prune-packed", "-q"])
        return await side(repository, ["update-ref", "-m", "Darvis restore point", RestorePoint.ref(id), snapshot.commit, ""]) != nil
    }

    static func take(_ folder: URL) async throws -> RestorePoint? {
        switch await snapshot(folder) {
        case .failure(.ineligible): return nil
        case .failure(.failed): throw DarvisError.unsupported(RestorePoint.Copy.takeFailed)
        case .success(let snapshot):
            let id = UUID().uuidString.lowercased()
            guard await pin(folder, snapshot, id: id, base: snapshot.head) else { throw DarvisError.unsupported(RestorePoint.Copy.takeFailed) }
            return RestorePoint(id: id, commit: snapshot.commit, head: snapshot.head, branch: snapshot.branch, directory: AgentWorkspace.normalized(folder.path))
        }
    }

    struct Checked {
        let head: String, indexFile: URL, indexHash: Data?, startTree: String, startIndexTree: String, objects: URL, projectObjects: URL
    }

    static func hash(_ file: URL) -> Data? { (try? Data(contentsOf: file)).map { Data(SHA256.hash(data: $0)) } }

    static func check(_ point: RestorePoint) async throws -> Checked {
        let folder = URL(fileURLWithPath: point.directory, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw DarvisError.unsupported(RestorePoint.Copy.folderGone)
        }
        guard let gitDir = await primaryGitDirectory(folder) else { throw DarvisError.unsupported(RestorePoint.Copy.otherRepository) }
        let objects = sideObjects(gitDir)
        guard await side(sideRepository(gitDir), ["rev-parse", "-q", "--verify", "\(point.ref)^{commit}"]) == point.commit else {
            throw DarvisError.unsupported(RestorePoint.Copy.missing)
        }
        guard await value(folder, ["cat-file", "-e", "\(point.head)^{commit}"], objects: objects) != nil else {
            throw DarvisError.unsupported(RestorePoint.Copy.otherRepository)
        }
        guard await value(folder, ["rev-parse", "-q", "--verify", "\(point.commit)^1"], objects: objects) == point.head,
              let startTree = await value(folder, ["rev-parse", "-q", "--verify", "\(point.commit)^{tree}"], objects: objects),
              let startIndexTree = await value(folder, ["rev-parse", "-q", "--verify", "\(point.commit)^2^{tree}"], objects: objects) else {
            throw DarvisError.unsupported(RestorePoint.Copy.missing)
        }
        let listed = await run(folder, ["rev-list", "--objects", "--missing=print", point.head, startTree, startIndexTree], objects: objects)
        guard listed.status == 0, !listed.output.split(separator: "\n").contains(where: { $0.hasPrefix("?") }) else {
            throw DarvisError.unsupported(RestorePoint.Copy.missing)
        }
        guard !operationInProgress(gitDir) else { throw DarvisError.unsupported(RestorePoint.Copy.gitBusy) }
        guard await value(folder, ["symbolic-ref", "-q", "HEAD"]) == point.branch,
              let head = await value(folder, ["rev-parse", "--verify", "-q", "HEAD^{commit}"]),
              await run(folder, ["merge-base", "--is-ancestor", point.head, head]).status == 0 else {
            throw DarvisError.unsupported(RestorePoint.Copy.branch)
        }
        guard let blocked = await indexBlocks(folder), !blocked else { throw DarvisError.unsupported(RestorePoint.Copy.gitBusy) }
        guard let path = await value(folder, ["rev-parse", "--git-path", "index"]) else { throw DarvisError.unsupported(RestorePoint.Copy.failed) }
        let indexFile = path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
        guard !FileManager.default.fileExists(atPath: indexFile.path + ".lock") else { throw DarvisError.unsupported(RestorePoint.Copy.gitBusy) }
        return Checked(head: head, indexFile: indexFile, indexHash: hash(indexFile), startTree: startTree, startIndexTree: startIndexTree,
                       objects: objects, projectObjects: gitDir.appendingPathComponent("objects", isDirectory: true))
    }

    static func prepare(_ folder: URL, now: Snapshot, checked: Checked, index: URL) async throws {
        guard await value(folder, ["read-tree", now.tree], index: index, objects: checked.objects) != nil else { throw DarvisError.unsupported(RestorePoint.Copy.failed) }
        _ = await run(folder, ["update-index", "-q", "--refresh"], index: index)
        guard await run(folder, ["diff-files", "--quiet"], index: index).status == 0,
              let others = await fields(folder, ["ls-files", "-z", "--others", "--exclude-standard"], index: index), others.isEmpty else {
            throw DarvisError.unsupported(RestorePoint.Copy.changing)
        }
        guard let changes = await fields(folder, ["diff-tree", "-r", "-z", "--no-renames", "--name-status", now.tree, checked.startTree],
                                         objects: checked.objects),
              let present = await fields(folder, ["ls-tree", "-r", "-z", "--name-only", now.tree], objects: checked.objects) else {
            throw DarvisError.unsupported(RestorePoint.Copy.failed)
        }
        guard !(changes + present).contains(where: { $0.contains("\u{FFFD}") }) else { throw DarvisError.unsupported(RestorePoint.Copy.unreadable) }
        let tracked = Set(present)
        var added: [String] = [], rest = changes[...]
        while let status = rest.popFirst(), let path = rest.popFirst() { if status == "A" { added.append(path) } }
        for path in added where inTheWay(folder, path: path, tracked: tracked) {
            throw DarvisError.unsupported(RestorePoint.Copy.ignoredInWay)
        }
    }

    static func entry(_ directory: URL, _ name: String) -> String? {
        var info = stat()
        guard lstat(directory.appendingPathComponent(name).path, &info) == 0 else { return nil }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path), !names.contains(name) else { return name }
        return names.first { $0.compare(name, options: [.caseInsensitive]) == .orderedSame } ?? name
    }

    static func inTheWay(_ folder: URL, path: String, tracked: Set<String>) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        var current = folder, onDisk: [String] = [], info = stat()
        for (depth, part) in parts.enumerated() {
            guard let name = entry(current, part) else { return false }
            current = current.appendingPathComponent(name)
            onDisk.append(name)
            guard lstat(current.path, &info) == 0 else { return false }
            let relative = onDisk.joined(separator: "/")
            if depth < parts.count - 1 {
                if (info.st_mode & S_IFMT) != S_IFDIR { return !tracked.contains(relative) }
                continue
            }
            if tracked.contains(relative) { return false }
            guard (info.st_mode & S_IFMT) == S_IFDIR else { return true }
            guard let walker = FileManager.default.enumerator(atPath: current.path) else { return true }
            for case let inner as String in walker {
                var inside = stat()
                guard lstat(current.appendingPathComponent(inner).path, &inside) == 0 else { return true }
                if (inside.st_mode & S_IFMT) != S_IFDIR && !tracked.contains(relative + "/" + inner) { return true }
            }
        }
        return false
    }

    static func lockIndex(_ checked: Checked) throws -> URL {
        let lock = URL(fileURLWithPath: checked.indexFile.path + ".lock")
        let descriptor = open(lock.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
        guard descriptor >= 0 else { throw DarvisError.unsupported(RestorePoint.Copy.gitBusy) }
        close(descriptor)
        guard hash(checked.indexFile) == checked.indexHash else {
            unlink(lock.path)
            throw DarvisError.unsupported(RestorePoint.Copy.changing)
        }
        return lock
    }

    static func apply(_ point: RestorePoint, checked: Checked, now: Snapshot, index: URL, lock: URL) async throws {
        defer { unlink(lock.path) }
        let folder = URL(fileURLWithPath: point.directory, isDirectory: true)
        let final = index.deletingLastPathComponent().appendingPathComponent("final-index")
        guard await value(folder, ["read-tree", checked.startIndexTree], index: final, objects: checked.objects) != nil,
              await pack(folder, [checked.startIndexTree], base: point.head, into: checked.projectObjects, objects: checked.objects),
              await value(folder, ["update-ref", "-m", "Darvis undo", point.branch, point.head, checked.head]) != nil,
              await value(folder, ["read-tree", "-m", "-u", now.tree, checked.startTree], index: index, objects: checked.objects) != nil
        else { throw DarvisError.unsupported(RestorePoint.Copy.failed) }
        _ = await run(folder, ["update-index", "-q", "--refresh"], index: final, objects: checked.objects)
        do {
            try Data(contentsOf: final).write(to: lock)
        } catch { throw DarvisError.unsupported(RestorePoint.Copy.failed) }
        guard rename(lock.path, checked.indexFile.path) == 0 else { throw DarvisError.unsupported(RestorePoint.Copy.failed) } // pattern-ok:
    }
}

final class RestoreGate: @unchecked Sendable {
    static let shared = RestoreGate()
    private let lock = NSLock()
    private var folders: Set<String> = []
    func enter(_ folder: String) -> Bool { lock.withLock { folders.insert(folder).inserted } }
    func leave(_ folder: String) { _ = lock.withLock { folders.remove(folder) } }
    func holds(_ folder: String) -> Bool { lock.withLock { folders.contains(folder) } }
}

extension HostClient {
    func takeRestorePoint(_ record: TaskRecord, directory: URL) async throws {
        guard let point = try await RestorePoints.take(directory) else { return }
        do {
            guard try await store.setRestorePoint(record.id, generation: record.generation, point: point) else {
                throw DarvisError.unsupported(RestorePoint.Copy.takeFailed)
            }
        } catch { throw DarvisError.unsupported(RestorePoint.Copy.takeFailed) }
    }

    package func refuseWhileRestoring(_ directory: URL) throws {
        if RestoreGate.shared.holds(AgentWorkspace.normalized(directory.path)) { throw DarvisError.unsupported(RestorePoint.Copy.busy) }
    }

    public func undoRun(_ id: UUID) async throws -> TaskRecord {
        guard let record = await store.get(id) else { throw DarvisError.missingTask }
        guard record.kind.isCodingAgent, let point = record.restorePoint else { throw DarvisError.unsupported(RestorePoint.Copy.none) }
        guard point.undo == nil else { throw DarvisError.unsupported(RestorePoint.Copy.already) }
        guard record.status.isTerminal, record.status != .unknown, running[id] == nil else { throw DarvisError.unsupported(RestorePoint.Copy.notEnded) }
        let directory = AgentWorkspace.normalized(point.directory)
        guard directory == point.directory, record.projectPath.map(AgentWorkspace.normalized) == directory else {
            throw DarvisError.unsupported(RestorePoint.Copy.otherRepository)
        }
        guard allowedProjectPaths().contains(directory) else { throw DarvisError.unsupported("허용 안 된 프로젝트 · Mac에서 폴더 먼저 고르기") }
        guard RestoreGate.shared.enter(directory) else { throw DarvisError.unsupported(RestorePoint.Copy.busy) }
        defer { RestoreGate.shared.leave(directory) }
        guard await !restoreFolderBusy(directory, except: id) else { throw DarvisError.unsupported(RestorePoint.Copy.busy) }
        let checked = try await RestorePoints.check(point)
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        let now: RestorePoints.Snapshot
        switch await RestorePoints.snapshot(folder) {
        case .success(let snapshot): now = snapshot
        case .failure(.ineligible): throw DarvisError.unsupported(RestorePoint.Copy.gitBusy)
        case .failure(.failed): throw DarvisError.unsupported(RestorePoint.Copy.failed)
        }
        guard now.head == checked.head, now.branch == point.branch else { throw DarvisError.unsupported(RestorePoint.Copy.changing) }
        let scratch = try RestorePoints.scratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let index = scratch.appendingPathComponent("index")
        try await RestorePoints.prepare(folder, now: now, checked: checked, index: index)
        let lock = try RestorePoints.lockIndex(checked)
        let second = UUID().uuidString.lowercased()
        let started = RestoreUndo(state: .started, id: second, commit: now.commit)
        do {
            guard await RestorePoints.pin(folder, now, id: second, base: point.head) else { throw DarvisError.unsupported(RestorePoint.Copy.failed) }
            guard try await store.markRestoreUndo(id, expected: nil, undo: started) != nil else { throw DarvisError.unsupported(RestorePoint.Copy.already) }
        } catch {
            unlink(lock.path)
            throw error
        }
        notifyChanged()
        try await RestorePoints.apply(point, checked: checked, now: now, index: index, lock: lock)
        var done = started
        done.state = .done
        done.at = Date()
        guard let stored = try await store.markRestoreUndo(id, expected: .started, undo: done) else { throw DarvisError.missingTask }
        notifyChanged()
        return stored
    }

    func restoreFolderBusy(_ directory: String, except id: UUID) async -> Bool {
        let live = Set(running.filter { $0.value.claude != nil || $0.value.codex != nil }.map(\.key))
        return await store.all().contains { task in
            guard task.kind.isCodingAgent else { return false }
            let folders = [task.projectPath, task.externalAgentSession?.directory].compactMap { $0 }.map(AgentWorkspace.normalized)
            guard folders.contains(directory) else { return false }
            if task.id != id, !task.status.isTerminal || task.status == .unknown { return true }
            if live.contains(task.id) { return true }
            return task.threadID.map { TerminalHandoff.isHeld(logDirectory, session: $0) } ?? false
        }
    }
}
