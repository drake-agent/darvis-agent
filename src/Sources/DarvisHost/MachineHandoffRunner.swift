import Foundation
import DarvisCore

public enum MachineHandoffRunner {
    public struct RestoreResponse: Decodable, Sendable {
        public let ok: Bool
        public let handoffId: String
        public let worktree: String
        public let head: String
        public let dirtyPaths: Int
        public let sessionInstalled: Bool
    }

    public struct StartResponse: Decodable, Sendable {
        public let ok: Bool
        public let handoffId: String
        public let state: String
        public let pid: Int?
        public let logPath: String?
    }

    public static func resolveSSHHost(for machine: String, registry: [Machine] = MachineRegistry.load()) -> String {
        let lower = machine.lowercased()
        for entry in registry {
            if entry.name.lowercased() == lower || entry.sshHost.lowercased() == lower {
                return entry.sshHost
            }
        }
        return machine
    }

    public static func findClaudeTranscript(cwd: String, sessionID: String?,
                                            projectsRoot: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")) -> (id: String, url: URL)? {
        let resolvedCwd = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
        let slug = MachineHandoffHelpers.claudeProjectSlug(for: resolvedCwd)
        let dir = projectsRoot.appendingPathComponent(slug, isDirectory: true)
        if let sessionID, !sessionID.isEmpty {
            let direct = dir.appendingPathComponent("\(sessionID).jsonl")
            if FileManager.default.fileExists(atPath: direct.path) { return (sessionID, direct) }
            return nil
        }
        guard let entries = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else {
            return nil
        }
        var best: (id: String, url: URL, mtime: Date)?
        for url in entries where url.pathExtension == "jsonl" {
            let id = url.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: id) != nil else { continue }
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            guard (vals?.fileSize ?? 0) > 0, let mtime = vals?.contentModificationDate else { continue }
            if best == nil || mtime > best!.mtime { best = (id, url, mtime) }
        }
        return best.map { ($0.id, $0.url) }
    }

    public static func handoffLocalSession(
        kind: RemoteAgentKind,
        cwd: String,
        sessionID: String?,
        machine: String,
        note: String?,
        requestID: UUID = UUID()
    ) async throws -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: cwd) else {
            throw DarvisError.unsupported("로컬 작업 폴더를 찾지 못했어요: \(cwd)") // copy:prompt
        }
        let realCwd = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
        let repoName = URL(fileURLWithPath: realCwd).lastPathComponent
        let sshHost = resolveSSHHost(for: machine)
        guard Machine.isValidHost(sshHost) else {
            throw DarvisError.unsupported("유효한 SSH 대상 머신이 아니에요: \(machine)") // copy:prompt
        }
        let handoffID = MachineHandoffHelpers.makeHandoffID(seed: requestID)
        let fromMachine = ProcessInfo.processInfo.hostName.split(separator: ".").first.map(String.init) ?? "macbook"

        let tempDir = fm.temporaryDirectory.appendingPathComponent("darvis-handoff-\(handoffID)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: tempDir) }

        let payloadDir = tempDir.appendingPathComponent("payload", isDirectory: true)
        try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        var branch = "handoff/\(handoffID)"
        var headSha = ""
        var wipSha = ""
        var expectedPaths = 0

        let gitCheck = await runLocal("/usr/bin/git", ["rev-parse", "--is-inside-work-tree"], cwd: realCwd, timeout: 10)
        if gitCheck.status == 0 && gitCheck.output.trimmingCharacters(in: .whitespacesAndNewlines) == "true" {
            let unmerged = await runLocal("/usr/bin/git", ["ls-files", "-u"], cwd: realCwd, timeout: 10)
            guard unmerged.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DarvisError.unsupported("병합 충돌이 진행 중인 작업본은 넘길 수 없어요. 충돌을 먼저 정리해 주세요.") // copy:prompt
            }
            let rawBranch = await runLocal("/usr/bin/git", ["rev-parse", "--abbrev-ref", "HEAD"], cwd: realCwd, timeout: 10)
            let b = rawBranch.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !b.isEmpty && b != "HEAD" { branch = b }
            headSha = (await runLocal("/usr/bin/git", ["rev-parse", "HEAD"], cwd: realCwd, timeout: 10)).output.trimmingCharacters(in: .whitespacesAndNewlines)

            let porcelain = (await runLocal("/usr/bin/git", ["status", "--porcelain=v1", "--untracked-files=all"], cwd: realCwd, timeout: 15)).output
            let dirtyLines = porcelain.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
            if !dirtyLines.isEmpty {
                guard dirtyLines.count <= 500 else {
                    throw DarvisError.unsupported("커밋되지 않은 변경 파일이 500개를 넘어 핸드오프를 중단했어요.") // copy:prompt
                }
                let indexPathRes = await runLocal("/usr/bin/git", ["rev-parse", "--git-path", "index"], cwd: realCwd, timeout: 10)
                let srcIndex = URL(fileURLWithPath: indexPathRes.output.trimmingCharacters(in: .whitespacesAndNewlines),
                                   relativeTo: URL(fileURLWithPath: realCwd)).path
                let tmpIndex = tempDir.appendingPathComponent("tmp.index").path
                if fm.fileExists(atPath: srcIndex) { try fm.copyItem(atPath: srcIndex, toPath: tmpIndex) }
                let idxEnv = ["GIT_INDEX_FILE": tmpIndex, "GIT_OPTIONAL_LOCKS": "0"]
                let denyExcludes = ["**/.env", "**/.env.*", "**/*.pem", "**/*.key", "**/*.p12", "**/*.mobileprovision", "**/id_rsa*"]
                _ = await runLocal("/usr/bin/git", ["add", "-A", "--", "."] + denyExcludes.map { ":(glob,exclude)\($0)" },
                                   cwd: realCwd, env: idxEnv, timeout: 20)
                _ = await runLocal("/usr/bin/git", ["reset", "-q", "HEAD", "--"] + denyExcludes.map { ":(glob)\($0)" },
                                   cwd: realCwd, env: idxEnv, timeout: 15)
                let treeRes = await runLocal("/usr/bin/git", ["write-tree"], cwd: realCwd, env: idxEnv, timeout: 15)
                let headTreeRes = await runLocal("/usr/bin/git", ["rev-parse", "HEAD^{tree}"], cwd: realCwd, timeout: 10)
                let tree = treeRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                let headTree = headTreeRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                if treeRes.status == 0 && !tree.isEmpty && tree != headTree {
                    let commitRes = await runLocal("/usr/bin/git", ["commit-tree", tree, "-p", headSha, "-m", "darvis handoff snapshot (\(handoffID))"],
                                                   cwd: realCwd, timeout: 15)
                    if commitRes.status == 0 {
                        wipSha = commitRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                        let diffRes = await runLocal("/usr/bin/git", ["diff-tree", "--name-only", "-r", headSha, wipSha], cwd: realCwd, timeout: 15)
                        expectedPaths = diffRes.output.split(whereSeparator: \.isNewline).filter { !$0.isEmpty }.count
                    }
                }
            }

            let handoffRef = "refs/handoff/\(handoffID)"
            if !wipSha.isEmpty {
                _ = await runLocal("/usr/bin/git", ["update-ref", handoffRef, wipSha], cwd: realCwd, timeout: 10)
            }
            defer {
                if !wipSha.isEmpty {
                    Task.detached { _ = await runLocal("/usr/bin/git", ["update-ref", "-d", handoffRef], cwd: realCwd, timeout: 5) }
                }
            }
            let bundleFile = payloadDir.appendingPathComponent("bundle.git").path
            var bundleRefs = ["refs/heads/\(branch)"]
            if !wipSha.isEmpty { bundleRefs.append(handoffRef) }
            let bundleRes = await runLocal("/usr/bin/git", ["bundle", "create", bundleFile] + bundleRefs, cwd: realCwd, timeout: 30)
            guard bundleRes.status == 0 else {
                throw DarvisError.unsupported("git 번들 생성에 실패했어요: \(CodingControlText.oneLine(bundleRes.output, limit: 140))") // copy:prompt
            }
        }

        let transcript = kind == .claude ? findClaudeTranscript(cwd: realCwd, sessionID: sessionID) : nil
        var recentTurns: [HandoffConversationTurn] = []
        if let transcript, let rawText = try? String(contentsOf: transcript.url, encoding: .utf8) {
            recentTurns = MachineHandoffHelpers.extractRecentTurns(from: rawText, limit: 8)
            try Data(rawText.utf8).write(to: payloadDir.appendingPathComponent("transcript.jsonl"))
        }

        let packetObj: [String: Any] = [
            "handoffId": handoffID,
            "fromMachine": fromMachine,
            "toMachine": machine,
            "kind": kind.rawValue,
            "sourceCwd": realCwd,
            "branch": branch,
            "headSha": headSha,
            "expectedPaths": expectedPaths,
            "note": note ?? ""
        ]
        let packetData = try JSONSerialization.data(withJSONObject: packetObj, options: [.sortedKeys, .prettyPrinted])
        try packetData.write(to: payloadDir.appendingPathComponent("packet.json"))

        let tarFile = tempDir.appendingPathComponent("handoff.tar.gz").path
        let tarRes = await runLocal("/usr/bin/tar", ["-czf", tarFile, "-C", payloadDir.path, "."], cwd: tempDir.path, timeout: 25)
        guard tarRes.status == 0, let tarData = try? Data(contentsOf: URL(fileURLWithPath: tarFile)) else {
            throw DarvisError.unsupported("핸드오프 패킷 압축에 실패했어요.") // copy:prompt
        }

        var restoreSpec: [String: Any] = [
            "handoffId": handoffID,
            "repoName": repoName,
            "branch": branch,
            "headSha": headSha,
            "wipSha": wipSha,
            "expectedPaths": expectedPaths,
            "sourceCwd": realCwd
        ]
        if let sid = transcript?.id ?? sessionID { restoreSpec["sessionId"] = sid }
        let restoreB64 = try JSONSerialization.data(withJSONObject: restoreSpec, options: [.sortedKeys]).base64EncodedString()
        let restoreArgs = SSHCommand.arguments(
            host: sshHost,
            remote: ["/usr/bin/python3 \(RemoteAgentTransport.remoteScriptPath) handoff-restore \(restoreB64)"],
            connectTimeout: 8, noTTY: true, keepAlive: true, strictHostKey: true,
            controlPath: RemoteAgentTransport.controlPath(for: sshHost)
        )
        let restoreOut = await ChildProcess.executeLocal(
            ChildProcess.Command(executable: SSHCommand.executable, arguments: restoreArgs,
                                 environment: ProcessInfo.processInfo.environment, input: tarData),
            timeout: 35
        )
        guard restoreOut.status == 0,
              let lastRestoreLine = restoreOut.output.split(whereSeparator: \.isNewline).last,
              let restoreData = String(lastRestoreLine).data(using: .utf8),
              let restored = try? JSONDecoder().decode(RestoreResponse.self, from: restoreData),
              restored.ok else {
            throw DarvisError.unsupported("\(machine)에 작업본 복원을 완료하지 못했어요: \(CodingControlText.oneLine(restoreOut.output, limit: 160))") // copy:prompt
        }

        let nativePrompt = MachineHandoffHelpers.buildNativePrompt(
            fromMachine: fromMachine, toMachine: machine, targetWorktree: restored.worktree,
            sourceCwd: realCwd, dirtyPaths: restored.dirtyPaths, note: note
        )
        let fallbackPrompt = MachineHandoffHelpers.buildFallbackPrompt(
            fromMachine: fromMachine, toMachine: machine, targetWorktree: restored.worktree,
            branch: branch, headSha: restored.head, dirtyPaths: restored.dirtyPaths, note: note, recentTurns: recentTurns
        )
        var startSpec: [String: Any] = [
            "handoffId": handoffID,
            "kind": kind.rawValue,
            "worktree": restored.worktree,
            "prompt": restored.sessionInstalled ? nativePrompt : fallbackPrompt,
            "fallbackPrompt": fallbackPrompt
        ]
        if restored.sessionInstalled, let sid = transcript?.id ?? sessionID { startSpec["sessionId"] = sid }
        let startB64 = try JSONSerialization.data(withJSONObject: startSpec, options: [.sortedKeys]).base64EncodedString()
        let startArgs = SSHCommand.arguments(
            host: sshHost,
            remote: ["/usr/bin/python3 \(RemoteAgentTransport.remoteScriptPath) handoff-start \(startB64)"],
            connectTimeout: 8, noTTY: true, keepAlive: true, strictHostKey: true,
            controlPath: RemoteAgentTransport.controlPath(for: sshHost)
        )
        let startOut = await ChildProcess.executeLocal(
            ChildProcess.Command(executable: SSHCommand.executable, arguments: startArgs,
                                 environment: ProcessInfo.processInfo.environment, input: Data()),
            timeout: 20
        )
        guard startOut.status == 0,
              let lastStartLine = startOut.output.split(whereSeparator: \.isNewline).last,
              let startData = String(lastStartLine).data(using: .utf8),
              let started = try? JSONDecoder().decode(StartResponse.self, from: startData),
              started.ok else {
            throw DarvisError.unsupported("\(machine)에 파일은 복원됐지만 에이전트 기동에 실패했어요: \(CodingControlText.oneLine(startOut.output, limit: 160))") // copy:prompt
        }

        let dirtyTag = restored.dirtyPaths > 0 ? "미커밋 \(restored.dirtyPaths)개 복원" : "작업본 일치"
        let sessionTag = restored.sessionInstalled ? "세션 이식 완료" : "체크포인트 폴백"
        return "\(machine)에서 독립 실행으로 이어받았어요 (id \(handoffID), \(dirtyTag) · \(sessionTag), 상태 \(started.state)). 이제 맥북 덮으셔도 돼요." // copy:prompt
    }

    private static func runLocal(_ executable: String, _ arguments: [String], cwd: String,
                                 env: [String: String] = [:], timeout: TimeInterval) async -> (status: Int32, output: String) {
        var merged = ProcessInfo.processInfo.environment
        for (k, v) in env { merged[k] = v }
        merged["GIT_TERMINAL_PROMPT"] = "0"
        let finalArgs = executable == "/usr/bin/git" ? ["-C", cwd] + arguments : arguments
        let command = ChildProcess.Command(
            executable: URL(fileURLWithPath: executable),
            arguments: finalArgs,
            environment: merged,
            input: Data()
        )
        return await ChildProcess.executeLocal(command, timeout: timeout)
    }
}
