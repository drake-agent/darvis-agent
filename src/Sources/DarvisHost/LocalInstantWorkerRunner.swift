import Foundation
import DarvisCore

public actor LocalInstantWorkerRunner: InstantWorkerRunner {
    public typealias RunCommand = @Sendable (ChildProcess.Command, TimeInterval) async -> (status: Int32, output: String)

    private let claudeExecutable: URL?
    private let codexExecutable: URL?
    private let agyExecutable: URL?
    private let timeoutSeconds: TimeInterval
    private let runCommand: RunCommand
    private var activeTasks: [UUID: Task<(status: Int32, output: String), Never>] = [:]

    public init(claudeExecutable: URL? = AgentExecutables.installed("claude"),
                codexExecutable: URL? = AgentExecutables.installed("codex"),
                agyExecutable: URL? = AgentExecutables.installed("agy"),
                timeoutSeconds: TimeInterval = 900,
                runCommand: RunCommand? = nil) {
        self.claudeExecutable = claudeExecutable
        self.codexExecutable = codexExecutable
        self.agyExecutable = agyExecutable
        self.timeoutSeconds = max(5, timeoutSeconds)
        self.runCommand = runCommand ?? { command, timeout in
            await ChildProcess.executeLocal(command, timeout: timeout)
        }
    }

    public func launch(_ request: InstantWorkerRequest) async throws -> InstantWorkerOutcome {
        try await execute(request: request, prompt: request.preamble, sessionID: nil)
    }

    public func resume(_ request: InstantWorkerRequest, sessionID: String, followUp: String) async throws -> InstantWorkerOutcome {
        try await execute(request: request, prompt: followUp, sessionID: sessionID)
    }

    public func cancel(dispatchID: UUID) async {
        activeTasks.removeValue(forKey: dispatchID)?.cancel()
    }

    private func executable(for kind: InstantWorkerKind) -> URL? {
        switch kind {
        case .claude: claudeExecutable
        case .codex: codexExecutable
        case .agy: agyExecutable
        }
    }

    package static func buildArguments(kind: InstantWorkerKind, prompt: String, sessionID: String?,
                                       model: String?, effort: String? = nil) -> [String] {
        switch kind {
        case .claude:
            var args = ["-p", prompt, "--output-format", "json"]
            if let sessionID, !sessionID.isEmpty { args += ["--resume", sessionID] }
            if let model, !model.isEmpty { args += ["--model", model] }
            return args
        case .codex:
            var args = ["exec"]
            if let sessionID, !sessionID.isEmpty {
                args += ["resume", "--skip-git-repo-check", "--json"]
                if let model, !model.isEmpty { args += ["-m", model] }
                args += [sessionID, prompt]
            } else {
                args += ["--skip-git-repo-check", "--json"]
                if let model, !model.isEmpty { args += ["-m", model] }
                args.append(prompt)
            }
            return args
        case .agy:
            var args = ["-p", prompt, "--output-format", "json", "--disable-slash-commands"]
            if let sessionID, !sessionID.isEmpty { args += ["--conversation", sessionID] }
            if let model, !model.isEmpty { args += ["--model", model] }
            if let effort, !effort.isEmpty { args += ["--effort", effort] }
            return args
        }
    }

    private func execute(request: InstantWorkerRequest, prompt: String, sessionID: String?) async throws -> InstantWorkerOutcome {
        guard let binary = executable(for: request.workerKind) else {
            return InstantWorkerOutcome(
                sessionID: sessionID,
                report: InstantReport(outcome: .failed,
                                      summary: "\(request.workerKind.label) 실행 파일을 찾지 못했어요.")
            )
        }
        let beforeScratch: [String: FileStamp] = request.workspaceMode == .scratch
            ? Self.snapshotScratchFiles(at: request.workspacePath)
            : [:]
        let beforeHead: String? = request.workspaceMode == .worktree
            ? await Self.gitHeadSHA(at: request.workspacePath)
            : nil

        var env = ProcessInfo.processInfo.environment
        for (k, v) in request.environment { env[k] = v }
        var command = ChildProcess.Command(
            executable: binary,
            arguments: Self.buildArguments(kind: request.workerKind, prompt: prompt, sessionID: sessionID,
                                           model: request.model, effort: request.effort),
            environment: env,
            input: Data()
        )
        if !request.workspacePath.isEmpty {
            command.directory = URL(fileURLWithPath: request.workspacePath, isDirectory: true)
        }

        let runner = runCommand
        let timeout = timeoutSeconds
        let childTask = Task { await runner(command, timeout) }
        activeTasks[request.dispatchID] = childTask
        defer { activeTasks.removeValue(forKey: request.dispatchID) }

        let result = await withTaskCancellationHandler {
            await childTask.value
        } onCancel: {
            childTask.cancel()
        }
        try Task.checkCancellation()

        let discoveredFiles: [String]
        if result.status == 0 {
            switch request.workspaceMode {
            case .scratch:
                let afterScratch = Self.snapshotScratchFiles(at: request.workspacePath)
                discoveredFiles = Self.changedFiles(before: beforeScratch, after: afterScratch)
            case .worktree:
                discoveredFiles = await Self.worktreeChangedPaths(at: request.workspacePath, sinceHead: beforeHead)
            case .shared:
                discoveredFiles = []
            }
        } else {
            discoveredFiles = []
        }

        return Self.parseOutcome(status: result.status, output: result.output,
                                 fallbackSessionID: sessionID, discoveredFiles: discoveredFiles)
    }

    private struct FileStamp: Equatable {
        let size: UInt64
        let modifiedAt: Date
    }

    private static func gitHeadSHA(at workspacePath: String) async -> String? {
        let trimmed = workspacePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cmd = ChildProcess.Command(
            executable: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: ["-C", trimmed, "rev-parse", "--verify", "HEAD"],
            environment: GitHubCLI.commandEnvironment(),
            input: Data()
        )
        let res = await ChildProcess.executeLocal(cmd, timeout: 10)
        guard res.status == 0 else { return nil }
        let sha = res.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : sha
    }

    package static func worktreeChangedPaths(at workspacePath: String, sinceHead: String?) async -> [String] {
        let trimmed = workspacePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var paths: Set<String> = []

        let statusCmd = ChildProcess.Command(
            executable: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: ["-C", trimmed, "-c", "core.quotepath=false", "status", "--porcelain", "-z", "-uall"],
            environment: GitHubCLI.commandEnvironment(),
            input: Data()
        )
        let statusRes = await ChildProcess.executeLocal(statusCmd, timeout: 15)
        if statusRes.status == 0 {
            let entries = statusRes.output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            var idx = 0
            while idx < entries.count {
                let entry = entries[idx]
                idx += 1
                guard entry.count > 3 else { continue }
                let statusChars = Array(entry.prefix(2))
                let path = String(entry.dropFirst(3))
                if statusChars[0] == "R" || statusChars[0] == "C" || statusChars[1] == "R" || statusChars[1] == "C" {
                    idx += 1
                }
                if !path.isEmpty { paths.insert(path) }
            }
        }

        if let sinceHead, !sinceHead.isEmpty,
           let afterHead = await gitHeadSHA(at: trimmed), afterHead != sinceHead {
            let diffCmd = ChildProcess.Command(
                executable: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: ["-C", trimmed, "-c", "core.quotepath=false", "diff", "--name-only", "--diff-filter=ACMR", "-z", sinceHead, afterHead],
                environment: GitHubCLI.commandEnvironment(),
                input: Data()
            )
            let diffRes = await ChildProcess.executeLocal(diffCmd, timeout: 15)
            if diffRes.status == 0 {
                for entry in diffRes.output.split(separator: "\0") where !entry.isEmpty {
                    paths.insert(String(entry))
                }
            }
        }

        return Array(paths).sorted()
    }

    private static func snapshotScratchFiles(at workspacePath: String) -> [String: FileStamp] {
        let trimmed = workspacePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        let root = URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { return [:] }
        let basePrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"

        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [:] }

        var stamps: [String: FileStamp] = [:]
        while let url = enumerator.nextObject() as? URL {
            let name = url.lastPathComponent
            if name == ".git" || name == ".worktrees" || name == "node_modules" || name == ".build" {
                enumerator.skipDescendants()
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true else { continue }
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard resolved.hasPrefix(basePrefix) else { continue }
            let relative = String(resolved.dropFirst(basePrefix.count))
            stamps[relative] = FileStamp(
                size: UInt64(max(0, values.fileSize ?? 0)),
                modifiedAt: values.contentModificationDate ?? .distantPast
            )
        }
        return stamps
    }

    private static func changedFiles(before: [String: FileStamp], after: [String: FileStamp]) -> [String] {
        after.compactMap { path, stamp in
            before[path] == stamp ? nil : path
        }.sorted()
    }

    package static func parseOutcome(status: Int32, output: String, fallbackSessionID: String?,
                                     discoveredFiles: [String] = []) -> InstantWorkerOutcome {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedSession = fallbackSessionID
        var summaryText = ""
        var filesModified: [String] = []
        var artifacts: [String] = []

        func inspectObject(_ obj: [String: Any]) {
            for key in ["session_id", "sessionId", "thread_id", "threadId", "conversation_id", "conversationId"] {
                if let sid = obj[key] as? String, !sid.isEmpty { parsedSession = sid }
            }
            for key in ["result", "summary", "text", "message"] {
                if let text = obj[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    summaryText = text
                }
            }
            if let item = obj["item"] as? [String: Any] {
                if let text = item["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    summaryText = text
                }
            }
            if let nested = obj["result"] as? [String: Any] { inspectObject(nested) }
            if let nested = obj["message"] as? [String: Any] { inspectObject(nested) }
            if let files = obj["files_modified"] as? [String] { filesModified.append(contentsOf: files) }
            if let files = obj["files"] as? [String] { filesModified.append(contentsOf: files) }
            if let arts = obj["artifacts"] as? [String] { artifacts.append(contentsOf: arts) }
        }

        if let data = trimmed.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            inspectObject(root)
        } else {
            for line in trimmed.split(separator: "\n") {
                let s = String(line).trimmingCharacters(in: .whitespaces)
                guard s.hasPrefix("{"), let data = s.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                inspectObject(obj)
            }
        }

        for block in extractEmbeddedJSONObjects(from: summaryText.isEmpty ? trimmed : summaryText) {
            inspectObject(block)
        }

        filesModified.append(contentsOf: discoveredFiles)

        if summaryText.isEmpty {
            summaryText = trimmed.isEmpty ? (status == 0 ? "작업 완료" : "워커 실행 실패(\(status))") : trimmed
        }
        let outcome: InstantOutcome = status == 0 ? .succeeded : .failed
        return InstantWorkerOutcome(
            sessionID: parsedSession,
            report: InstantReport(outcome: outcome, summary: summaryText, filesModified: filesModified, artifacts: artifacts)
        )
    }

    private static func extractEmbeddedJSONObjects(from text: String) -> [[String: Any]] {
        var found: [[String: Any]] = []
        let lines = text.components(separatedBy: .newlines)
        var inFence = false
        var buffer: [String] = []
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") {
                if inFence {
                    let body = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    if let data = body.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        found.append(obj)
                    }
                    buffer.removeAll()
                    inFence = false
                } else {
                    inFence = true
                    buffer.removeAll()
                }
            } else if inFence {
                buffer.append(line)
            } else if t.hasPrefix("{") && t.hasSuffix("}"),
                      let data = t.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                found.append(obj)
            }
        }
        return found
    }
}
