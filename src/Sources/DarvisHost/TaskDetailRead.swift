import Foundation
import DarvisCore

public enum TaskDetailRead {
    static let gitTimeout: TimeInterval = 2
    static let readTimeout: TimeInterval = 4
    static let mergeTimeout: TimeInterval = 5
    static let recheckTimeout: TimeInterval = 3
    static let laneTimeout: TimeInterval = 3

    public struct Tools: Sendable {
        public var gh: String?
        public var run: ChildProcess.Run
        public init(gh: String?, run: @escaping ChildProcess.Run) { self.gh = gh; self.run = run }
        public static var live: Tools { Tools(gh: GitHubCLI.locateGH(), run: { await ChildProcess.executeLocal($0, timeout: $1) }) }
    }

    public struct Branch: Equatable, Sendable {
        public let repo: String
        public let name: String
    }

    public static func eligible(_ task: TaskRecord) -> Bool { task.kind.isCodingAgent && task.agentConversation != true }

    public static func links(of task: TaskRecord, in tasks: [TaskRecord]) -> [TaskPRFollow.Target] {
        let keyOf = TaskPRFollow.workerKeys(in: tasks)
        let key = keyOf(task)
        let thread = tasks.filter { $0.kind == task.kind && keyOf($0) == key }.sorted { $0.createdAt > $1.createdAt }
        var found: [TaskPRFollow.Target] = []
        func add(_ target: TaskPRFollow.Target) { if !found.contains(target) { found.append(target) } }
        for turn in thread { TaskPRFollow.links(in: turn.prompt + "\n" + (turn.brief?.original ?? "")).forEach(add) }
        for turn in thread { [turn.result, turn.narration, turn.progress].compactMap { $0 }.flatMap(TaskPRFollow.links(in:)).forEach(add) }
        return Array(found.prefix(TaskPRFollow.perWorker))
    }

    public static func branch(of task: TaskRecord, tools: Tools) async -> Branch? {
        let recorded = task.buildStart.flatMap { start in start.branch.map { (start.directory, $0) } }
        let folder: String, name: String
        if let recorded {
            folder = recorded.0; name = recorded.1
        } else if !task.status.isTerminal, let path = task.projectPath, !path.isEmpty,
                  let current = AgentBranch.badge(await git(path, ["branch", "--show-current"], tools: tools)) {
            folder = path; name = current
        } else { return nil }
        var origin = await git(folder, ["remote", "get-url", "origin"], tools: tools)
        if origin == nil, let path = task.projectPath, !path.isEmpty, path != folder {
            origin = await git(path, ["remote", "get-url", "origin"], tools: tools)
        }
        guard let repo = origin.flatMap(AgentPRReturn.githubRepo(remote:)) else { return nil }
        return Branch(repo: repo.lowercased(), name: name)
    }

    static func git(_ folder: String, _ arguments: [String], tools: Tools) async -> String? {
        let command = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", folder] + arguments,
                                           environment: GitHubCLI.commandEnvironment(), input: Data())
        let result = await tools.run(command, gitTimeout)
        let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.status == 0 && !output.isEmpty ? output : nil
    }

    enum BranchPR: Equatable { case number(Int), none, failed }

    static func branchPR(_ branch: Branch, gh: String, tools: Tools) async -> BranchPR {
        let result = await tools.run(GitHubCLI.command(gh, ["pr", "list", "--repo", GitHubCLI.onGitHub(branch.repo), "--head", branch.name, "--state", "all",
                                                            "--limit", "30", "--json", "number,state,headRefName,isCrossRepository"]), readTimeout)
        guard result.status == 0, let start = result.output.firstIndex(of: "["),
              let items = try? JSONSerialization.jsonObject(with: Data(result.output[start...].utf8)) as? [Any] else { return .failed }
        var candidates: [(number: Int, open: Bool)] = []
        for item in items {
            guard let entry = item as? [String: Any], let number = entry["number"] as? Int, let state = entry["state"] as? String,
                  let head = entry["headRefName"] as? String, let cross = entry["isCrossRepository"] as? Bool else { return .failed }
            if head == branch.name, !cross { candidates.append((number, state == "OPEN")) }
        }
        let newest = candidates.sorted { $0.number > $1.number }
        guard let pick = newest.first(where: \.open) ?? newest.first else { return .none }
        return .number(pick.number)
    }

    static func view(_ target: TaskPRFollow.Target, gh: String, tools: Tools, timeout: TimeInterval = readTimeout) async -> TaskPRRead? {
        let result = await tools.run(GitHubCLI.command(gh, ["pr", "view", String(target.number), "--repo", GitHubCLI.onGitHub(target.repo),
                                                            "--json", TaskPRRead.viewFields]), timeout)
        guard result.status == 0 else { return nil }
        return TaskPRRead.parse(result.output, repo: target.repo, number: target.number)
    }

    public static func detail(_ id: UUID, tasks: [TaskRecord], tools: Tools = .live) async throws -> TaskDetail {
        guard let task = tasks.first(where: { $0.id == id }), eligible(task) else { throw DarvisError.unsupported(TaskMergeRule.Reason.noTask) }
        let shown = PhoneTaskFilter.record(task)
        var detail = TaskDetail(taskID: id, steps: shown.steps ?? [], stepSummary: shown.stepSummary, agentPlan: shown.agentPlan)
        var targets = links(of: task, in: tasks)
        guard let gh = tools.gh else {
            detail.prs = targets.map { .unavailable(repo: $0.repo, number: $0.number) }
            detail.branchUnavailable = await branch(of: task, tools: tools) != nil ? true : nil
            return detail
        }
        if let branch = await branch(of: task, tools: tools) {
            switch await branchPR(branch, gh: gh, tools: tools) {
            case .number(let number):
                let target = TaskPRFollow.Target(repo: branch.repo, number: number)
                if !targets.contains(target) { targets.append(target) }
            case .failed: detail.branchUnavailable = true
            case .none: break
            }
        }
        let reads = await withTaskGroup(of: (Int, TaskPRRead?).self) { group in
            for (index, target) in targets.enumerated() { group.addTask { (index, await view(target, gh: gh, tools: tools)) } }
            var reads: [Int: TaskPRRead] = [:]
            for await (index, read) in group { reads[index] = read }
            return reads
        }
        let failedLanes = await withTaskGroup(of: (Int, [TaskCILane]?).self) { group in
            for (index, read) in reads where read.repo == TaskCIRerunRule.repo && read.macJob?.check == .failed {
                group.addTask { (index, await ciLanes(read, gh: gh, tools: tools)) }
            }
            var lanes: [Int: [TaskCILane]] = [:]
            for await (index, read) in group { lanes[index] = read }
            return lanes
        }
        detail.prs = targets.enumerated().map { index, target in
            guard let read = reads[index] else { return .unavailable(repo: target.repo, number: target.number) }
            var pr = read.detail
            if let lanes = read.lanes(failedLanes: failedLanes[index]) { pr.lanes = lanes.lanes; pr.ciFailed = lanes.failed }
            return pr
        }
        return detail
    }

    private static let laneCache = LaneCache()
    final class LaneCache: @unchecked Sendable {
        private let lock = NSLock()
        private var lanes: [Int: [TaskCILane]] = [:]
        func get(_ job: Int) -> [TaskCILane]? { lock.withLock { lanes[job] } }
        func set(_ job: Int, _ value: [TaskCILane]) { lock.withLock { if lanes.count > 200 { lanes = [:] }; lanes[job] = value } }
    }

    static func ciLanes(_ read: TaskPRRead, gh: String, tools: Tools) async -> [TaskCILane]? {
        guard let job = read.macJob?.jobID else { return nil }
        if let cached = laneCache.get(job) { return cached }
        let annotations = await tools.run(GitHubCLI.command(gh, GitHubCLI.apiArguments("repos/\(TaskCIRerunRule.repo)/check-runs/\(job)/annotations?per_page=100")),
                                          laneTimeout)
        guard annotations.status == 0, let start = annotations.output.firstIndex(of: "["),
              let items = try? JSONSerialization.jsonObject(with: Data(annotations.output[start...].utf8)) as? [Any] else { return nil }
        let messages = items.compactMap { ($0 as? [String: Any])?["message"] as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var lanes = TaskCILanes.parse(messages)
        if TaskCILanes.needsLaneLists(messages) {
            let file = await tools.run(GitHubCLI.command(gh, GitHubCLI.apiArguments("repos/\(TaskCIRerunRule.repo)/contents/.github/workflows/\(TaskCIRerunRule.workflow)?ref=\(read.headSHA)",
                                                                                     accept: "application/vnd.github.raw+json")), laneTimeout)
            if file.status == 0, let mapped = TaskCILanes.parse(messages, laneOf: TaskCILanes.laneLists(file.output)) { lanes = mapped }
        }
        guard let lanes else { return nil }
        laneCache.set(job, lanes)
        return lanes
    }

    private static let reruns = RerunGate()
    final class RerunGate: @unchecked Sendable {
        private let lock = NSLock()
        private var running: Set<String> = []
        func enter(_ key: String) -> Bool { lock.withLock { running.insert(key).inserted } }
        func leave(_ key: String) { _ = lock.withLock { running.remove(key) } }
    }

    public static func rerunCI(taskID: UUID, repo: String, number: Int, head: String, tasks: [TaskRecord],
                               tools: Tools = .live) async -> TaskCIRerunOutcome {
        typealias Reason = TaskMergeRule.Reason
        guard let task = tasks.first(where: { $0.id == taskID }), eligible(task) else { return .refused(Reason.noTask) }
        let target = TaskPRFollow.Target(repo: repo, number: number)
        guard target.repo == TaskCIRerunRule.repo else { return .refused(TaskCIRerunRule.Reason.notDarvis) }
        guard number > 0 else { return .refused(Reason.notTaskPR) }
        guard TaskMergeRule.isSHA(head) else { return .refused(Reason.headMoved) }
        guard let gh = tools.gh else { return .refused(Reason.ghMissing) }
        let named = links(of: task, in: tasks).contains(target)
        let branch = named ? nil : await branch(of: task, tools: tools)
        guard named || branch?.repo == target.repo else { return .refused(Reason.notTaskPR) }
        let key = "\(target.repo)#\(number)"
        guard reruns.enter(key) else { return .refused(TaskCIRerunRule.Reason.running) }
        defer { reruns.leave(key) }
        let list = await tools.run(GitHubCLI.command(gh, ["run", "list", "--repo", GitHubCLI.onGitHub(target.repo), "--workflow", TaskCIRerunRule.workflow,
                                                          "--commit", head, "--limit", "20", "--json", "databaseId,headSha,status,conclusion"]), readTimeout)
        guard list.status == 0, let start = list.output.firstIndex(of: "["),
              let items = try? JSONSerialization.jsonObject(with: Data(list.output[start...].utf8)) as? [Any] else { return .refused(Reason.unreadable) }
        var latest: (id: Int, status: String, conclusion: String)?
        for item in items {
            guard let entry = item as? [String: Any], let id = entry["databaseId"] as? Int, let sha = entry["headSha"] as? String,
                  let status = entry["status"] as? String else { return .refused(Reason.unreadable) }
            guard sha == head else { continue }
            if latest.map({ id > $0.id }) ?? true { latest = (id, status, entry["conclusion"] as? String ?? "") }
        }
        guard let run = latest else { return .refused(TaskCIRerunRule.Reason.noRun) }
        guard run.status.lowercased() == "completed" else { return .refused(TaskCIRerunRule.Reason.running) }
        guard !["success", "neutral", "skipped"].contains(run.conclusion.lowercased()) else { return .refused(TaskCIRerunRule.Reason.notFailed) }
        guard let read = await view(target, gh: gh, tools: tools) else { return .refused(Reason.unreadable) }
        guard named || (read.headRefName == branch?.name && !read.isCrossRepository) else { return .refused(Reason.notTaskPR) }
        guard read.state == "OPEN" else { return .refused(Reason.notOpen) }
        guard read.headSHA == head else { return .refused(Reason.headMoved) }
        let rerun = await tools.run(GitHubCLI.command(gh, GitHubCLI.rerunArguments(repo: target.repo, run: run.id)), mergeTimeout)
        if rerun.status == 0 { return .started }
        if rerun.status == -1 { return .unconfirmed }
        return .refused(refusal(rerun.output))
    }

    public static func merge(taskID: UUID, repo: String, number: Int, head: String, tasks: [TaskRecord],
                             tools: Tools = .live) async -> TaskMergeOutcome {
        typealias Reason = TaskMergeRule.Reason
        guard let task = tasks.first(where: { $0.id == taskID }), eligible(task) else { return .refused(Reason.noTask) }
        let target = TaskPRFollow.Target(repo: repo, number: number)
        guard TaskMergeRule.isRepo(target.repo), number > 0 else { return .refused(Reason.notTaskPR) }
        guard TaskMergeRule.isSHA(head) else { return .refused(Reason.headMoved) }
        guard let gh = tools.gh else { return .refused(Reason.ghMissing) }
        let named = links(of: task, in: tasks).contains(target)
        let branch = named ? nil : await branch(of: task, tools: tools)
        guard named || branch?.repo == target.repo else { return .refused(Reason.notTaskPR) }
        guard let read = await view(target, gh: gh, tools: tools) else { return .refused(Reason.unreadable) }
        guard named || (read.headRefName == branch?.name && !read.isCrossRepository) else { return .refused(Reason.notTaskPR) }
        if let block = TaskMergeRule.block(read, head: head) { return .refused(block) }
        let landed = await tools.run(GitHubCLI.command(gh, GitHubCLI.squashArguments(repo: target.repo, number: number, head: head)), mergeTimeout)
        let after = await view(target, gh: gh, tools: tools, timeout: recheckTimeout)
        if after?.state == "MERGED" { return .merged }
        if landed.status == 0 || landed.status == -1 { return .unconfirmed }
        return .refused(refusal(landed.output))
    }

    static func refusal(_ output: String) -> String {
        let line = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        var text = line
        for prefix in ["X ", "GraphQL: "] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !TerminalText.hasUnsafeCharacters(text) else { return "gh 거절" }
        return text.count > 60 ? String(text.prefix(59)) + "…" : text
    }
}
