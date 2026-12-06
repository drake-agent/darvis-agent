import Foundation
import CryptoKit
import DarvisCore

public enum AgentWorkspace {
    static let folderName = ".worktrees"
    static let timeout: TimeInterval = 60

    static func tag(_ root: UUID) -> String { String(root.uuidString.lowercased().prefix(8)) }

    public static func folder(project: URL, root: UUID) -> URL {
        project.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent("darvis-\(tag(root))", isDirectory: true)
    }

    public static func branch(root: UUID) -> String { "darvis/\(tag(root))" }

    public static func exists(_ folder: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }

    public static func create(project: URL, root: UUID) async -> URL? {
        let target = folder(project: project, root: root)
        if exists(target) { return target }
        return await turns.run(project.resolvingSymlinksInPath().standardizedFileURL.path) { await make(project: project, root: root) }
    }

    private static let turns = WorktreeTurns()

    private static func make(project: URL, root: UUID) async -> URL? {
        let target = folder(project: project, root: root)
        if exists(target) { return target }
        guard let top = await git(project, ["rev-parse", "--show-toplevel"]),
              URL(fileURLWithPath: top).resolvingSymlinksInPath().standardizedFileURL.path
                == project.resolvingSymlinksInPath().standardizedFileURL.path,
              await git(project, ["rev-parse", "--verify", "HEAD"]) != nil else { return nil }
        guard await exclude(project), await git(project, ["-c", "core.hooksPath=/dev/null", "worktree", "add", "-b", branch(root: root), target.path, "HEAD"]) != nil,
              exists(target) else { return nil }
        return target
    }

    static func exclude(_ project: URL) async -> Bool {
        guard let path = await git(project, ["rev-parse", "--git-path", "info/exclude"]) else { return false }
        let file = path.hasPrefix("/") ? URL(fileURLWithPath: path) : project.appendingPathComponent(path)
        let line = "/\(folderName)/"
        var current = Data()
        if FileManager.default.fileExists(atPath: file.path) {
            guard let data = try? Data(contentsOf: file) else { return false }
            current = data
        }
        let lines = current.split(separator: UInt8(ascii: "\n")).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespaces) }
        guard !lines.contains(line) else { return true }
        var text = current
        if !current.isEmpty && current.last != UInt8(ascii: "\n") { text.append(UInt8(ascii: "\n")) }
        text.append(Data((line + "\n").utf8))
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, options: .atomic)
            return true
        } catch { return false }
    }

    static func git(_ project: URL, _ arguments: [String]) async -> String? {
        let command = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", project.path] + arguments,
                                           environment: GitHubCLI.commandEnvironment(), input: Data())
        let result = await ChildProcess.executeLocal(command, timeout: timeout)
        return result.status == 0 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    public static func branchExists(project: URL, root: UUID) async -> Bool {
        await git(project, ["rev-parse", "--verify", "--quiet", "refs/heads/\(branch(root: root))"]) != nil
    }

    static func normalized(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }

    static func gitRaw(_ folder: URL, _ arguments: [String]) async -> String? {
        var command = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                           arguments: ["-C", folder.path, "-c", "core.quotepath=off"] + arguments,
                                           environment: GitHubCLI.commandEnvironment(), input: Data())
        command.discardsStderr = true
        let result = await ChildProcess.executeLocal(command, timeout: timeout)
        return result.status == 0 ? result.output : nil
    }

    static func statusPaths(_ porcelain: String) -> [String] {
        var paths: [String] = [], entries = porcelain.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        while let entry = entries.popFirst() {
            guard entry.count > 3 else { continue }
            let code = entry.prefix(2)
            paths.append(String(entry.dropFirst(3)))
            if code.contains("R") || code.contains("C"), let source = entries.popFirst() { paths.append(source) }
        }
        return paths
    }

    public static func startState(_ folder: URL, worktree: Bool) async -> BuildStart? {
        guard let head = await git(folder, ["rev-parse", "--verify", "HEAD"]), !head.isEmpty,
              let status = await gitRaw(folder, ["status", "--porcelain=v1", "-z", "--untracked-files=all"]) else { return nil }
        let dirty = Array(Set(statusPaths(status))).sorted()
        guard let top = await git(folder, ["rev-parse", "--show-toplevel"]) else { return nil }
        let topURL = URL(fileURLWithPath: top, isDirectory: true)
        let absent = dirty.filter { !FileManager.default.fileExists(atPath: topURL.appendingPathComponent($0).path) }
        guard let tracked = await gitRaw(topURL, ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "-U0", "HEAD", "--", ":/"]),
              let untracked = await gitRaw(topURL, ["ls-files", "--others", "--exclude-standard", "--full-name", "-z", "--", ":/"]) else { return nil }
        var lines = CrossReview.addedLines(tracked)
        for path in untracked.split(separator: "\0").map(String.init) {
            let file = topURL.appendingPathComponent(path)
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes?[.type] as? FileAttributeType == .typeRegular, ((attributes?[.size] as? NSNumber)?.intValue ?? .max) <= 200_000,
                  let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            lines += text.components(separatedBy: "\n")
        }
        let keys = Array(Set(lines.compactMap(CrossReview.lineKey))).sorted().prefix(CrossReview.editLineLimit)
        return BuildStart(directory: normalized(folder.path), head: head, dirty: dirty, worktree: worktree, absent: absent.isEmpty ? nil : absent,
                          editLines: keys.isEmpty ? nil : Array(keys))
    }

    public static func changes(_ folder: URL, base: String, excluding: [String], absentAtStart: [String] = [], withDiff: Bool = true)
        async -> (diff: String, paths: [String], skipped: [String], gone: [String], added: Int, removed: Int, moved: Bool, unread: Int, contentDigest: String?)? {
        guard let top = await git(folder, ["rev-parse", "--show-toplevel"]) else { return nil }
        let topURL = URL(fileURLWithPath: top, isDirectory: true)
        guard let names = await gitRaw(topURL, ["diff", "--name-status", "-z", "-M", base, "--", ":/"]),
              let now = await gitRaw(topURL, ["status", "--porcelain=v1", "-z", "--untracked-files=all"]) else { return nil }
        var excludedSet = Set(excluding), changed = Set(statusPaths(now)), fields = names.split(separator: "\0").map(String.init)[...]
        var moved = statusMoves(now), deleted = false, created = false
        while let status = fields.popFirst(), let first = fields.popFirst() {
            changed.insert(first)
            if status.hasPrefix("D") { deleted = true }
            if status.hasPrefix("A") { created = true }
            guard status.hasPrefix("R") || status.hasPrefix("C"), let second = fields.popFirst() else { continue }
            moved = true
            changed.insert(second)
            if excludedSet.contains(first) { excludedSet.insert(second) }
        }
        let excludes = excludedSet.sorted().map { ":(top,exclude,literal)\($0)" }
        let patch = withDiff ? await gitRaw(topURL, ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "-M", base, "--", ":/"] + excludes) : ""
        guard var diff = patch,
              let listed = await gitRaw(topURL, ["diff", "--name-only", "-z", "-M", base, "--", ":/"] + excludes),
              let others = await gitRaw(topURL, ["ls-files", "--others", "--exclude-standard", "--full-name", "-z", "--", ":/"] + excludes),
              let numstat = await gitRaw(topURL, ["diff", "--numstat", "-z", "-M", base, "--", ":/"] + excludes)
        else { return nil }
        let added = others.split(separator: "\0").map(String.init).filter { !excludedSet.contains($0) }
        if deleted && (created || !added.isEmpty) { moved = true }
        var totals = numstatTotals(numstat), unread = numstatBinaries(numstat)
        for path in added {
            if let lines = newFileLineCount(topURL.appendingPathComponent(path)) { totals.added += lines } else { unread += 1 }
        }
        let sortedAdded = added.sorted()
        let paths = listed.split(separator: "\0").map(String.init) + sortedAdded
        var contentDigest: String?
        if withDiff {
            var hasher = SHA256()
            func feed(_ bytes: Data) {
                var len = UInt64(bytes.count).bigEndian
                hasher.update(data: Data(bytes: &len, count: MemoryLayout<UInt64>.size))
                hasher.update(data: bytes)
            }
            var complete = (unread == 0)
            if complete {
                feed(Data("tracked-patch".utf8))
                feed(Data(diff.utf8))
            }
            var diffCut = false
            for (index, path) in sortedAdded.enumerated() {
                let file = topURL.appendingPathComponent(path)
                let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
                let isRegular = attributes?[.type] as? FileAttributeType == .typeRegular
                let fileSize = (attributes?[.size] as? NSNumber)?.intValue ?? .max
                let raw: Data? = (isRegular && fileSize <= 2_000_000) ? (try? Data(contentsOf: file)) : nil
                if complete {
                    if let raw, raw.count <= 2_000_000 {
                        feed(Data("untracked".utf8))
                        feed(Data(path.utf8))
                        feed(raw)
                    } else {
                        complete = false
                    }
                }
                guard !diffCut else { continue }
                guard diff.utf8.count <= CrossReview.diffLimit * 2 else {
                    diff += "\(CrossReview.cutMarker)\(sortedAdded.count - index) more new files are not shown]\n"
                    diffCut = true
                    continue
                }
                guard let raw, raw.count <= 200_000, let text = String(data: raw, encoding: .utf8) else {
                    diff += "diff --git a/\(path) b/\(path)\nnew file \(CrossReview.cutMarker)not text, or too big to show]\n"
                    continue
                }
                var lines = text.components(separatedBy: "\n")
                if lines.last == "" { lines.removeLast() }
                diff += "diff --git a/\(path) b/\(path)\nnew file\n--- /dev/null\n+++ b/\(path)\n@@ -0,0 +1,\(lines.count) @@\n"
                    + lines.map { "+" + $0 }.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
            }
            if complete {
                contentDigest = Data(hasher.finalize()).hex
            }
        }
        let gone = excluding.filter { !absentAtStart.contains($0) && !FileManager.default.fileExists(atPath: topURL.appendingPathComponent($0).path) }
        return (diff, paths, excludedSet.sorted().filter { changed.contains($0) }, gone, totals.added, totals.removed, moved, unread, contentDigest)
    }

    static func statusMoves(_ porcelain: String) -> Bool {
        var entries = porcelain.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        while let entry = entries.popFirst() {
            guard entry.count > 3 else { continue }
            let code = entry.prefix(2)
            if code.contains("R") || code.contains("C") { return true }
        }
        return false
    }

    package static func numstatBinaries(_ output: String) -> Int {
        var count = 0, fields = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        while let field = fields.popFirst() {
            let parts = field.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            if parts[0] == "-" || parts[1] == "-" { count += 1 }
            if parts[2].isEmpty { _ = fields.popFirst(); _ = fields.popFirst() }
        }
        return count
    }

    package static func numstatTotals(_ output: String) -> (added: Int, removed: Int) {
        var added = 0, removed = 0, fields = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        while let field = fields.popFirst() {
            let parts = field.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            added += Int(parts[0]) ?? 0; removed += Int(parts[1]) ?? 0
            if parts[2].isEmpty { _ = fields.popFirst(); _ = fields.popFirst() }
        }
        return (added, removed)
    }

    package static func newFileLines(_ file: URL) -> Int { newFileLineCount(file) ?? 0 }

    package static func newFileLineCount(_ file: URL) -> Int? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular,
              let data = try? Data(contentsOf: file, options: .alwaysMapped) else { return nil }
        guard !data.isEmpty else { return 0 }
        guard !data.prefix(8_000).contains(0) else { return nil }
        let breaks = data.reduce(0) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
        return breaks + (data.last == UInt8(ascii: "\n") ? 0 : 1)
    }
}

extension HostClient {
    package func codingDirectory(_ record: TaskRecord) async throws -> URL {
        if record.traceOf != nil { return try await traceDirectory(record) }
        let base = try agentDirectory(record)
        guard splits(record), let project = record.projectPath else { return base }
        let root = await rootTaskID(record)
        if let own = existingWorkspace(base, root: root) { return own }
        if record.codingVariant != nil, record.parentTaskID == nil {
            guard let folder = await AgentWorkspace.create(project: base, root: root) else {
                throw DarvisError.unsupported("버전 \(record.codingVariant?.letter ?? "") 작업 공간 만들기 실패 · 프로젝트 폴더에서는 안 돌림")
            }
            _ = try? await store.update(record.id, generation: record.generation, status: .running,
                                        progress: "버전 \(record.codingVariant?.letter ?? "") · 브랜치 \(AgentWorkspace.branch(root: root))")
            return folder
        }
        if record.parentTaskID != nil, await AgentWorkspace.branchExists(project: base, root: root) {
            throw DarvisError.unsupported("작업 공간 없음 · 새 작업으로 보내기")
        }
        if record.compare != nil, record.parentTaskID == nil {
            guard let folder = await AgentWorkspace.create(project: base, root: root) else {
                throw DarvisError.unsupported("작업 공간 만들기 실패 · 비교 실행은 따로 작업 공간 필요")
            }
            _ = try? await store.update(record.id, generation: record.generation, status: .running,
                                        progress: "비교 실행이라 따로 작업 공간을 만들었어요 · 브랜치 \(AgentWorkspace.branch(root: root))")
            return folder
        }
        guard record.parentTaskID == nil, await projectFolderBusy(project, base: base, except: record.id),
              let folder = await AgentWorkspace.create(project: base, root: root) else { return base }
        _ = try? await store.update(record.id, generation: record.generation, status: .running,
                                    progress: "다른 작업과 겹치지 않게 따로 작업 공간을 만들었어요 · 브랜치 \(AgentWorkspace.branch(root: root))")
        return folder
    }

    func recordedCodingDirectory(_ record: TaskRecord) async throws -> URL {
        if record.traceOf != nil { return try await traceDirectory(record) }
        let base = try agentDirectory(record)
        guard splits(record) else { return base }
        return existingWorkspace(base, root: await rootTaskID(record)) ?? base
    }

    func terminalDirectory(_ record: TaskRecord) async throws -> URL {
        let base = try agentDirectory(record)
        guard splits(record) else { return base }
        let root = await rootTaskID(record)
        if let own = existingWorkspace(base, root: root) { return own }
        if await AgentWorkspace.branchExists(project: base, root: root) { throw DarvisError.unsupported(TerminalResume.noWorkspace) }
        return base
    }

    private func splits(_ record: TaskRecord) -> Bool {
        record.kind.isCodingAgent && record.externalAgentSession == nil && record.agentConversation != true
            && (record.agentMode ?? .build) == .build
    }

    private func existingWorkspace(_ base: URL, root: UUID) -> URL? {
        let folder = AgentWorkspace.folder(project: base, root: root)
        return AgentWorkspace.exists(folder) ? folder : nil
    }

    private func projectFolderBusy(_ project: String, base: URL, except id: UUID) async -> Bool {
        let path = AgentWorkspace.normalized(project)
        for other in await store.all() where other.id != id && other.kind.isCodingAgent && other.agentConversation != true
            && other.externalAgentSession == nil && !other.status.isTerminal
            && other.projectPath.map(AgentWorkspace.normalized) == path {
            if !splits(other) { return true }
            let otherRoot = await rootTaskID(other)
            if existingWorkspace(base, root: otherRoot) == nil { return true }
        }
        return false
    }

    func rootTaskID(_ record: TaskRecord) async -> UUID {
        var current = record
        for _ in 0..<64 {
            guard let parent = current.parentTaskID, let next = await store.get(parent) else { break }
            current = next
        }
        return current.id
    }
}

private actor WorktreeTurns {
    private var tails: [String: Task<Void, Never>] = [:]

    func run<T: Sendable>(_ key: String, _ body: @escaping @Sendable () async -> T) async -> T {
        let previous = tails[key]
        let turn = Task { _ = await previous?.value; return await body() }
        tails[key] = Task { _ = await turn.value }
        return await turn.value
    }
}
