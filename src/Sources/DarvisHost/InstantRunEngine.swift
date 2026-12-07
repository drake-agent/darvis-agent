import Foundation
import Darwin
import DarvisCore

public struct InstantWorkspace: Sendable, Equatable {
    public let path: String
    public let branchName: String?
    public let mode: InstantWorkspaceMode

    public init(path: String, branchName: String? = nil, mode: InstantWorkspaceMode) {
        self.path = path
        self.branchName = branchName
        self.mode = mode
    }
}

public protocol InstantWorkspaceProvisioner: Sendable {
    func prepare(runID: UUID, taskID: String, mode: InstantWorkspaceMode, rootFolder: String) async throws -> InstantWorkspace
    func cleanup(runID: UUID, taskID: String, workspace: InstantWorkspace, rootFolder: String) async throws
}

public struct LocalInstantWorkspaceProvisioner: InstantWorkspaceProvisioner {
    public let scratchRoot: URL

    public init(scratchRoot: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Darvis/runs", isDirectory: true)) {
        self.scratchRoot = scratchRoot
    }

    public static func expectedScratchFolder(scratchRoot: URL, runID: UUID, taskID: String) -> URL {
        let shortRun = String(runID.uuidString.prefix(8)).lowercased()
        return scratchRoot
            .appendingPathComponent(shortRun, isDirectory: true)
            .appendingPathComponent(taskID, isDirectory: true)
    }

    public static func expectedWorktree(rootFolder: String, runID: UUID, taskID: String) -> (folder: URL, branch: String) {
        let shortRun = String(runID.uuidString.prefix(8)).lowercased()
        let rootURL = URL(fileURLWithPath: rootFolder, isDirectory: true)
        let worktreeName = "darvis-instant-\(shortRun)-\(taskID)"
        let branch = "darvis/instant-\(shortRun)-\(taskID)"
        let folder = rootURL
            .appendingPathComponent(".worktrees", isDirectory: true)
            .appendingPathComponent(worktreeName, isDirectory: true)
        return (folder, branch)
    }

    private static func isSymlink(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    public func prepare(runID: UUID, taskID: String, mode: InstantWorkspaceMode, rootFolder: String) async throws -> InstantWorkspace {
        guard InstantDAG.isValidTaskID(taskID) else { throw InstantRunError.invalidTaskID(taskID) }
        switch mode {
        case .shared:
            guard !rootFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw InstantRunError.workspaceFailed("공유 작업 공간의 프로젝트 폴더가 비어 있어요.")
            }
            return InstantWorkspace(path: rootFolder, branchName: nil, mode: .shared)

        case .scratch:
            let folder = Self.expectedScratchFolder(scratchRoot: scratchRoot, runID: runID, taskID: taskID)
            let runFolder = folder.deletingLastPathComponent()
            if Self.isSymlink(scratchRoot.path) || Self.isSymlink(runFolder.path) || Self.isSymlink(folder.path) {
                throw InstantRunError.workspaceFailed("심볼릭 링크 scratch 경로는 허용하지 않아요.")
            }
            do {
                try FileManager.default.createDirectory(at: runFolder, withIntermediateDirectories: true)
            } catch {
                throw InstantRunError.workspaceFailed(error.localizedDescription)
            }
            if Self.isSymlink(runFolder.path) || Self.isSymlink(folder.path) {
                throw InstantRunError.workspaceFailed("심볼릭 링크 scratch 경로는 허용하지 않아요.")
            }
            if mkdir(folder.path, 0o700) != 0 {
                let code = errno
                if code == EEXIST {
                    throw InstantRunError.workspaceFailed("이미 존재하는 scratch 폴더예요: \(folder.lastPathComponent)")
                }
                throw InstantRunError.workspaceFailed(String(cString: strerror(code)))
            }
            return InstantWorkspace(path: folder.path, branchName: nil, mode: .scratch)

        case .worktree:
            guard !rootFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw InstantRunError.workspaceFailed("worktree 작업 공간의 프로젝트 폴더가 비어 있어요.")
            }
            let (folder, branch) = Self.expectedWorktree(rootFolder: rootFolder, runID: runID, taskID: taskID)
            let worktreesDir = folder.deletingLastPathComponent()
            if Self.isSymlink(worktreesDir.path) || Self.isSymlink(folder.path) {
                throw InstantRunError.workspaceFailed("심볼릭 링크 worktree 경로는 허용하지 않아요.")
            }
            do {
                try FileManager.default.createDirectory(at: worktreesDir, withIntermediateDirectories: true)
            } catch {
                throw InstantRunError.workspaceFailed(error.localizedDescription)
            }
            let cmd = ChildProcess.Command(
                executable: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: ["-C", rootFolder, "-c", "core.hooksPath=/dev/null", "worktree", "add", "-b", branch, folder.path, "HEAD"],
                environment: GitHubCLI.commandEnvironment(),
                input: Data()
            )
            let result = await ChildProcess.executeLocal(cmd, timeout: 60)
            guard result.status == 0 else {
                let msg = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                throw InstantRunError.workspaceFailed(msg.isEmpty ? "git worktree add failed (\(result.status))" : String(msg.prefix(200)))
            }
            return InstantWorkspace(path: folder.path, branchName: branch, mode: .worktree)
        }
    }

    public func cleanup(runID: UUID, taskID: String, workspace: InstantWorkspace, rootFolder: String) async throws {
        guard InstantDAG.isValidTaskID(taskID) else { throw InstantRunError.invalidTaskID(taskID) }
        switch workspace.mode {
        case .shared:
            return

        case .scratch:
            let expected = Self.expectedScratchFolder(scratchRoot: scratchRoot, runID: runID, taskID: taskID)
            let expectedPath = expected.standardizedFileURL.path
            let givenPath = URL(fileURLWithPath: workspace.path).standardizedFileURL.path
            guard givenPath == expectedPath else {
                throw InstantRunError.workspaceFailed("scratch 소유 경로가 일치하지 않아 삭제하지 않았어요.")
            }
            let runFolder = expected.deletingLastPathComponent()
            if Self.isSymlink(scratchRoot.path) || Self.isSymlink(runFolder.path) || Self.isSymlink(expectedPath) {
                throw InstantRunError.workspaceFailed("심볼릭 링크 경로는 삭제하지 않아요.")
            }
            if FileManager.default.fileExists(atPath: expectedPath) {
                do {
                    try FileManager.default.removeItem(atPath: expectedPath)
                } catch {
                    throw InstantRunError.workspaceFailed("scratch 삭제 실패: \(error.localizedDescription)")
                }
            }
            if let contents = try? FileManager.default.contentsOfDirectory(atPath: runFolder.path), contents.isEmpty {
                do { try FileManager.default.removeItem(at: runFolder) } catch {}
            }

        case .worktree:
            let (expectedFolder, expectedBranch) = Self.expectedWorktree(rootFolder: rootFolder, runID: runID, taskID: taskID)
            let expectedPath = expectedFolder.standardizedFileURL.path
            let givenPath = URL(fileURLWithPath: workspace.path).standardizedFileURL.path
            guard givenPath == expectedPath, workspace.branchName == expectedBranch else {
                throw InstantRunError.workspaceFailed("worktree 소유 경로 또는 브랜치가 일치하지 않아 삭제하지 않았어요.")
            }
            let worktreesDir = expectedFolder.deletingLastPathComponent()
            if Self.isSymlink(worktreesDir.path) || Self.isSymlink(expectedPath) {
                throw InstantRunError.workspaceFailed("심볼릭 링크 worktree는 삭제하지 않아요.")
            }

            let listCmd = ChildProcess.Command(
                executable: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: ["-C", rootFolder, "worktree", "list", "--porcelain"],
                environment: GitHubCLI.commandEnvironment(),
                input: Data()
            )
            let listRes = await ChildProcess.executeLocal(listCmd, timeout: 15)
            guard listRes.status == 0 else {
                throw InstantRunError.workspaceFailed("git worktree list 실패(\(listRes.status))")
            }
            let resolvedExpected = URL(fileURLWithPath: expectedPath).resolvingSymlinksInPath().standardizedFileURL.path
            let registered = Self.isRegisteredWorktree(porcelain: listRes.output, path: resolvedExpected, branch: expectedBranch)

            if registered {
                let remove = ChildProcess.Command(
                    executable: URL(fileURLWithPath: "/usr/bin/git"),
                    arguments: ["-C", rootFolder, "-c", "core.hooksPath=/dev/null", "worktree", "remove", "--force", expectedPath],
                    environment: GitHubCLI.commandEnvironment(),
                    input: Data()
                )
                let remRes = await ChildProcess.executeLocal(remove, timeout: 30)
                guard remRes.status == 0 else {
                    let msg = remRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    throw InstantRunError.workspaceFailed(msg.isEmpty ? "git worktree remove 실패(\(remRes.status))" : String(msg.prefix(200)))
                }
            } else if FileManager.default.fileExists(atPath: expectedPath) {
                throw InstantRunError.workspaceFailed("등록된 git worktree가 아닌 경로는 삭제하지 않아요.")
            }

            let checkBranch = ChildProcess.Command(
                executable: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: ["-C", rootFolder, "show-ref", "--verify", "--quiet", "refs/heads/\(expectedBranch)"],
                environment: GitHubCLI.commandEnvironment(),
                input: Data()
            )
            let existsRes = await ChildProcess.executeLocal(checkBranch, timeout: 10)
            if existsRes.status == 0 {
                let deleteBranch = ChildProcess.Command(
                    executable: URL(fileURLWithPath: "/usr/bin/git"),
                    arguments: ["-C", rootFolder, "branch", "-D", expectedBranch],
                    environment: GitHubCLI.commandEnvironment(),
                    input: Data()
                )
                let delRes = await ChildProcess.executeLocal(deleteBranch, timeout: 15)
                guard delRes.status == 0 else {
                    let msg = delRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    throw InstantRunError.workspaceFailed(msg.isEmpty ? "git branch -D 실패(\(delRes.status))" : String(msg.prefix(200)))
                }
            }
        }
    }

    private static func isRegisteredWorktree(porcelain: String, path: String, branch: String) -> Bool {
        var currentPath: String?
        var currentBranch: String?
        let expectedRef = "refs/heads/\(branch)"
        func matches() -> Bool {
            guard let cp = currentPath else { return false }
            let resolved = URL(fileURLWithPath: cp).resolvingSymlinksInPath().standardizedFileURL.path
            return resolved == path && currentBranch == expectedRef
        }
        for line in porcelain.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = String(line)
            if s.isEmpty {
                if matches() { return true }
                currentPath = nil
                currentBranch = nil
            } else if s.hasPrefix("worktree ") {
                currentPath = String(s.dropFirst("worktree ".count))
            } else if s.hasPrefix("branch ") {
                currentBranch = String(s.dropFirst("branch ".count))
            }
        }
        return matches()
    }
}

public struct InstantWorkerRequest: Sendable, Equatable {
    public let runID: UUID
    public let taskID: String
    public let dispatchID: UUID
    public let depth: Int
    public let workerKind: InstantWorkerKind
    public let model: String?
    public let effort: String?
    public let workspacePath: String
    public let workspaceMode: InstantWorkspaceMode
    public let preamble: String
    public let environment: [String: String]

    public init(runID: UUID, taskID: String, dispatchID: UUID, depth: Int, workerKind: InstantWorkerKind,
                model: String? = nil, effort: String? = nil, workspacePath: String,
                workspaceMode: InstantWorkspaceMode = .scratch,
                preamble: String, environment: [String: String]) {
        self.runID = runID
        self.taskID = taskID
        self.dispatchID = dispatchID
        self.depth = depth
        self.workerKind = workerKind
        self.model = model
        self.effort = effort
        self.workspacePath = workspacePath
        self.workspaceMode = workspaceMode
        self.preamble = preamble
        self.environment = environment
    }
}

public struct InstantWorkerOutcome: Sendable, Equatable {
    public let sessionID: String?
    public let report: InstantReport

    public init(sessionID: String? = nil, report: InstantReport) {
        self.sessionID = sessionID
        self.report = report
    }
}

public protocol InstantWorkerRunner: Sendable {
    func launch(_ request: InstantWorkerRequest) async throws -> InstantWorkerOutcome
    func resume(_ request: InstantWorkerRequest, sessionID: String, followUp: String) async throws -> InstantWorkerOutcome
    func cancel(dispatchID: UUID) async
}

public actor InstantRunEngine {
    public typealias ArtifactCallback = @Sendable (UUID, [InstantArtifact]) async -> Void

    private let store: InstantRunStore
    private let provisioner: any InstantWorkspaceProvisioner
    private let runner: any InstantWorkerRunner
    private let endpointPath: String?
    private let onArtifacts: ArtifactCallback?
    private var inFlight: [UUID: Task<Void, Never>] = [:]
    private var provisioning: Set<String> = []
    private var provisioningTasks: [UUID: [String: Task<InstantWorkspace, Error>]] = [:]
    private var uncommittedWorkspaces: [UUID: [(taskID: String, workspace: InstantWorkspace)]] = [:]
    private var discardingRuns: Set<UUID> = []
    private var resumingTasks: Set<String> = []

    public init(store: InstantRunStore,
                provisioner: any InstantWorkspaceProvisioner = LocalInstantWorkspaceProvisioner(),
                runner: any InstantWorkerRunner,
                endpointPath: String? = nil,
                onArtifacts: ArtifactCallback? = nil) {
        self.store = store
        self.provisioner = provisioner
        self.runner = runner
        self.endpointPath = endpointPath
        self.onArtifacts = onArtifacts
    }

    public func allRuns() async -> [InstantRun] {
        await store.all()
    }

    public func run(_ id: UUID) async -> InstantRun? {
        await store.run(id)
    }

    public func artifacts(runID: UUID) async -> [InstantArtifact] {
        guard let run = await store.run(runID) else { return [] }
        return InstantDAG.deliverableArtifacts(in: run)
    }

    public func recoverPendingRuns() async {
        let activeRuns = await store.all().filter { $0.state == .active }
        for run in activeRuns where !discardingRuns.contains(run.id) {
            do {
                _ = try await scheduleReady(runID: run.id)
            } catch {}
        }
    }

    public func startRun(objective: String, rootFolder: String, tasks: [InstantTask],
                         maxDepth: Int = InstantRun.defaultMaxDepth,
                         maxConcurrency: Int = InstantRun.defaultMaxConcurrency) async throws -> InstantRun {
        try InstantDAG.validate(objective: objective, tasks: tasks, maxDepth: maxDepth, rootFolder: rootFolder)
        let now = Date()
        let run = InstantRun(objective: objective.trimmingCharacters(in: .whitespacesAndNewlines),
                             rootFolder: rootFolder, createdAt: now, updatedAt: now,
                             state: .active, maxDepth: maxDepth, maxConcurrency: maxConcurrency,
                             tasks: tasks)
        _ = try await store.insert(run)
        return try await scheduleReady(runID: run.id)
    }

    public func spawnSubtask(runID: UUID, parentTaskID: String, parentDispatchID: UUID? = nil,
                             id: String, title: String, spec: String,
                             workerKind: InstantWorkerKind = .claude,
                             workspaceMode: InstantWorkspaceMode = .scratch) async throws -> InstantRun {
        guard !discardingRuns.contains(runID) else { throw InstantRunError.runNotActive(.discarded) }
        _ = try await store.mutate(runID) { run in
            guard run.state == .active else { throw InstantRunError.runNotActive(run.state) }
            guard let parent = run.task(parentTaskID) else { throw InstantRunError.taskNotFound(parentTaskID) }
            guard parent.status == .running, let activeParentDispatch = parent.activeDispatchID else {
                throw InstantRunError.invalidTaskState(task: parentTaskID, status: parent.status)
            }
            if let parentDispatchID, parentDispatchID != activeParentDispatch {
                throw InstantRunError.invalidTaskState(task: parentTaskID, status: parent.status)
            }
            let childDepth = parent.depth + 1
            guard childDepth <= run.maxDepth else {
                throw InstantRunError.maxDepthExceeded(depth: childDepth, maxDepth: run.maxDepth)
            }
            let child = InstantTask(id: id, title: title, spec: spec, dependencies: [],
                                    status: .pending, workerKind: workerKind,
                                    workspaceMode: workspaceMode, parentTaskID: parentTaskID,
                                    parentDispatchID: activeParentDispatch, depth: childDepth)
            run.tasks.append(child)
            try InstantDAG.validate(objective: run.objective, tasks: run.tasks, maxDepth: run.maxDepth, rootFolder: run.rootFolder)
            run.updatedAt = Date()
        }
        return try await scheduleReady(runID: runID)
    }

    public func recordDone(runID: UUID, taskID: String, dispatchID: UUID,
                           report: InstantReport, sessionID: String? = nil) async throws -> InstantRun {
        struct DoneOutcome: Sendable {
            let applied: Bool
            let finishedDispatchID: UUID?
            let cancelDispatches: [UUID]
        }

        let (updated, outcome) = try await store.mutate(runID) { run -> DoneOutcome in
            guard let idx = run.tasks.firstIndex(where: { $0.id == taskID }) else {
                throw InstantRunError.taskNotFound(taskID)
            }
            guard run.tasks[idx].status == .running,
                  let active = run.tasks[idx].activeDispatchID,
                  active == dispatchID else {
                return DoneOutcome(applied: false, finishedDispatchID: nil, cancelDispatches: [])
            }
            guard let dIdx = run.tasks[idx].dispatches.firstIndex(where: { $0.id == active }) else {
                return DoneOutcome(applied: false, finishedDispatchID: nil, cancelDispatches: [])
            }

            let now = Date()
            run.tasks[idx].dispatches[dIdx].finishedAt = now
            run.tasks[idx].dispatches[dIdx].report = report
            if let sessionID, !sessionID.isEmpty {
                run.tasks[idx].dispatches[dIdx].sessionID = sessionID
            }
            if report.outcome == .succeeded, run.tasks[idx].dispatches[dIdx].sessionID != nil {
                run.tasks[idx].dispatches[dIdx].hibernatedAt = now
            }
            run.tasks[idx].activeDispatchID = nil

            var toStop: [UUID] = []
            switch report.outcome {
            case .succeeded:
                let hasSession = run.tasks[idx].latestDispatch?.sessionID != nil
                run.tasks[idx].status = hasSession ? .hibernated : .succeeded
            case .failed:
                run.tasks[idx].status = .failed
                let descendants = InstantDAG.descendantTaskIDs(of: taskID, in: run)
                for cIdx in run.tasks.indices where descendants.contains(run.tasks[cIdx].id) {
                    if !run.tasks[cIdx].status.isTerminal && run.tasks[cIdx].status != .hibernated {
                        run.tasks[cIdx].status = .cancelled
                        if let childActive = run.tasks[cIdx].activeDispatchID {
                            toStop.append(childActive)
                            run.tasks[cIdx].activeDispatchID = nil
                        }
                    }
                }
                Self.cancelBlockedDependents(in: &run)
            case .blocked:
                run.tasks[idx].status = .waiting
            }

            run.updatedAt = now
            Self.updateRunState(&run)
            return DoneOutcome(applied: true, finishedDispatchID: active, cancelDispatches: toStop)
        }

        if let finished = outcome.finishedDispatchID {
            inFlight.removeValue(forKey: finished)
        }
        guard outcome.applied else { return updated }

        for childDispatch in outcome.cancelDispatches {
            inFlight.removeValue(forKey: childDispatch)?.cancel()
            await runner.cancel(dispatchID: childDispatch)
        }

        if report.outcome == .succeeded, let onArtifacts {
            let projected = InstantDAG.deliverableArtifacts(in: updated)
            if !projected.isEmpty {
                await onArtifacts(updated.id, projected)
            }
        }

        if updated.state == .active, !discardingRuns.contains(runID) {
            return try await scheduleReady(runID: runID)
        }
        return updated
    }

    public func resumeTask(runID: UUID, taskID: String, followUp: String) async throws -> InstantRun {
        let trimmed = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw InstantRunError.emptyObjective }
        guard !InstantDAG.containsSecret(trimmed) else { throw InstantRunError.secretDetected }
        guard !discardingRuns.contains(runID) else { throw InstantRunError.runNotActive(.discarded) }

        let resumeKey = "\(runID.uuidString):\(taskID)"
        guard resumingTasks.insert(resumeKey).inserted else {
            throw InstantRunError.invalidTaskState(task: taskID, status: .running)
        }
        defer { resumingTasks.remove(resumeKey) }

        let prefix = "\(runID.uuidString):"
        let currentlyProvisioning = provisioning.filter { $0.hasPrefix(prefix) }.count

        let (updated, launchInfo) = try await store.mutate(runID) { run -> (UUID, InstantWorkerRequest, String) in
            guard run.state != .discarded else { throw InstantRunError.runNotActive(.discarded) }
            guard let idx = run.tasks.firstIndex(where: { $0.id == taskID }) else {
                throw InstantRunError.taskNotFound(taskID)
            }
            let status = run.tasks[idx].status
            guard run.tasks[idx].activeDispatchID == nil,
                  status == .hibernated || status == .succeeded || status == .waiting else {
                throw InstantRunError.invalidTaskState(task: taskID, status: status)
            }
            guard run.runningCount + currentlyProvisioning < run.maxConcurrency else {
                throw InstantRunError.concurrencyLimitReached(run.maxConcurrency)
            }
            guard let previous = run.tasks[idx].latestDispatch,
                  let sessionID = previous.sessionID, !sessionID.isEmpty else {
                throw InstantRunError.noSessionToResume(taskID)
            }

            let dispatch = InstantDispatch(
                taskID: taskID,
                parentDispatchID: previous.parentDispatchID ?? run.tasks[idx].parentDispatchID,
                depth: run.tasks[idx].depth,
                workerKind: run.tasks[idx].workerKind,
                model: run.tasks[idx].model,
                effort: run.tasks[idx].effort,
                sessionID: sessionID,
                workspacePath: previous.workspacePath,
                branchName: previous.branchName,
                workspaceOwned: previous.workspaceOwned
            )
            run.tasks[idx].dispatches.append(dispatch)
            run.tasks[idx].activeDispatchID = dispatch.id
            run.tasks[idx].status = .running
            run.state = .active
            run.updatedAt = Date()
            let req = Self.makeWorkerRequest(run: run, task: run.tasks[idx], dispatch: dispatch, endpointPath: endpointPath)
            return (dispatch.id, req, sessionID)
        }

        launchAsync(runID: updated.id, taskID: taskID, dispatchID: launchInfo.0) { [runner] in
            try await runner.resume(launchInfo.1, sessionID: launchInfo.2, followUp: trimmed)
        }
        return updated
    }

    public func cancelTask(runID: UUID, taskID: String) async throws -> InstantRun {
        let (updated, dispatchIDsToStop) = try await store.mutate(runID) { run -> [UUID] in
            guard run.state != .discarded else { throw InstantRunError.runNotActive(.discarded) }
            guard run.task(taskID) != nil else { throw InstantRunError.taskNotFound(taskID) }
            var toCancel = InstantDAG.descendantTaskIDs(of: taskID, in: run)
            toCancel.insert(taskID)

            var stopIDs: [UUID] = []
            for idx in run.tasks.indices where toCancel.contains(run.tasks[idx].id) {
                if !run.tasks[idx].status.isTerminal && run.tasks[idx].status != .hibernated {
                    run.tasks[idx].status = .cancelled
                    if let active = run.tasks[idx].activeDispatchID {
                        stopIDs.append(active)
                        run.tasks[idx].activeDispatchID = nil
                    }
                }
            }
            Self.cancelBlockedDependents(in: &run)
            run.updatedAt = Date()
            Self.updateRunState(&run)
            return stopIDs
        }

        for dispatchID in dispatchIDsToStop {
            inFlight.removeValue(forKey: dispatchID)?.cancel()
            await runner.cancel(dispatchID: dispatchID)
        }
        if let activeProv = provisioningTasks[runID] {
            let cancelledIDs = Set(updated.tasks.filter { $0.status == .cancelled }.map(\.id))
            for (tid, task) in activeProv where cancelledIDs.contains(tid) {
                task.cancel()
            }
        }

        if updated.state == .active, !discardingRuns.contains(runID) {
            return try await scheduleReady(runID: runID)
        }
        return updated
    }

    public func cancelRun(runID: UUID) async throws -> InstantRun {
        let (updated, dispatchIDs) = try await store.mutate(runID) { run -> [UUID] in
            guard run.state != .discarded else { throw InstantRunError.runNotActive(.discarded) }
            var stopIDs: [UUID] = []
            for idx in run.tasks.indices where !run.tasks[idx].status.isTerminal && run.tasks[idx].status != .hibernated {
                run.tasks[idx].status = .cancelled
                if let active = run.tasks[idx].activeDispatchID {
                    stopIDs.append(active)
                    run.tasks[idx].activeDispatchID = nil
                }
            }
            run.state = .cancelled
            run.updatedAt = Date()
            return stopIDs
        }

        for dispatchID in dispatchIDs {
            inFlight.removeValue(forKey: dispatchID)?.cancel()
            await runner.cancel(dispatchID: dispatchID)
        }
        return updated
    }

    public func promote(runID: UUID, taskIDs: [String], kind: InstantPromotion.Kind, target: String) async throws -> InstantRun {
        let cleaned = SecretText.scrub(target).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw InstantRunError.emptyObjective }
        guard !InstantDAG.containsSecret(target) else { throw InstantRunError.secretDetected }

        return try await store.mutate(runID) { run in
            guard run.state != .discarded else { throw InstantRunError.runNotActive(.discarded) }
            let chosen: [String]
            if taskIDs.isEmpty {
                chosen = run.tasks.filter { $0.status == .succeeded || $0.status == .hibernated }.map(\.id)
                guard !chosen.isEmpty else {
                    throw InstantRunError.promotionTargetInvalid("완료된 작업이 없어요.")
                }
            } else {
                var verified: [String] = []
                var seen: Set<String> = []
                for id in taskIDs {
                    guard let task = run.task(id) else { throw InstantRunError.taskNotFound(id) }
                    guard task.status == .succeeded || task.status == .hibernated else {
                        throw InstantRunError.promotionTargetInvalid("'\(id)' 작업이 아직 완료되지 않았어요(\(task.status.label)).")
                    }
                    if seen.insert(id).inserted { verified.append(id) }
                }
                chosen = verified
            }
            run.promotions.append(InstantPromotion(kind: kind, target: cleaned, sourceTaskIDs: chosen))
            let hasLive = run.tasks.contains { $0.status == .pending || $0.status == .ready || $0.status == .running || $0.status == .waiting }
            if !hasLive {
                run.state = .promoted
            }
            run.updatedAt = Date()
        }
    }

    public func discard(runID: UUID) async throws -> InstantRun {
        guard discardingRuns.insert(runID).inserted else {
            throw InstantRunError.workspaceFailed("이미 이 실행의 폐기 정리가 진행 중이에요.")
        }
        defer { discardingRuns.remove(runID) }

        let cancelledRun = try await cancelRun(runID: runID)

        if let activeProv = provisioningTasks.removeValue(forKey: runID) {
            for (_, task) in activeProv { task.cancel() }
            for (taskID, task) in activeProv {
                if let ws = try? await task.value, ws.mode != .shared {
                    uncommittedWorkspaces[runID, default: []].append((taskID, ws))
                }
            }
        }

        let latest = await store.run(runID) ?? cancelledRun
        var targets: [(taskID: String, workspace: InstantWorkspace)] = []
        var seen: Set<String> = []
        for task in latest.tasks {
            for dispatch in task.dispatches where dispatch.workspaceOwned && !dispatch.workspacePath.isEmpty {
                let key = "\(task.id):\(dispatch.workspacePath)"
                if seen.insert(key).inserted {
                    targets.append((task.id, InstantWorkspace(path: dispatch.workspacePath,
                                                              branchName: dispatch.branchName,
                                                              mode: task.workspaceMode)))
                }
            }
        }
        for orphan in uncommittedWorkspaces[runID] ?? [] {
            let key = "\(orphan.taskID):\(orphan.workspace.path)"
            if seen.insert(key).inserted {
                targets.append(orphan)
            }
        }

        for item in targets {
            try await provisioner.cleanup(runID: runID, taskID: item.taskID,
                                          workspace: item.workspace, rootFolder: latest.rootFolder)
            if var pending = uncommittedWorkspaces[runID] {
                pending.removeAll { $0.taskID == item.taskID && $0.workspace.path == item.workspace.path }
                uncommittedWorkspaces[runID] = pending.isEmpty ? nil : pending
            }
        }

        uncommittedWorkspaces.removeValue(forKey: runID)
        return try await store.mutate(runID) { run in
            for tIdx in run.tasks.indices {
                for dIdx in run.tasks[tIdx].dispatches.indices {
                    run.tasks[tIdx].dispatches[dIdx].workspaceOwned = false
                }
            }
            run.state = .discarded
            run.updatedAt = Date()
        }
    }

    public func waitUntilSettled(runID: UUID, timeoutSeconds: TimeInterval = 5.0) async throws -> InstantRun {
        let deadline = Deadline(seconds: max(0.1, timeoutSeconds))
        while true {
            guard let current = await store.run(runID) else { throw InstantRunError.runNotFound(runID) }
            let hasLive = current.tasks.contains { $0.status == .running || $0.status == .pending || $0.status == .ready }
            if !hasLive || current.state.isTerminal { return current }
            if deadline.remainingSeconds <= 0 { return current }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private func scheduleReady(runID: UUID) async throws -> InstantRun {
        while true {
            guard !discardingRuns.contains(runID),
                  let initialRun = await store.run(runID),
                  initialRun.state == .active else {
                return await store.run(runID) ?? InstantRun(objective: "", rootFolder: "")
            }
            let (updated, shouldContinue) = try await scheduleOneBatch(runID: runID, initialRun: initialRun)
            if !shouldContinue { return updated }
        }
    }

    private func scheduleOneBatch(runID: UUID, initialRun: InstantRun) async throws -> (InstantRun, Bool) {
        let prefix = "\(runID.uuidString):"
        let currentlyProvisioning = provisioning.filter { $0.hasPrefix(prefix) }.count
        let availableSlots = max(0, initialRun.maxConcurrency - initialRun.runningCount - currentlyProvisioning)
        guard availableSlots > 0 else { return (initialRun, false) }

        let candidates = InstantDAG.readyTasks(in: initialRun)
            .filter { !provisioning.contains(prefix + $0.id) }
            .prefix(availableSlots)
        guard !candidates.isEmpty else {
            let updated = try await store.mutate(runID) { run in
                Self.updateRunState(&run)
            }
            return (updated, false)
        }

        let claimed = Array(candidates)
        for task in claimed { provisioning.insert(prefix + task.id) }
        defer {
            for task in claimed { provisioning.remove(prefix + task.id) }
        }

        var prepared: [(task: InstantTask, result: Result<InstantWorkspace, Error>)] = []
        for candidate in claimed {
            if discardingRuns.contains(runID) { break }
            let provTask = Task<InstantWorkspace, Error> { [provisioner] in
                try await provisioner.prepare(runID: initialRun.id, taskID: candidate.id,
                                              mode: candidate.workspaceMode, rootFolder: initialRun.rootFolder)
            }
            provisioningTasks[runID, default: [:]][candidate.id] = provTask
            do {
                let ws = try await provTask.value
                if ws.mode != .shared {
                    uncommittedWorkspaces[runID, default: []].append((candidate.id, ws))
                }
                prepared.append((candidate, .success(ws)))
            } catch {
                prepared.append((candidate, .failure(error)))
            }
            provisioningTasks[runID]?.removeValue(forKey: candidate.id)
            if provisioningTasks[runID]?.isEmpty == true { provisioningTasks.removeValue(forKey: runID) }
        }

        struct ScheduleResult: Sendable {
            let launches: [(taskID: String, dispatchID: UUID, request: InstantWorkerRequest)]
            let committedPaths: Set<String>
            let orphanWorkspaces: [(taskID: String, workspace: InstantWorkspace, rootFolder: String)]
            let freedSlot: Bool
        }

        let isDiscarding = discardingRuns.contains(runID)
        let (updated, sched) = try await store.mutate(runID) { run -> ScheduleResult in
            var launches: [(String, UUID, InstantWorkerRequest)] = []
            var committed: Set<String> = []
            var orphans: [(String, InstantWorkspace, String)] = []
            var freedAny = false

            guard run.state == .active, !isDiscarding else {
                if !isDiscarding {
                    for item in prepared {
                        if case .success(let ws) = item.result, ws.mode != .shared {
                            orphans.append((item.task.id, ws, run.rootFolder))
                        }
                    }
                }
                return ScheduleResult(launches: [], committedPaths: [], orphanWorkspaces: orphans, freedSlot: false)
            }

            var liveRunning = run.runningCount
            for item in prepared {
                guard let idx = run.tasks.firstIndex(where: { $0.id == item.task.id }),
                      run.tasks[idx].status == .pending || run.tasks[idx].status == .ready else {
                    freedAny = true
                    if case .success(let ws) = item.result, ws.mode != .shared {
                        orphans.append((item.task.id, ws, run.rootFolder))
                    }
                    continue
                }
                switch item.result {
                case .failure(let error):
                    freedAny = true
                    run.tasks[idx].status = .failed
                    run.tasks[idx].dispatches.append(InstantDispatch(
                        taskID: item.task.id,
                        parentDispatchID: run.tasks[idx].parentDispatchID,
                        depth: item.task.depth,
                        workerKind: item.task.workerKind,
                        workspacePath: "",
                        workspaceOwned: false,
                        finishedAt: Date(),
                        report: InstantReport(outcome: .failed, summary: error.localizedDescription)
                    ))
                    Self.cancelBlockedDependents(in: &run)
                case .success(let workspace):
                    guard liveRunning < run.maxConcurrency else {
                        freedAny = true
                        if workspace.mode != .shared {
                            orphans.append((item.task.id, workspace, run.rootFolder))
                        }
                        continue
                    }
                    let dispatch = InstantDispatch(
                        taskID: item.task.id,
                        parentDispatchID: run.tasks[idx].parentDispatchID,
                        depth: item.task.depth,
                        workerKind: item.task.workerKind,
                        model: item.task.model,
                        effort: item.task.effort,
                        workspacePath: workspace.path,
                        branchName: workspace.branchName,
                        workspaceOwned: workspace.mode != .shared
                    )
                    run.tasks[idx].dispatches.append(dispatch)
                    run.tasks[idx].activeDispatchID = dispatch.id
                    run.tasks[idx].status = .running
                    liveRunning += 1
                    committed.insert("\(item.task.id):\(workspace.path)")
                    let req = Self.makeWorkerRequest(run: run, task: run.tasks[idx], dispatch: dispatch, endpointPath: endpointPath)
                    launches.append((item.task.id, dispatch.id, req))
                }
            }

            run.updatedAt = Date()
            Self.updateRunState(&run)
            return ScheduleResult(launches: launches, committedPaths: committed, orphanWorkspaces: orphans, freedSlot: freedAny)
        }

        if !sched.committedPaths.isEmpty, var pending = uncommittedWorkspaces[runID] {
            pending.removeAll { sched.committedPaths.contains("\($0.taskID):\($0.workspace.path)") }
            uncommittedWorkspaces[runID] = pending.isEmpty ? nil : pending
        }

        for orphan in sched.orphanWorkspaces {
            do {
                try await provisioner.cleanup(runID: runID, taskID: orphan.taskID,
                                              workspace: orphan.workspace, rootFolder: orphan.rootFolder)
                if var pending = uncommittedWorkspaces[runID] {
                    pending.removeAll { $0.taskID == orphan.taskID && $0.workspace.path == orphan.workspace.path }
                    uncommittedWorkspaces[runID] = pending.isEmpty ? nil : pending
                }
            } catch {}
        }

        for item in sched.launches {
            launchAsync(runID: updated.id, taskID: item.taskID, dispatchID: item.dispatchID) { [runner] in
                try await runner.launch(item.request)
            }
        }

        let shouldContinue = sched.freedSlot && updated.state == .active && !discardingRuns.contains(runID)
        return (updated, shouldContinue)
    }

    private static func makeWorkerRequest(run: InstantRun, task: InstantTask, dispatch: InstantDispatch,
                                          endpointPath: String?) -> InstantWorkerRequest {
        InstantWorkerRequest(
            runID: run.id,
            taskID: task.id,
            dispatchID: dispatch.id,
            depth: dispatch.depth,
            workerKind: dispatch.workerKind,
            model: dispatch.model,
            effort: dispatch.effort,
            workspacePath: dispatch.workspacePath,
            workspaceMode: task.workspaceMode,
            preamble: InstantDAG.workerPreamble(run: run, task: task, dispatch: dispatch),
            environment: InstantDAG.workerEnvironment(run: run, task: task, dispatch: dispatch, endpointPath: endpointPath)
        )
    }

    private func launchAsync(runID: UUID, taskID: String, dispatchID: UUID,
                             work: @escaping @Sendable () async throws -> InstantWorkerOutcome) {
        let handle = Task { [weak self] in
            do {
                let outcome = try await work()
                guard !Task.isCancelled, let self else { return }
                _ = try? await self.recordDone(runID: runID, taskID: taskID, dispatchID: dispatchID,
                                               report: outcome.report, sessionID: outcome.sessionID)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                let report = InstantReport(outcome: .failed, summary: error.localizedDescription)
                _ = try? await self.recordDone(runID: runID, taskID: taskID, dispatchID: dispatchID, report: report)
            }
        }
        inFlight[dispatchID] = handle
    }

    private static func cancelBlockedDependents(in run: inout InstantRun) {
        while true {
            let blocked = InstantDAG.tasksBlockedByFailedDependency(in: run)
            guard !blocked.isEmpty else { break }
            let blockedSet = Set(blocked)
            for idx in run.tasks.indices where blockedSet.contains(run.tasks[idx].id) {
                run.tasks[idx].status = .cancelled
            }
        }
    }

    private static func updateRunState(_ run: inout InstantRun) {
        guard run.state == .active else { return }
        let statuses = run.tasks.map(\.status)
        let hasLive = statuses.contains { $0 == .pending || $0 == .ready || $0 == .running || $0 == .waiting }
        guard !hasLive else { return }
        if statuses.contains(.failed) {
            run.state = .failed
        } else if statuses.allSatisfy({ $0 == .cancelled }) {
            run.state = .cancelled
        } else if !run.promotions.isEmpty {
            run.state = .promoted
        } else {
            run.state = .completed
        }
    }
}
