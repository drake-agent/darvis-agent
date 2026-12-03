import Foundation
import Darwin
import DarvisCore

public enum AgentExecutables {
    public enum Agent: String, Sendable { case codex, claude }

    public static func candidates(_ agent: Agent, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                  searchPath: [String] = []) -> [URL] {
        var fixed: [URL]
        switch agent {
        case .codex:
            fixed = [URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"),
                     home.appendingPathComponent("Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"),
                     home.appendingPathComponent(".local/bin/codex"),
                     URL(fileURLWithPath: "/opt/homebrew/bin/codex"), URL(fileURLWithPath: "/usr/local/bin/codex")]
        case .claude:
            fixed = [home.appendingPathComponent(".local/bin/claude"), home.appendingPathComponent(".claude/local/claude"),
                     URL(fileURLWithPath: "/opt/homebrew/bin/claude"), URL(fileURLWithPath: "/usr/local/bin/claude")]
        }
        let fromPath = (searchPath.filter { $0.hasPrefix("/") } + nodeBinFolders(home: home))
            .map { URL(fileURLWithPath: $0).appendingPathComponent(agent.rawValue) }
        var seen = Set<String>()
        return (fixed + fromPath).filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    public static func direct(_ executable: URL) -> URL {
        let resolved = executable.resolvingSymlinksInPath()
        guard resolved.path.hasSuffix("/codex-cli/bin/codex") else { return resolved }
        let native = resolved.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CodexCLI.app/Contents/MacOS/codex").standardizedFileURL
        return FileManager.default.isExecutableFile(atPath: native.path) ? native : resolved
    }

    public static func installed(_ name: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> URL? {
        [home + "/.local/bin/" + name, "/opt/homebrew/bin/" + name, "/usr/local/bin/" + name]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    public static func locate(_ agent: Agent, home: URL = FileManager.default.homeDirectoryForCurrentUser, searchPath: [String] = [],
                              isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        candidates(agent, home: home, searchPath: searchPath).first { isExecutable($0.path) }
    }

    public static func nodeBinFolders(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                      list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }) -> [String] {
        let nvm = home.appendingPathComponent(".nvm/versions/node").path
        let fnmRoots = [home.appendingPathComponent(".local/share/fnm/node-versions").path,
                        home.appendingPathComponent("Library/Application Support/fnm/node-versions").path,
                        home.appendingPathComponent(".fnm/node-versions").path]
        var folders = list(nvm).sorted(by: >).map { nvm + "/" + $0 + "/bin" }
        for root in fnmRoots { folders += list(root).sorted(by: >).map { root + "/" + $0 + "/installation/bin" } }
        folders += [home.appendingPathComponent(".volta/bin").path, home.appendingPathComponent(".bun/bin").path,
                    home.appendingPathComponent(".npm-global/bin").path]
        return folders
    }

    public static func parseMarkedPath(_ output: String, begin: String, end: String) -> [String] {
        guard let start = output.range(of: begin), let stop = output.range(of: end, range: start.upperBound..<output.endIndex) else { return [] }
        return output[start.upperBound..<stop.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    }

    public static func loginShellPath(timeout: TimeInterval = 3) async -> [String] {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
        let token = UUID().uuidString
        let begin = "__DARVIS_PATH_BEGIN_\(token)__", end = "__DARVIS_PATH_END_\(token)__"
        let output = await boundedRun(shell: shell, arguments: ["-l", "-i", "-c", "printf '%s%s%s\\n' '\(begin)' \"$PATH\" '\(end)'"],
                                      timeout: timeout)
        return parseMarkedPath(output, begin: begin, end: end)
    }

    public static func boundedRun(shell: String, arguments: [String], timeout: TimeInterval) async -> String {
        final class Collected: @unchecked Sendable {
            let lock = NSLock(); var data = Data(); var stopped = false
            func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
            var isStopped: Bool { lock.withLock { stopped } }
        }
        guard let child = try? ProcessGroup.spawn(executable: URL(fileURLWithPath: shell), arguments: arguments,
                                                  environment: ProcessInfo.processInfo.environment,
                                                  directory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                                                  failure: "login shell") else { return "" }
        close(child.stdin)
        let collected = Collected(), readers = DispatchGroup()
        for (descriptor, keep) in [(child.stdout, true), (child.stderr, false)] {
            readers.enter()
            DispatchQueue.global().async {
                let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                while case .data(let chunk) = ChildProcess.readSome(handle, until: .distantFuture, stop: { collected.isStopped }) {
                    if keep { collected.append(chunk) }
                }
                readers.leave()
            }
        }
        if await ProcessGroup.exited(child.pid, within: timeout) { try? await Task.sleep(for: .milliseconds(200)) }
        collected.lock.withLock { collected.stopped = true }
        var children = [pid_t](repeating: 0, count: 256)
        let count = proc_listchildpids(child.pid, &children, Int32(children.count * MemoryLayout<pid_t>.size))
        for job in children.prefix(max(0, Int(count))) where job > 1 { kill(-job, SIGKILL); kill(job, SIGKILL) }
        await ProcessGroup.stop(pid: child.pid, grace: 0.3)
        await OffPool.run { _ = readers.wait(timeout: .now() + 1) }
        return String(decoding: collected.lock.withLock { collected.data }, as: UTF8.self)
    }

    public static func childPath(_ fixed: String = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path
                                     + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", guest: Bool = DarvisProfile.isGuest,
                                 current: String? = ProcessInfo.processInfo.environment["PATH"]) -> String {
        guard guest else { return fixed }
        var seen = Set<String>()
        return ((current ?? "").split(separator: ":").map(String.init) + fixed.split(separator: ":").map(String.init))
            .filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
    }

    public static func mergeLoginShellPath(_ extra: [String]) {
        let current = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        var seen = Set<String>()
        let managers = nodeBinFolders().filter { FileManager.default.fileExists(atPath: $0) }
        let merged = (current + extra + managers).filter { !$0.isEmpty && seen.insert($0).inserted }
        setenv("PATH", merged.joined(separator: ":"), 1)
    }
}
