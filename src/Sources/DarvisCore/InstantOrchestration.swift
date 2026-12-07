import Foundation

public enum InstantWorkerKind: String, Codable, Sendable, CaseIterable, Equatable {
    case claude
    case codex
    case agy

    public var label: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .agy: "Antigravity"
        }
    }
}

public enum InstantWorkspaceMode: String, Codable, Sendable, CaseIterable, Equatable {
    case scratch
    case worktree
    case shared
}

public enum InstantTaskStatus: String, Codable, Sendable, CaseIterable, Equatable {
    case pending
    case ready
    case running
    case waiting
    case hibernated
    case succeeded
    case failed
    case cancelled

    public var isTerminal: Bool {
        self == .succeeded || self == .failed || self == .cancelled
    }

    public var isActive: Bool {
        self == .running || self == .waiting
    }

    public var label: String {
        switch self {
        case .pending: "대기"
        case .ready: "준비됨"
        case .running: "일하는 중"
        case .waiting: "답 기다림"
        case .hibernated: "절전(재개 가능)"
        case .succeeded: "완료"
        case .failed: "실패"
        case .cancelled: "중단됨"
        }
    }
}

public enum InstantRunState: String, Codable, Sendable, CaseIterable, Equatable {
    case active
    case paused
    case completed
    case failed
    case cancelled
    case promoted
    case discarded

    public var isTerminal: Bool {
        self == .completed || self == .failed || self == .cancelled || self == .promoted || self == .discarded
    }
}

public enum InstantOutcome: String, Codable, Sendable, CaseIterable, Equatable {
    case succeeded
    case failed
    case blocked
}

public struct InstantReport: Codable, Sendable, Equatable {
    public var outcome: InstantOutcome
    public var summary: String
    public var filesModified: [String]
    public var artifacts: [String]
    public var recordedAt: Date

    public static let maxSummaryCharacters = 600
    public static let maxFiles = 30

    public init(outcome: InstantOutcome, summary: String, filesModified: [String] = [], artifacts: [String] = [], recordedAt: Date = Date()) {
        self.outcome = outcome
        let scrubbed = SecretText.scrub(summary).trimmingCharacters(in: .whitespacesAndNewlines)
        self.summary = String(scrubbed.prefix(Self.maxSummaryCharacters))
        self.filesModified = Self.sanitizePaths(filesModified)
        self.artifacts = Self.sanitizePaths(artifacts)
        self.recordedAt = recordedAt
    }

    private static func sanitizePaths(_ raw: [String]) -> [String] {
        var seen: Set<String> = []
        var clean: [String] = []
        for item in raw {
            let trimmed = SecretText.scrub(item).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 300,
                  trimmed.rangeOfCharacter(from: .controlCharacters) == nil,
                  seen.insert(trimmed).inserted else { continue }
            clean.append(trimmed)
            if clean.count >= maxFiles { break }
        }
        return clean
    }
}

public struct InstantDispatch: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let taskID: String
    public let parentDispatchID: UUID?
    public let depth: Int
    public let workerKind: InstantWorkerKind
    public let model: String?
    public let effort: String?
    public var sessionID: String?
    public let workspacePath: String
    public let branchName: String?
    public var workspaceOwned: Bool
    public let startedAt: Date
    public var finishedAt: Date?
    public var hibernatedAt: Date?
    public var report: InstantReport?

    public init(id: UUID = UUID(), taskID: String, parentDispatchID: UUID? = nil, depth: Int = 0,
                workerKind: InstantWorkerKind, model: String? = nil, effort: String? = nil,
                sessionID: String? = nil, workspacePath: String, branchName: String? = nil,
                workspaceOwned: Bool = false,
                startedAt: Date = Date(), finishedAt: Date? = nil, hibernatedAt: Date? = nil,
                report: InstantReport? = nil) {
        self.id = id
        self.taskID = taskID
        self.parentDispatchID = parentDispatchID
        self.depth = depth
        self.workerKind = workerKind
        self.model = model
        self.effort = effort
        self.sessionID = sessionID
        self.workspacePath = workspacePath
        self.branchName = branchName
        self.workspaceOwned = workspaceOwned
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.hibernatedAt = hibernatedAt
        self.report = report
    }

    private enum CodingKeys: String, CodingKey {
        case id, taskID, parentDispatchID, depth, workerKind, model, effort, sessionID
        case workspacePath, branchName, workspaceOwned, startedAt, finishedAt, hibernatedAt, report
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        taskID = try c.decode(String.self, forKey: .taskID)
        parentDispatchID = try c.decodeIfPresent(UUID.self, forKey: .parentDispatchID)
        depth = try c.decode(Int.self, forKey: .depth)
        workerKind = try c.decode(InstantWorkerKind.self, forKey: .workerKind)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        effort = try c.decodeIfPresent(String.self, forKey: .effort)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
        workspacePath = try c.decode(String.self, forKey: .workspacePath)
        branchName = try c.decodeIfPresent(String.self, forKey: .branchName)
        workspaceOwned = try c.decodeIfPresent(Bool.self, forKey: .workspaceOwned) ?? false
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        hibernatedAt = try c.decodeIfPresent(Date.self, forKey: .hibernatedAt)
        report = try c.decodeIfPresent(InstantReport.self, forKey: .report)
    }
}

public struct InstantTask: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var title: String
    public var spec: String
    public var dependencies: [String]
    public var status: InstantTaskStatus
    public var workerKind: InstantWorkerKind
    public var model: String?
    public var effort: String?
    public var workspaceMode: InstantWorkspaceMode
    public var parentTaskID: String?
    public var parentDispatchID: UUID?
    public var depth: Int
    public var activeDispatchID: UUID?
    public var dispatches: [InstantDispatch]

    public init(id: String, title: String, spec: String, dependencies: [String] = [],
                status: InstantTaskStatus = .pending, workerKind: InstantWorkerKind = .claude,
                model: String? = nil, effort: String? = nil, workspaceMode: InstantWorkspaceMode = .scratch,
                parentTaskID: String? = nil, parentDispatchID: UUID? = nil, depth: Int = 0,
                activeDispatchID: UUID? = nil, dispatches: [InstantDispatch] = []) {
        self.id = id
        self.title = title
        self.spec = spec
        self.dependencies = dependencies
        self.status = status
        self.workerKind = workerKind
        self.model = model
        self.effort = effort
        self.workspaceMode = workspaceMode
        self.parentTaskID = parentTaskID
        self.parentDispatchID = parentDispatchID
        self.depth = depth
        self.activeDispatchID = activeDispatchID
        self.dispatches = dispatches
    }

    public var latestDispatch: InstantDispatch? { dispatches.last }
}

public struct InstantPromotion: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, Equatable {
        case pullRequest = "pull_request"
        case dasksCard = "dasks_card"
    }

    public let kind: Kind
    public let target: String
    public let promotedAt: Date
    public let sourceTaskIDs: [String]

    public init(kind: Kind, target: String, promotedAt: Date = Date(), sourceTaskIDs: [String]) {
        self.kind = kind
        self.target = target
        self.promotedAt = promotedAt
        self.sourceTaskIDs = sourceTaskIDs
    }
}

public struct InstantArtifact: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Equatable {
        case htmlMockup = "html_mockup"
        case image
        case codeDiff = "code_diff"
        case report

        var sortRank: Int {
            switch self {
            case .htmlMockup: 0
            case .image: 1
            case .codeDiff: 2
            case .report: 3
            }
        }
    }

    public let id: String
    public let runID: UUID
    public let taskID: String
    public let title: String
    public let kind: Kind
    public let path: String
    public let summary: String

    public init(id: String, runID: UUID, taskID: String, title: String, kind: Kind, path: String, summary: String) {
        self.id = id
        self.runID = runID
        self.taskID = taskID
        self.title = title
        self.kind = kind
        self.path = path
        self.summary = summary
    }
}

public struct InstantRun: Codable, Sendable, Equatable, Identifiable {
    public static let defaultMaxDepth = 3
    public static let hardMaxDepth = 4
    public static let defaultMaxConcurrency = 3
    public static let hardMaxConcurrency = 6
    public static let maxTasksPerRun = 24

    public let id: UUID
    public var objective: String
    public var rootFolder: String
    public let createdAt: Date
    public var updatedAt: Date
    public var state: InstantRunState
    public let maxDepth: Int
    public let maxConcurrency: Int
    public var tasks: [InstantTask]
    public var promotions: [InstantPromotion]

    public init(id: UUID = UUID(), objective: String, rootFolder: String, createdAt: Date = Date(),
                updatedAt: Date = Date(), state: InstantRunState = .active,
                maxDepth: Int = defaultMaxDepth, maxConcurrency: Int = defaultMaxConcurrency,
                tasks: [InstantTask] = [], promotions: [InstantPromotion] = []) {
        self.id = id
        self.objective = objective
        self.rootFolder = rootFolder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.state = state
        self.maxDepth = min(max(maxDepth, 1), Self.hardMaxDepth)
        self.maxConcurrency = min(max(maxConcurrency, 1), Self.hardMaxConcurrency)
        self.tasks = tasks
        self.promotions = promotions
    }

    public var runningCount: Int {
        tasks.filter { $0.status == .running }.count
    }

    public func task(_ id: String) -> InstantTask? {
        tasks.first { $0.id == id }
    }
}

public enum InstantRunError: LocalizedError, Equatable, Sendable {
    case emptyObjective
    case emptyTasks
    case tooManyTasks(Int)
    case invalidTaskID(String)
    case duplicateTaskID(String)
    case unknownDependency(task: String, dependency: String)
    case cycleDetected(String)
    case maxDepthExceeded(depth: Int, maxDepth: Int)
    case secretDetected
    case runNotFound(UUID)
    case taskNotFound(String)
    case runNotActive(InstantRunState)
    case invalidTaskState(task: String, status: InstantTaskStatus)
    case concurrencyLimitReached(Int)
    case noSessionToResume(String)
    case workspaceFailed(String)
    case promotionTargetInvalid(String)
    case runCapacityReached(Int)

    public var errorDescription: String? {
        switch self {
        case .emptyObjective: "실행 목표가 비어 있어요."
        case .emptyTasks: "실행할 작업이 하나 이상 필요해요."
        case .tooManyTasks(let count): "작업이 너무 많아요(\(count)개, 최대 \(InstantRun.maxTasksPerRun)개)."
        case .invalidTaskID(let id): "작업 ID 형식이 올바르지 않아요: \(id)"
        case .duplicateTaskID(let id): "중복된 작업 ID예요: \(id)"
        case .unknownDependency(let task, let dep): "'\(task)' 작업의 선행 작업 '\(dep)'을(를) 찾을 수 없어요."
        case .cycleDetected(let id): "작업 의존성에 순환이 있어요(\(id))."
        case .maxDepthExceeded(let depth, let max): "하위 작업 깊이 한도(\(max))를 넘었어요(요청: \(depth))."
        case .secretDetected: "비밀번호나 인증키로 보이는 내용은 실행 스펙에 넣지 않아요."
        case .runNotFound(let id): "즉시 실행을 찾지 못했어요: \(id.uuidString)"
        case .taskNotFound(let id): "작업을 찾지 못했어요: \(id)"
        case .runNotActive(let state): "이미 종료된 실행이에요(\(state.rawValue))."
        case .invalidTaskState(let id, let status): "'\(id)' 작업은 현재 상태(\(status.label))에서 요청을 수행할 수 없어요."
        case .concurrencyLimitReached(let max): "동시 실행 한도(\(max)개)에 도달해 지금 재개할 수 없어요."
        case .noSessionToResume(let id): "재개할 세션이 없는 작업이에요: \(id)"
        case .workspaceFailed(let why): "작업 공간을 준비하거나 정리하지 못했어요: \(why)"
        case .promotionTargetInvalid(let why): "승격 대상 작업이 올바르지 않아요: \(why)"
        case .runCapacityReached(let max): "보관 중인 즉시 실행이 최대치(\(max)개)에 도달했어요. 완료된 실행을 폐기한 뒤 다시 시도해 주세요."
        }
    }
}

public enum InstantDAG {
    public static func containsSecret(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return SecretText.containsCredentials(text) || SecretText.Strict.trips(text)
    }

    public static func isValidTaskID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64, id != ".", id != "..", !id.hasPrefix("-") else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
            || (scalar.value >= 0x41 && scalar.value <= 0x5A)
            || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            || scalar == "-" || scalar == "_" || scalar == "."
        }
    }

    public static func validate(objective: String, tasks: [InstantTask], maxDepth: Int, rootFolder: String = "") throws {
        let trimmedObj = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedObj.isEmpty else { throw InstantRunError.emptyObjective }
        guard !containsSecret(trimmedObj), !containsSecret(rootFolder) else { throw InstantRunError.secretDetected }
        guard !tasks.isEmpty else { throw InstantRunError.emptyTasks }
        guard tasks.count <= InstantRun.maxTasksPerRun else { throw InstantRunError.tooManyTasks(tasks.count) }
        guard maxDepth >= 1, maxDepth <= InstantRun.hardMaxDepth else {
            throw InstantRunError.maxDepthExceeded(depth: maxDepth, maxDepth: InstantRun.hardMaxDepth)
        }

        let depthCap = maxDepth
        var byID: [String: InstantTask] = [:]
        var seenLowercased: Set<String> = []
        for task in tasks {
            guard isValidTaskID(task.id) else { throw InstantRunError.invalidTaskID(task.id) }
            guard byID[task.id] == nil, seenLowercased.insert(task.id.lowercased()).inserted else {
                throw InstantRunError.duplicateTaskID(task.id)
            }
            guard task.depth >= 0, task.depth <= depthCap else {
                throw InstantRunError.maxDepthExceeded(depth: task.depth, maxDepth: depthCap)
            }
            if containsSecret(task.id) || containsSecret(task.title) || containsSecret(task.spec)
                || containsSecret(task.model ?? "") || containsSecret(task.effort ?? "") {
                throw InstantRunError.secretDetected
            }
            byID[task.id] = task
        }

        for task in tasks {
            if let parentID = task.parentTaskID {
                guard let parent = byID[parentID] else {
                    throw InstantRunError.unknownDependency(task: task.id, dependency: parentID)
                }
                guard task.depth == parent.depth + 1 else {
                    throw InstantRunError.maxDepthExceeded(depth: task.depth, maxDepth: depthCap)
                }
                var cursor: String? = parentID
                var visited: Set<String> = [task.id]
                while let curr = cursor {
                    guard visited.insert(curr).inserted else { throw InstantRunError.cycleDetected(curr) }
                    cursor = byID[curr]?.parentTaskID
                }
            } else if task.depth != 0 {
                throw InstantRunError.maxDepthExceeded(depth: task.depth, maxDepth: depthCap)
            }

            for dep in task.dependencies {
                if dep == task.id { throw InstantRunError.cycleDetected(task.id) }
                guard byID[dep] != nil else { throw InstantRunError.unknownDependency(task: task.id, dependency: dep) }
            }
        }

        var color: [String: Int] = [:]
        func visit(_ id: String) throws {
            color[id] = 1
            for dep in byID[id]?.dependencies ?? [] {
                switch color[dep] ?? 0 {
                case 1: throw InstantRunError.cycleDetected(dep)
                case 0: try visit(dep)
                default: break
                }
            }
            color[id] = 2
        }
        for task in tasks where (color[task.id] ?? 0) == 0 {
            try visit(task.id)
        }
    }

    public static func readyTasks(in run: InstantRun) -> [InstantTask] {
        let statuses = Dictionary(uniqueKeysWithValues: run.tasks.map { ($0.id, $0.status) })
        return run.tasks.filter { task in
            (task.status == .pending || task.status == .ready)
            && task.dependencies.allSatisfy { statuses[$0] == .succeeded || statuses[$0] == .hibernated }
        }
    }

    public static func tasksBlockedByFailedDependency(in run: InstantRun) -> [String] {
        let statuses = Dictionary(uniqueKeysWithValues: run.tasks.map { ($0.id, $0.status) })
        return run.tasks.compactMap { task in
            guard task.status == .pending || task.status == .ready else { return nil }
            let upstreamFailed = task.dependencies.contains { statuses[$0] == .failed || statuses[$0] == .cancelled }
            return upstreamFailed ? task.id : nil
        }
    }

    public static func descendantTaskIDs(of rootTaskID: String, in run: InstantRun) -> Set<String> {
        var result: Set<String> = []
        var frontier: [String] = [rootTaskID]
        while let current = frontier.popLast() {
            for task in run.tasks where task.parentTaskID == current && !result.contains(task.id) {
                result.insert(task.id)
                frontier.append(task.id)
            }
        }
        return result
    }

    public static func workerEnvironment(run: InstantRun, task: InstantTask, dispatch: InstantDispatch,
                                         endpointPath: String? = nil) -> [String: String] {
        var env: [String: String] = [
            "DARVIS_RUN_ID": run.id.uuidString,
            "DARVIS_TASK_ID": task.id,
            "DARVIS_DISPATCH_ID": dispatch.id.uuidString,
            "DARVIS_DEPTH": String(dispatch.depth),
            "DARVIS_MAX_DEPTH": String(run.maxDepth),
            "DARVIS_WORKSPACE": dispatch.workspacePath,
            "DARVIS_TRACK": "instant",
        ]
        if let endpointPath, !endpointPath.isEmpty {
            env["DARVIS_AGENT_ENDPOINT"] = endpointPath
        }
        return env
    }

    public static func workerPreamble(run: InstantRun, task: InstantTask, dispatch: InstantDispatch) -> String {
        """
        [Darvis Instant Track — 0-queue fast run, separate from Dasks]
        Run: \(run.id.uuidString) | Task: \(task.id) (\(task.title)) | Depth: \(dispatch.depth)/\(run.maxDepth)
        Workspace: \(dispatch.workspacePath)
        Objective: \(run.objective)

        Contract:
        - Work strictly inside the assigned Workspace folder. New or modified files inside Workspace are automatically collected as Canvas deliverables.
        - Before an irreversible or high-impact decision, ask via:
          darvis-agent-hook decide --id "\(task.id)-d1" --title "<short title>" --why "<reason>"
        - When finished, return a concise 1–2 line summary (optionally ending with a JSON block {"summary":"...","files_modified":["relative/path"]}).

        Task Spec:
        \(task.spec)
        """
    }

    public static func confinedArtifactPath(_ rawPath: String, within workspace: String) -> (fullPath: String, relativePath: String)? {
        let trimmedBase = workspace.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRaw = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBase.isEmpty, !trimmedRaw.isEmpty else { return nil }
        guard !trimmedRaw.split(separator: "/").contains("..") else { return nil }

        let baseResolved = URL(fileURLWithPath: trimmedBase, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        let basePrefix = baseResolved.hasSuffix("/") ? baseResolved : baseResolved + "/"

        let candidateURL: URL
        if trimmedRaw.hasPrefix("/") {
            candidateURL = URL(fileURLWithPath: trimmedRaw).standardizedFileURL.resolvingSymlinksInPath()
        } else {
            candidateURL = URL(fileURLWithPath: baseResolved, isDirectory: true)
                .appendingPathComponent(trimmedRaw).standardizedFileURL.resolvingSymlinksInPath()
        }
        let resolved = candidateURL.path
        guard resolved.hasPrefix(basePrefix) else { return nil }
        let relative = String(resolved.dropFirst(basePrefix.count))
        guard !relative.isEmpty, !relative.split(separator: "/").contains("..") else { return nil }
        return (resolved, relative)
    }

    public static func deliverableArtifacts(in run: InstantRun) -> [InstantArtifact] {
        guard run.state != .discarded else { return [] }
        var indexed: [(order: Int, item: InstantArtifact)] = []
        var nextOrder = 0
        for task in run.tasks {
            guard let report = task.latestDispatch?.report, report.outcome == .succeeded else { continue }
            let workspace = task.latestDispatch?.workspacePath ?? ""
            guard !workspace.isEmpty else { continue }
            let allPaths = report.artifacts + report.filesModified
            var seenFull: Set<String> = []
            var addedForTask = 0
            for rawPath in allPaths {
                guard let (fullPath, relativePath) = confinedArtifactPath(rawPath, within: workspace),
                      seenFull.insert(fullPath).inserted else { continue }
                let ext = (relativePath as NSString).pathExtension.lowercased()
                let kind: InstantArtifact.Kind
                if ext == "html" || ext == "htm" {
                    kind = .htmlMockup
                } else if ["png", "jpg", "jpeg", "webp", "svg"].contains(ext) {
                    kind = .image
                } else {
                    kind = .codeDiff
                }
                let artifact = InstantArtifact(
                    id: "\(run.id.uuidString):\(task.id):\(relativePath)",
                    runID: run.id,
                    taskID: task.id,
                    title: "\(task.title) · \((relativePath as NSString).lastPathComponent)",
                    kind: kind,
                    path: fullPath,
                    summary: report.summary
                )
                indexed.append((nextOrder, artifact))
                nextOrder += 1
                addedForTask += 1
            }
            if allPaths.isEmpty || addedForTask == 0 {
                let artifact = InstantArtifact(
                    id: "\(run.id.uuidString):\(task.id):report",
                    runID: run.id,
                    taskID: task.id,
                    title: task.title,
                    kind: .report,
                    path: workspace,
                    summary: report.summary
                )
                indexed.append((nextOrder, artifact))
                nextOrder += 1
            }
        }
        return indexed.sorted { lhs, rhs in
            if lhs.item.kind.sortRank != rhs.item.kind.sortRank {
                return lhs.item.kind.sortRank < rhs.item.kind.sortRank
            }
            return lhs.order < rhs.order
        }.map(\.item)
    }

    public static func formatStatus(_ run: InstantRun) -> String {
        var lines = ["즉시 실행 [\(run.id.uuidString)] (\(run.state.rawValue)) — \(run.objective)"]
        for task in run.tasks {
            let summary = task.latestDispatch?.report?.summary
            let suffix = summary.map { " — \($0)" } ?? ""
            let sessionMark = (task.status == .hibernated || task.status == .succeeded) && task.latestDispatch?.sessionID != nil ? " [재개 가능]" : ""
            lines.append("- \(task.id) (\(task.workerKind.label), \(task.status.label)\(sessionMark)): \(task.title)\(suffix)")
        }
        let artifacts = deliverableArtifacts(in: run)
        if !artifacts.isEmpty {
            lines.append("결과물 \(artifacts.count)개: " + artifacts.prefix(6).map(\.title).joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }
}
