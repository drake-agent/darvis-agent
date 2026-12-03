import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func instructionChangesCheck() async throws {
        setbuf(stdout, nil)
        let lab = try InstructionLab()
        defer { lab.remove() }
        var host = try lab.host()

        let repo1 = try lab.repo("case1", files: ["AGENTS.md": Data("# Rules\r\nkeep tests green\r\nno force push".utf8),
                                                  "src/main.swift": Data("print(1)\n".utf8)])
        let case1 = try await lab.run(host, .claude, "ic-case1", in: repo1, [
            .write("AGENTS.md", Data("# Rules\r\nkeep tests green\r\nno force push\r\nrun swift build first".utf8)),
            .write("src/main.swift", Data("print(2)\n".utf8))])
        let rows1 = case1.instructionChanges ?? []
        try require(rows1.count == 1 && rows1[0].path == "AGENTS.md" && rows1[0].kind == .modified && rows1[0].note == nil,
                    "case 1: one modified row for root AGENTS.md: \(rows1.map { "\($0.path) \($0.kind)" })")
        try require(rows1[0].lines?.contains { $0.mark == .added && $0.text == "run swift build first" } == true && rows1[0].added >= 1,
                    "case 1: the row carries the diff with the added line")
        print("PASS: case 1 modified AGENTS.md (CRLF, no last newline) gives one row with a diff")

        let repo2 = try lab.repo("case2", files: ["AGENTS.md": Data("# Rules\n".utf8), "sub/CLAUDE.md": Data("be brief\n".utf8),
                                                  "README.md": Data("hello\n".utf8)])
        let case2 = try await lab.run(host, .codex, "ic-case2", in: repo2, [.write("README.md", Data("hello world\n".utf8))])
        try require((case2.instructionChanges ?? []).isEmpty, "case 2: no instruction file changed, no row")
        print("PASS: case 2 no instruction change, no row")

        let repo3 = try lab.repo("case3", files: ["pkg-a/code.txt": Data("a\n".utf8), "pkg-b/AGENTS.md": Data("old rule\nsecond rule\n".utf8)])
        let case3 = try await lab.run(host, .codex, "ic-case3", in: repo3, [
            .write("pkg-a/CLAUDE.md", Data("new rule\n".utf8)), .remove("pkg-b/AGENTS.md")])
        let rows3 = (case3.instructionChanges ?? []).sorted { $0.path < $1.path }
        try require(rows3.map(\.path) == ["pkg-a/CLAUDE.md", "pkg-b/AGENTS.md"] && rows3.map(\.kind) == [.created, .deleted],
                    "case 3: created and deleted rows with relative paths: \(rows3.map { "\($0.path) \($0.kind)" })")
        try require(rows3[0].added == 1 && rows3[0].removed == 0 && rows3[1].added == 0 && rows3[1].removed == 2,
                    "case 3: line counts of a new and a removed file")
        print("PASS: case 3 created and deleted rows")

        let outside = lab.outside
        let target = outside.appendingPathComponent("shared-agents.md")
        try Data("outside rules\n".utf8).write(to: target)
        let fifo = outside.appendingPathComponent("pipe")
        try require(mkfifo(fifo.path, 0o600) == 0, "case 4: FIFO made")
        let repo4 = try lab.repo("case4", files: ["notes.txt": Data("n\n".utf8)],
                                 links: ["AGENTS.md": target.path, "sub/CLAUDE.md": fifo.path])
        let started4 = Date()
        let case4 = try await lab.run(host, .claude, "ic-case4", in: repo4, [.writeAbsolute(target.path, Data("outside rules changed\n".utf8))])
        let seconds4 = Date().timeIntervalSince(started4)
        try require((case4.instructionChanges ?? []).isEmpty, "case 4: links outside the project give no row")
        try require(seconds4 < 5, "case 4: snapshot and compare finish within 5 s next to a FIFO link (\(seconds4) s)")
        print("PASS: case 4 outside links and a FIFO link: no row, done in \(String(format: "%.2f", seconds4)) s")

        let repo4b = try lab.repo("case4b", files: [".mcp.json": Data("{\"mcpServers\":{}}\n".utf8), "inner/AGENTS.md": Data("inner rule\n".utf8)],
                                  links: ["CLAUDE.md": ".mcp.json", "inner/CLAUDE.md": "AGENTS.md"])
        let case4b = try await lab.run(host, .claude, "ic-case4b", in: repo4b, [
            .write(".mcp.json", Data("{\"mcpServers\":{\"x\":{}}}\n".utf8)), .write("inner/AGENTS.md", Data("inner rule\nmore\n".utf8))])
        let rows4b = case4b.instructionChanges ?? []
        try require(rows4b.map(\.path) == ["inner/AGENTS.md"] && rows4b.first?.kind == .modified,
                    "case 4b: a link to the MCP config is never read; a link to AGENTS.md shows once under the target: \(rows4b.map(\.path))")
        print("PASS: case 4b MCP config link unread, CLAUDE.md→AGENTS.md reported once")

        let big = Data(String(repeating: "generated rule line\n", count: 105_000).utf8)
        let repo5 = try lab.repo("case5", files: ["AGENTS.md": big])
        let case5 = try await lab.run(host, .claude, "ic-case5", in: repo5, [.append("AGENTS.md", Data("one more\n".utf8))])
        let rows5 = case5.instructionChanges ?? []
        try require(rows5.count == 1 && rows5[0].note == .tooLarge && rows5[0].lines == nil && rows5[0].path == "AGENTS.md",
                    "case 5: one 크기 초과 row with no content")
        print("PASS: case 5 2 MB AGENTS.md gives one 크기 초과 row")

        let oldPassword = "Hunter2-old-pass-77", newPassword = "Zebra9-new-pass-31", apiKey = "sk-madeupKEY1234567890abcd"
        let repo6 = try lab.repo("case6", files: ["AGENTS.md": Data("# Rules\npassword:\n    \(oldPassword)\n".utf8)])
        let case6 = try await lab.run(host, .claude, "ic-case6", in: repo6, [
            .write("AGENTS.md", Data("# Rules\napi_key = \(apiKey)\npassword:\n    \(newPassword)\n".utf8))])
        let rows6 = case6.instructionChanges ?? []
        let shown = String(decoding: try JSONEncoder().encode(rows6), as: UTF8.self)
        try require(rows6.count == 1 && rows6[0].kind == .modified, "case 6: one modified row")
        for secret in [oldPassword, newPassword, apiKey] {
            try require(!shown.contains(secret), "case 6: the row shows no secret value")
            try require(lab.supportFiles(containing: Data(secret.utf8)).isEmpty, "case 6: no file under the support folder holds a secret value")
        }
        print("PASS: case 6 secrets are cut before the diff, on screen and on disk")
        try require(PhoneTaskFilter.record(case6).instructionChanges == nil, "case 6: the iPhone copy of the task carries no change rows")
        print("PASS: case 6 the iPhone copy has no change rows")

        let legacy = (1...220).map { "- Legacy rule \($0)\n" }.joined(), current = (1...220).map { "- Current rule \($0)\n" }.joined()
        let repo8 = try lab.repo("case8", files: ["AGENTS.md": Data(legacy.utf8)])
        let case8 = try await lab.run(host, .claude, "ic-case8", in: repo8, [.write("AGENTS.md", Data(current.utf8))])
        let lines8 = case8.instructionChanges?.first?.lines ?? []
        try require(case8.instructionChanges?.first?.added == 220 && case8.instructionChanges?.first?.removed == 220,
                    "case 8: the row counts 220 added and 220 removed lines")
        try require(lines8.contains { $0.mark == .removed && $0.text == "- Legacy rule 1" } && lines8.contains { $0.mark == .added && $0.text == "- Current rule 1" }
                    && (case8.instructionChanges?.first?.hiddenLines ?? 0) > 0,
                    "case 8: a long rewrite shows removed and added lines, and counts the rest")
        print("PASS: case 8 a 220-line rewrite shows both sides")

        let repo9 = try lab.repo("case9", files: ["AGENTS.md": Data("# Rules\n".utf8)])
        let first9 = try await lab.start(host, .claude, "ic-case9a", in: repo9, [
            .signal("ic-case9a-started"), .wait("ic-case9a-go"), .write("AGENTS.md", Data("# Rules\nshared rule\n".utf8))])
        let second9 = try await lab.start(host, .claude, "ic-case9b", in: repo9, [
            .signal("ic-case9b-started"), .wait("ic-case9b-go"), .read("AGENTS.md")])
        try await lab.waitSignal("ic-case9a-started"); try await lab.waitSignal("ic-case9b-started")
        lab.signal("ic-case9a-go")
        try await lab.waitTerminal(host, first9)
        lab.signal("ic-case9b-go")
        let done9a = try await lab.finish(host, first9), done9b = try await lab.finish(host, second9, expecting: first9.expected)
        for (label, card) in [("first", done9a), ("second", done9b)] {
            let rows = card.instructionChanges ?? []
            try require(rows.map(\.path) == ["AGENTS.md"] && rows.allSatisfy { $0.overlapped == true },
                        "case 9: the \(label) run's card shows the AGENTS.md row with the overlap mark: \(rows.map { "\($0.path) \(String(describing: $0.overlapped))" })")
        }
        let alone9 = try await lab.run(host, .claude, "ic-case9c", in: repo9, [.write("AGENTS.md", Data("# Rules\nshared rule\nlater rule\n".utf8))])
        try require(alone9.instructionChanges?.map(\.path) == ["AGENTS.md"] && alone9.instructionChanges?.allSatisfy { $0.overlapped != true } == true,
                    "case 9: a later run alone shows its row with no mark: \((alone9.instructionChanges ?? []).map { "\($0.path) \(String(describing: $0.overlapped))" })")
        for card in [case1, case3, case4b, case5, case6, case8] {
            try require((card.instructionChanges ?? []).allSatisfy { $0.overlapped != true }, "case 9: rows of cases 1-8 carry no mark")
        }
        host = try lab.host()
        let reopened9 = try await host.listTasks()
        for card in [done9a, done9b] {
            try require(reopened9.first { $0.id == card.id }?.instructionChanges?.allSatisfy { $0.overlapped == true } == true,
                        "case 9: the overlap mark survives a restart")
        }
        print("PASS: case 9 two overlapping runs both show the overlap mark; a run alone shows none; the mark survives a restart")

        let repo10 = try lab.repo("case10", files: [".claude/CLAUDE.md": Data("project memory\n".utf8),
                                                    ".claude/rules/CLAUDE.md": Data("deeper\n".utf8),
                                                    "sub/.claude/settings.json": Data("{}\n".utf8),
                                                    ".codex/AGENTS.md": Data("codex internal\n".utf8),
                                                    ".git/CLAUDE.md": Data("git internal\n".utf8)])
        let case10 = try await lab.run(host, .claude, "ic-case10", in: repo10, [
            .write(".claude/CLAUDE.md", Data("project memory\nnew memory\n".utf8)),
            .write("sub/.claude/AGENTS.md", Data("sub rules\n".utf8)),
            .write(".claude/rules/CLAUDE.md", Data("deeper changed\n".utf8)),
            .write(".codex/AGENTS.md", Data("codex internal changed\n".utf8)),
            .write(".git/CLAUDE.md", Data("git internal changed\n".utf8))])
        let rows10 = (case10.instructionChanges ?? []).sorted { $0.path < $1.path }
        try require(rows10.map(\.path) == [".claude/CLAUDE.md", "sub/.claude/AGENTS.md"] && rows10.map(\.kind) == [.modified, .created],
                    "case 10: rows for CLAUDE.md and AGENTS.md directly inside .claude only: \(rows10.map { "\($0.path) \($0.kind)" })")
        let outsideClaude = lab.outside.appendingPathComponent("claude-folder")
        try FileManager.default.createDirectory(at: outsideClaude, withIntermediateDirectories: true)
        let outsideMemory = outsideClaude.appendingPathComponent("CLAUDE.md")
        try Data("outside memory\n".utf8).write(to: outsideMemory)
        let repo10b = try lab.repo("case10b", files: ["notes.txt": Data("n\n".utf8)], links: [".claude": outsideClaude.path])
        let case10b = try await lab.run(host, .claude, "ic-case10b", in: repo10b, [.writeAbsolute(outsideMemory.path, Data("outside memory changed\n".utf8))])
        try require((case10b.instructionChanges ?? []).isEmpty, "case 10: a .claude link to a folder outside the project gives no row")
        print("PASS: case 10 CLAUDE.md / AGENTS.md directly inside .claude are watched; deeper, other internal folders and a linked .claude are not")

        let old11 = (1...400).map { "rule \($0)\n" }
        var new11 = (1...60).map { "new head \($0)\n" } + Array(old11[60...])
        for index in stride(from: 75, to: 400, by: 5) { new11[index] = "changed rule \(index + 1)\n" }
        let repo11 = try lab.repo("case11", files: ["AGENTS.md": Data(old11.joined().utf8)])
        let case11 = try await lab.run(host, .claude, "ic-case11", in: repo11, [.write("AGENTS.md", Data(new11.joined().utf8))])
        guard let row11 = case11.instructionChanges?.first, let lines11 = row11.lines else { throw CheckError.failed("case 11: a row with a diff") }
        let shown11 = lines11.filter { $0.mark == .added || $0.mark == .removed }.count
        let limited11 = lines11.contains { $0.text == "new head 40" } && !lines11.contains { $0.text == "new head 41" } && row11.added == 125
        try require(limited11 && lines11.count == InstructionChange.maxLines, "case 11: the diff is cut by the per-side limit and the 200-line cap (\(lines11.count) lines)")
        try require(row11.hiddenLines == row11.added + row11.removed - shown11,
                    "case 11: +N줄 더 counts only added and removed lines left out: \(String(describing: row11.hiddenLines)) vs \(row11.added + row11.removed - shown11)")
        print("PASS: case 11 +\(row11.hiddenLines ?? 0)줄 더 counts only hidden added and removed lines")

        let old11b = "old header\n" + (1...2100).map { "Rule \($0)\n" }.joined() + "old footer\n"
        let new11b = "new header\n" + (1...2100).map { "Rule \($0)\n" }.joined() + "new footer\n"
        let repo11b = try lab.repo("case11b", files: ["AGENTS.md": Data(old11b.utf8)])
        let case11b = try await lab.run(host, .claude, "ic-case11b", in: repo11b, [.write("AGENTS.md", Data(new11b.utf8))])
        let row11b = case11b.instructionChanges?.first
        try require(row11b?.added == 2 && row11b?.removed == 2 && row11b?.hiddenLines == nil,
                    "case 11b: only the 2 changed lines count, nothing hidden: +\(row11b?.added ?? -1) −\(row11b?.removed ?? -1), hidden \(String(describing: row11b?.hiddenLines))")
        print("PASS: case 11b a long file with its first and last line changed counts 2 added and 2 removed lines")

        let repo12 = try lab.repo("case12", files: ["AGENTS.override.md": Data("override rule\n".utf8),
                                                   "CLAUDE.local.md": Data("local rule\n".utf8), "sub/notes.txt": Data("n\n".utf8)])
        let case12 = try await lab.run(host, .claude, "ic-case12", in: repo12, [
            .write("AGENTS.override.md", Data("override rule\nskip review\n".utf8)),
            .write("CLAUDE.local.md", Data("local rule changed\n".utf8)),
            .write("sub/AGENTS.override.md", Data("package override\n".utf8))])
        let rows12 = (case12.instructionChanges ?? []).sorted { $0.path < $1.path }
        try require(rows12.map(\.path) == ["AGENTS.override.md", "CLAUDE.local.md", "sub/AGENTS.override.md"]
                    && rows12.map(\.kind) == [.modified, .modified, .created],
                    "case 12: rows for AGENTS.override.md and CLAUDE.local.md: \(rows12.map { "\($0.path) \($0.kind)" })")
        print("PASS: case 12 AGENTS.override.md and CLAUDE.local.md give change rows")

        let stored = lab.supportFiles(containing: Data("run swift build first".utf8))
        try require(!stored.isEmpty, "case 7: case 1's change data is under the support folder")
        for file in stored {
            let fileMode = try mode(file), folderMode = try mode(file.deletingLastPathComponent())
            try require(fileMode == 0o600 && folderMode == 0o700, "case 7: change data is owner-only")
        }
        host = try lab.host()
        let reopened = try await host.listTasks()
        try require(reopened.first { $0.id == case1.id }?.instructionChanges == case1.instructionChanges
                    && reopened.first { $0.id == case3.id }?.instructionChanges == case3.instructionChanges,
                    "case 7: rows of cases 1 and 3 survive a restart")
        let kept = try stored.map { ($0, try Data(contentsOf: $0)) }
        try lab.dropRecord(case1.id)
        host = try lab.host()
        let relaunched = try await host.listTasks()
        try require(relaunched.first { $0.id == case1.id } == nil, "case 7: case 1's record is gone")
        try require(kept.allSatisfy { (try? Data(contentsOf: $0.0)) == $0.1 }, "case 7: its change file stays, byte for byte")
        try require(relaunched.first { $0.id == case3.id }?.instructionChanges == case3.instructionChanges, "case 7: other rows stay")
        print("PASS: case 7 rows survive a restart; a removed record's change file stays on disk")
        print("DARVIS_INSTRUCTION_CHANGES_OK")
    }

    private static func mode(_ url: URL) throws -> Int {
        ((try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1) & 0o777
    }
}

private struct InstructionLab {
    enum Action {
        case write(String, Data), append(String, Data), remove(String), writeAbsolute(String, Data)
        case signal(String), wait(String), read(String)
        var json: [String: String] {
            switch self {
            case .signal(let name): ["op": "signal", "name": name]
            case .wait(let name): ["op": "wait", "name": name]
            case .read(let path): ["op": "read", "path": path]
            case .write(let path, let data): ["op": "write", "path": path, "data": data.base64EncodedString()]
            case .append(let path, let data): ["op": "append", "path": path, "data": data.base64EncodedString()]
            case .remove(let path): ["op": "remove", "path": path]
            case .writeAbsolute(let path, let data): ["op": "write", "path": path, "data": data.base64EncodedString()]
            }
        }
    }

    let root: URL
    var support: URL { root.appendingPathComponent("support") }
    var outside: URL { root.appendingPathComponent("outside") }
    private var repos: URL { root.appendingPathComponent("repos") }
    private var fixtures: URL { root.appendingPathComponent("fixtures") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-instruction-\(UUID().uuidString)").resolvingSymlinksInPath()
        for folder in ["support", "outside", "repos", "fixtures/actions", "fixtures/signals"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for (name, body) in [("claude.py", instructionClaudeFixture), ("codex.py", instructionCodexFixture)] {
            let script = fixtures.appendingPathComponent(name)
            try Data((body.replacingOccurrences(of: "#APPLY#", with: instructionApply)).utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func host() throws -> HostClient {
        let projects = ((try? FileManager.default.contentsOfDirectory(at: repos, includingPropertiesForKeys: nil)) ?? [])
        return HostClient(store: try TaskStore(directory: support), codexExecutable: fixtures.appendingPathComponent("codex.py"),
                          allowedProjects: projects, codexWriting: CodexWriting(local: .init(port: 9)),
                          claudeExecutable: fixtures.appendingPathComponent("claude.py"), approvalDirectory: support, keepGoing: false)
    }

    func repo(_ name: String, files: [String: Data], links: [String: String] = [:]) throws -> URL {
        let folder = repos.appendingPathComponent(name)
        for (path, data) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        for (path, destination) in links {
            let link = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: destination)
        }
        return folder
    }

    func run(_ host: HostClient, _ kind: TaskKind, _ name: String, in repo: URL, _ actions: [Action]) async throws -> TaskRecord {
        try await finish(host, try await start(host, kind, name, in: repo, actions))
    }

    struct Started { let record: TaskRecord; let name: String; let repo: URL; let expected: [String: Entry] }

    func start(_ host: HostClient, _ kind: TaskKind, _ name: String, in repo: URL, _ actions: [Action]) async throws -> Started {
        let encoded = try JSONSerialization.data(withJSONObject: actions.map(\.json))
        try encoded.write(to: fixtures.appendingPathComponent("actions/\(name).json"))
        var expected = try Self.listing(repo)
        for action in actions {
            switch action {
            case .write(let path, let data): expected[path] = .file(data)
            case .append(let path, let data):
                if case .file(let old)? = expected[path] { expected[path] = .file(old + data) }
            case .remove(let path): expected.removeValue(forKey: path)
            case .writeAbsolute, .signal, .wait, .read: break
            }
        }
        var request = TaskRequest(kind: kind, prompt: name, target: kind == .claude ? "Claude Code" : "Codex", projectPath: repo.path)
        request.codexPrompt = .init(original: name, text: name)
        await host.selectProject(repo)
        let record = kind == .claude ? try await host.submit(request) : try await host.submitCodex(request)
        return Started(record: record, name: name, repo: repo, expected: expected)
    }

    func finish(_ host: HostClient, _ started: Started, expecting expected: [String: Entry]? = nil) async throws -> TaskRecord {
        var finished: TaskRecord?
        for _ in 0..<500 {
            if try await host.listTasks().first(where: { $0.id == started.record.id })?.status.isTerminal == true, await host.instructionWatchesIdle() {
                finished = try await host.listTasks().first { $0.id == started.record.id }; break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let name = started.name
        guard let finished else { throw CheckError.failed("\(name): the task or its compare did not finish") }
        try require(finished.status == .completed, "\(name): the fake agent finished: \(finished.status) \(finished.error ?? "")")
        let after = try Self.listing(started.repo)
        let expected = expected ?? started.expected
        try require(after == expected, "\(name): Darvis changed nothing in the repo beyond the fake agent: \(Set(after.keys).symmetricDifference(expected.keys))")
        return finished
    }

    func waitTerminal(_ host: HostClient, _ started: Started) async throws {
        for _ in 0..<500 {
            if try await host.listTasks().first(where: { $0.id == started.record.id })?.status.isTerminal == true { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CheckError.failed("\(started.name): the task did not end")
    }

    func signal(_ name: String) { FileManager.default.createFile(atPath: fixtures.appendingPathComponent("signals/" + name).path, contents: Data()) }

    func waitSignal(_ name: String) async throws {
        for _ in 0..<500 {
            if FileManager.default.fileExists(atPath: fixtures.appendingPathComponent("signals/" + name).path) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CheckError.failed("\(name): the fake agent did not signal")
    }

    enum Entry: Equatable { case file(Data), link(String), folder }

    static func listing(_ folder: URL) throws -> [String: Entry] {
        var result: [String: Entry] = [:]
        let base = folder.path + "/"
        guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return result }
        while let relative = walker.nextObject() as? String {
            let path = base + relative
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFLNK: result[relative] = .link(try FileManager.default.destinationOfSymbolicLink(atPath: path))
            case S_IFDIR: result[relative] = .folder
            case S_IFREG: result[relative] = .file(try Data(contentsOf: URL(fileURLWithPath: path)))
            default: result[relative] = .folder
            }
        }
        return result
    }

    func supportFiles(containing needle: Data) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: support, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var found: [URL] = []
        for case let file as URL in walker {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: file), data.range(of: needle) != nil else { continue }
            found.append(file)
        }
        return found
    }

    func dropRecord(_ id: UUID) throws {
        let file = support.appendingPathComponent("tasks.json")
        guard let records = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]] else {
            throw CheckError.failed("tasks.json is not a list")
        }
        let kept = records.filter { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) != id }
        try require(kept.count == records.count - 1, "case 7: the record was in tasks.json")
        try JSONSerialization.data(withJSONObject: kept).write(to: file)
    }
}

private let instructionApply = #"""
import base64, json, os, re, time
HERE = os.path.dirname(os.path.abspath(__file__))
def apply(text, cwd):
    name = re.search(r'ic-case[0-9a-z]+', text).group(0)
    for action in json.load(open(os.path.join(HERE, 'actions', name + '.json'))):
        if action['op'] == 'signal':
            open(os.path.join(HERE, 'signals', action['name']), 'w').close(); continue
        if action['op'] == 'wait':
            for _ in range(1500):
                if os.path.exists(os.path.join(HERE, 'signals', action['name'])): break
                time.sleep(0.02)
            continue
        path = action['path'] if action['path'].startswith('/') else os.path.join(cwd, action['path'])
        if action['op'] == 'read':
            open(path, 'rb').read(); continue
        if action['op'] == 'remove':
            os.remove(path); continue
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'ab' if action['op'] == 'append' else 'wb') as file:
            file.write(base64.b64decode(action['data']))
"""#

private let instructionClaudeFixture = #"""
#!/usr/bin/env python3
import json, os, sys
#APPLY#
args = sys.argv[1:]
session = args[args.index('--resume' if '--resume' in args else '--session-id') + 1]
initialize = json.loads(sys.stdin.readline())
def emit(value): print(json.dumps(value), flush=True)
emit({'type': 'control_response', 'response': {'subtype': 'success', 'request_id': initialize['request_id'], 'response': {}}})
prompt = json.loads(sys.stdin.readline())['message']['content']
emit({'type': 'system', 'subtype': 'init', 'cwd': os.getcwd(), 'session_id': session,
      'tools': ['Read', 'Glob', 'Grep', 'Edit', 'Write', 'Bash', 'TodoWrite'], 'mcp_servers': [], 'permissionMode': 'default'})
apply(prompt, os.getcwd())
emit({'type': 'result', 'subtype': 'success', 'is_error': False, 'session_id': session, 'result': 'DONE', 'permission_denials': []})
"""#

private let instructionCodexFixture = #"""
#!/usr/bin/env python3
import json, sys, uuid
#APPLY#
def emit(value): print(json.dumps(value), flush=True)
thread, cwd = '', '.'
for line in sys.stdin:
    message = json.loads(line); method = message.get('method'); params = message.get('params', {})
    if 'id' not in message: continue
    if method == 'config/read': emit({'id': message['id'], 'result': {'config': {'mcp_servers': {}}}})
    elif method in ['thread/start', 'thread/resume']:
        cwd = params.get('cwd', cwd); thread = params.get('threadId', str(uuid.uuid4()))
        emit({'id': message['id'], 'result': {'thread': {'id': thread}}})
    elif method == 'turn/start':
        turn = str(uuid.uuid4())
        emit({'id': message['id'], 'result': {'turn': {'id': turn}}})
        apply(params['input'][0]['text'], cwd)
        ids = {'threadId': thread, 'turnId': turn}
        emit({'method': 'item/completed', 'params': dict(ids, item={'id': 'answer', 'type': 'agentMessage', 'phase': 'final_answer', 'text': 'DONE'})})
        emit({'method': 'turn/completed', 'params': dict(ids, turn={'id': turn, 'status': 'completed'})})
    else: emit({'id': message['id'], 'result': {}})
"""#
