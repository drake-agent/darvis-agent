import Foundation
import DarvisCore
import DarvisHost

func taskDetailCheck() async throws {
    try await taskDetailReadCheck()
    try await taskDetailMergeCheck()
    try await taskDetailRefusalCheck()
    try taskDetailFilterCheck()
    try taskDetailLocateGHCheck()
    print("TASK_DETAIL_OK")
}

private let shaA = "0123456789abcdef0123456789abcdef01234567"
private let shaB = "89abcdef0123456789abcdef0123456789abcdef"

private final class DetailFakeGH: @unchecked Sendable {
    private let lock = NSLock()
    private var _views: [String: String] = [:]
    private var _viewStatus: [String: Int32] = [:]
    private var _lists: [String: String] = [:]
    private var _folders: [String: (branch: String, origin: String)] = [:]
    private var _calls: [[String]] = []
    var mergeTurns: String? = "MERGED"
    var mergeStatus: Int32 = 0
    var mergeOutput = ""

    var calls: [[String]] { lock.withLock { _calls } }
    var mergeCalls: [[String]] { calls.filter { $0.count > 2 && $0[1] == "pr" && $0[2] == "merge" } }
    func view(_ repo: String, _ number: Int, _ json: String, status: Int32 = 0) {
        lock.withLock { _views["\(repo)#\(number)"] = json; _viewStatus["\(repo)#\(number)"] = status }
    }
    func list(_ repo: String, _ branch: String, _ json: String) { lock.withLock { _lists["\(repo)|\(branch)"] = json } }
    func folder(_ path: String, branch: String, origin: String) { lock.withLock { _folders[path] = (branch, origin) } }
    func reset() { lock.withLock { _calls = [] } }

    var tools: TaskDetailRead.Tools { TaskDetailRead.Tools(gh: "/fake/gh", run: run) }

    var run: ChildProcess.Run {
        { [self] command, _ in
            lock.withLock {
                let arguments = command.arguments
                _calls.append([command.executable.path] + arguments)
                if command.executable.path == "/usr/bin/git" {
                    guard arguments.count > 2, let folder = _folders[arguments[1]] else { return (128, "fatal: not a git repository") }
                    return arguments.contains("branch") ? (0, folder.branch + "\n") : (0, folder.origin + "\n")
                }
                guard command.executable.path == "/fake/gh", arguments.count > 2, arguments[0] == "pr",
                      let repoIndex = arguments.firstIndex(of: "--repo") else { return (1, "unknown gh call") }
                guard arguments[repoIndex + 1].hasPrefix("github.com/") else { return (1, "no host in --repo") }
                let repo = String(arguments[repoIndex + 1].dropFirst("github.com/".count))
                switch arguments[1] {
                case "list":
                    guard let head = arguments.firstIndex(of: "--head") else { return (1, "no head") }
                    return (0, _lists["\(repo)|\(arguments[head + 1])"] ?? "[]")
                case "view":
                    let key = "\(repo)#\(arguments[2])"
                    guard let json = _views[key] else { return (1, "GraphQL: Could not resolve to a PullRequest") }
                    return (_viewStatus[key] ?? 0, json)
                case "merge":
                    let key = "\(repo)#\(arguments[2])"
                    if mergeStatus == 0, let state = mergeTurns, let json = _views[key] {
                        _views[key] = json.replacingOccurrences(of: "\"state\":\"OPEN\"", with: "\"state\":\"\(state)\"")
                    }
                    return (mergeStatus, mergeOutput)
                default: return (1, "unknown gh call")
                }
            }
        }
    }
}

private func checkRun(_ conclusion: String?, status: String = "COMPLETED") -> [String: Any] {
    var entry: [String: Any] = ["__typename": "CheckRun", "name": "ci", "status": status]
    if let conclusion { entry["conclusion"] = conclusion }
    return entry
}

private func prJSON(number: Int, title: String = "검색 화면 정리", state: String = "OPEN", draft: Bool = false, head: String = shaA, // copy:fixture
                    branch: String = "darvis/abcd1234", cross: Bool = false, mergeState: String = "CLEAN",
                    checks: [[String: Any]] = [checkRun("SUCCESS"), checkRun("SKIPPED"), ["__typename": "StatusContext", "context": "lint", "state": "SUCCESS"]],
                    files: [(String, Int, Int)] = [("src/Search.swift", 12, 3), ("README.md", 1, 0)], changed: Int = 3) -> String {
    let object: [String: Any] = [
        "number": number, "title": title, "url": "https://github.com/example-org/darvis/pull/\(number)", "state": state,
        "isDraft": draft, "headRefOid": head, "headRefName": branch, "isCrossRepository": cross, "mergeStateStatus": mergeState,
        "statusCheckRollup": checks,
        "files": files.map { ["path": $0.0, "additions": $0.1, "deletions": $0.2] }, "changedFiles": changed,
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
}

private func listJSON(_ entries: [(Int, String, Bool)], branch: String = "darvis/abcd1234") -> String {
    let items = entries.map { ["number": $0.0, "state": $0.1, "headRefName": branch, "isCrossRepository": $0.2] as [String: Any] }
    return String(decoding: try! JSONSerialization.data(withJSONObject: items), as: UTF8.self)
}

private func finishedTask() -> TaskRecord {
    var task = TaskRecord(kind: .codex, title: "검색", prompt: "검색 화면 정리해 줘", target: "Codex", projectPath: "/p/darvis", // copy:fixture
                          status: .completed, progress: "완료") // copy:fixture
    task.buildStart = BuildStart(directory: "/p/darvis/.worktrees/darvis-abcd1234", head: shaB, dirty: [], worktree: true, branch: "darvis/abcd1234")
    task.result = "끝냈어요."  // copy:fixture
    task.stepSummary = AgentStepSummary(count: 4, added: 13, removed: 3, finishedAt: Date())
    return task
}

private func standardGH() -> DetailFakeGH {
    let gh = DetailFakeGH()
    gh.folder("/p/darvis/.worktrees/darvis-abcd1234", branch: "darvis/abcd1234", origin: "https://github.com/example-org/darvis.git")
    gh.folder("/p/darvis", branch: "main", origin: "https://github.com/example-org/darvis.git")
    gh.list("example-org/darvis", "darvis/abcd1234", listJSON([(40, "CLOSED", false), (42, "OPEN", false)]))
    gh.view("example-org/darvis", 42, prJSON(number: 42))
    return gh
}

private func taskDetailReadCheck() async throws {
    let gh = standardGH()
    let task = finishedTask()
    let detail = try await TaskDetailRead.detail(task.id, tasks: [task], tools: gh.tools)
    try require(detail.prs.count == 1 && detail.prs[0].number == 42 && detail.prs[0].repo == "example-org/darvis",
                "task detail: a finished task's branch PR is found (the open one over the closed one)")
    let pr = detail.prs[0]
    try require(pr.passed == 3 && pr.failed == 0 && pr.running == 0, "task detail: success, skipped and a status context count as passed")
    try require(pr.files == [TaskPRFile(path: "src/Search.swift", additions: 12, deletions: 3), TaskPRFile(path: "README.md", additions: 1, deletions: 0)]
                && pr.fileCount == 3, "task detail: files with +/− and the PR's total file count map")
    try require(pr.state == .open && pr.headSHA == shaA && pr.mergeBlock == nil && pr.offersMerge, "task detail: an all-green open PR offers 머지")
    try require(detail.stepSummary?.count == 4, "task detail: the step totals come with the detail")
    try require(gh.mergeCalls.isEmpty, "task detail: reading never merges")
    var restarted = finishedTask()
    restarted.stepLog = [AgentStep(kind: .run, tool: "Bash", detail: "docker login -p stored-only", state: .done)]
    let reopened = try await TaskDetailRead.detail(restarted.id, tasks: [restarted], tools: standardGH().tools)
    try require(reopened.steps.isEmpty, "task detail: the stored step log never reaches the phone")

    let running = DetailFakeGH()
    running.folder("/p/dash", branch: "feature-x", origin: "git@github.com:alex/dash.git")
    running.list("alex/dash", "feature-x", listJSON([(7, "OPEN", true), (9, "OPEN", false)], branch: "feature-x"))
    running.view("alex/dash", 9, prJSON(number: 9, branch: "feature-x", checks: [checkRun(nil, status: "IN_PROGRESS"), checkRun("FAILURE")]))
    running.view("alex/notes", 5, prJSON(number: 5, state: "MERGED"))
    var live = TaskRecord(kind: .claude, title: "대시", prompt: "https://github.com/alex/notes/pull/5 참고해서 고쳐 줘", target: "Claude Code", // copy:fixture
                          projectPath: "/p/dash", status: .running)
    live.steps = [AgentStep(kind: .edit, tool: "Edit", detail: "Board.swift", added: 4, removed: 1, state: .done)]
    let liveDetail = try await TaskDetailRead.detail(live.id, tasks: [live], tools: running.tools)
    try require(liveDetail.prs.map(\.id) == ["alex/notes#5", "alex/dash#9"], "task detail: a running task lists its named PR, then its branch's same-repo PR (a fork's is skipped)")
    try require(liveDetail.prs[1].running == 1 && liveDetail.prs[1].failed == 1 && liveDetail.prs[1].mergeBlock == TaskMergeRule.Reason.checksFailed
                && !liveDetail.prs[1].offersMerge, "task detail: a failed check blocks 머지 and running checks count")
    try require(liveDetail.prs[0].state == .merged && !liveDetail.prs[0].offersMerge, "task detail: a merged PR offers nothing")
    try require(liveDetail.steps.count == 1 && liveDetail.steps[0].detail == "Board.swift", "task detail: a running task's steps come with it")

    let failing = standardGH()
    failing.view("example-org/darvis", 42, "HTTP 502", status: 1)
    let failed = try await TaskDetailRead.detail(task.id, tasks: [task], tools: failing.tools)
    try require(failed.prs.count == 1 && failed.prs[0].unavailable && !failed.prs[0].offersMerge, "task detail: a failed read is listed without data")
    var lone = TaskRecord(kind: .codex, title: "질문", prompt: "이 함수 설명해 줘", target: "Codex", status: .completed) // copy:fixture
    lone.result = "설명이에요." // copy:fixture
    let none = try await TaskDetailRead.detail(lone.id, tasks: [lone], tools: failing.tools)
    try require(none.prs.isEmpty && none.branchUnavailable == nil, "task detail: no PR lists none (PR 없음)")
    var reported = lone
    reported.result = "PR: https://github.com/example-org/darvis/pull/42"
    let wrote = try await TaskDetailRead.detail(reported.id, tasks: [reported], tools: standardGH().tools)
    try require(wrote.prs.map(\.id) == ["example-org/darvis#42"] && wrote.prs[0].offersMerge, "task detail: a PR link the task wrote is its PR")
    let conversation = TaskRecord(kind: .conversation, title: "답", prompt: "안녕", target: "Darvis", status: .completed) // copy:fixture
    let refused = await { () async -> Bool in
        do { _ = try await TaskDetailRead.detail(conversation.id, tasks: [conversation], tools: failing.tools); return false } catch { return true }
    }()
    try require(refused, "task detail: a task that is not coding work has no detail")
}

private func taskDetailMergeCheck() async throws {
    let gh = standardGH()
    let task = finishedTask()
    let outcome = await TaskDetailRead.merge(taskID: task.id, repo: "example-org/darvis", number: 42, head: shaA, tasks: [task], tools: gh.tools)
    try require(outcome == .merged, "task merge: an all-green open task PR at the shown head answers 머지됨 after the re-read")
    let calls = gh.mergeCalls
    try require(calls.count == 1 && calls[0].contains("--squash") && calls[0].contains("--match-head-commit")
                && calls[0][(calls[0].firstIndex(of: "--match-head-commit") ?? 0) + 1] == shaA,
                "task merge: squash, pinned to the shown head")
    try require(!calls[0].contains { ["--admin", "--auto", "--delete-branch", "-d"].contains($0) }, "task merge: never admin, auto or delete-branch")

    let queued = standardGH()
    queued.mergeTurns = nil
    let pending = await TaskDetailRead.merge(taskID: task.id, repo: "example-org/darvis", number: 42, head: shaA, tasks: [task], tools: queued.tools)
    try require(pending == .unconfirmed && pending.line == TaskMergeOutcome.unconfirmedText, "task merge: a re-read that is still open answers 머지 확인 필요")
    let slow = standardGH()
    slow.mergeTurns = nil; slow.mergeStatus = -1; slow.mergeOutput = "cancelled"
    let unknown = await TaskDetailRead.merge(taskID: task.id, repo: "example-org/darvis", number: 42, head: shaA, tasks: [task], tools: slow.tools)
    try require(unknown == .unconfirmed, "task merge: a gh timeout answers 머지 확인 필요")
    let noSquash = standardGH()
    noSquash.mergeTurns = nil; noSquash.mergeStatus = 1; noSquash.mergeOutput = "X Squash merges are not allowed on this repository.\n"
    let said = await TaskDetailRead.merge(taskID: task.id, repo: "example-org/darvis", number: 42, head: shaA, tasks: [task], tools: noSquash.tools)
    try require(said == .refused("Squash merges are not allowed on this repository."), "task merge: gh's refusal is the reason")
}

private func taskDetailRefusalCheck() async throws {
    let task = finishedTask()
    func refuses(_ label: String, repo: String = "example-org/darvis", number: Int = 42, head: String = shaA,
                 tasks: [TaskRecord]? = nil, _ setup: (DetailFakeGH) -> Void) async throws {
        let gh = standardGH()
        setup(gh)
        let outcome = await TaskDetailRead.merge(taskID: task.id, repo: repo, number: number, head: head, tasks: tasks ?? [task], tools: gh.tools)
        guard case .refused = outcome else { throw CheckError.failed("task merge refuses: \(label) (got \(outcome))") }
        try require(gh.mergeCalls.isEmpty, "task merge refuses with no merge command run: \(label)")
    }
    try await refuses("a running check") { $0.view("example-org/darvis", 42, prJSON(number: 42, checks: [checkRun("SUCCESS"), checkRun(nil, status: "QUEUED")])) }
    try await refuses("a failed check") { $0.view("example-org/darvis", 42, prJSON(number: 42, checks: [checkRun("SUCCESS"), checkRun("CANCELLED")])) }
    try await refuses("a check that cannot be read") { $0.view("example-org/darvis", 42, prJSON(number: 42, checks: [checkRun("SUCCESS"), ["name": "odd"]])) }
    try await refuses("no checks") { $0.view("example-org/darvis", 42, prJSON(number: 42, checks: [])) }
    try await refuses("a draft") { $0.view("example-org/darvis", 42, prJSON(number: 42, draft: true)) }
    try await refuses("a PR GitHub would not merge now (a review missing)") { $0.view("example-org/darvis", 42, prJSON(number: 42, mergeState: "BLOCKED")) }
    try await refuses("a PR whose merge state GitHub has not worked out") { $0.view("example-org/darvis", 42, prJSON(number: 42, mergeState: "UNKNOWN")) }
    try await refuses("a moved head", head: shaB) { _ in }
    try await refuses("a closed PR") { $0.view("example-org/darvis", 42, prJSON(number: 42, state: "CLOSED")) }
    try await refuses("a PR not of that task", number: 77) { $0.view("example-org/darvis", 77, prJSON(number: 77, branch: "someone-else")) }
    try await refuses("a fork's PR with the task's branch name", number: 78) { $0.view("example-org/darvis", 78, prJSON(number: 78, cross: true)) }
    try await refuses("the same number in another repo", repo: "example-org/other") { $0.view("example-org/other", 42, prJSON(number: 42)) }
    try await refuses("a gh error") { $0.view("example-org/darvis", 42, "HTTP 401: Bad credentials", status: 1) }
    try await refuses("a gh timeout") { $0.view("example-org/darvis", 42, "cancelled", status: -1) }
    try await refuses("a head that is not a SHA", head: "main") { _ in }
    try await refuses("a task that is gone", tasks: []) { _ in }
    let gh = standardGH()
    let missing = await TaskDetailRead.merge(taskID: task.id, repo: "example-org/darvis", number: 42, head: shaA, tasks: [task],
                                             tools: TaskDetailRead.Tools(gh: nil, run: gh.run))
    try require(missing == .refused(TaskMergeRule.Reason.ghMissing) && gh.mergeCalls.isEmpty, "task merge refuses with no merge command run: gh missing")
}

private func taskDetailFilterCheck() throws {
    let detail = TaskDetail(taskID: UUID(), prs: [
        TaskPRDetail(repo: "example-org/darvis", number: 42, title: "add OPENAI_API" + "_KEY=" + "sk-live-" + "1234567890abcdef", // copy:fixture
                     url: "https://github.com/example-org/darvis/pull/42", state: .open, headSHA: shaA, passed: 1,
                     files: [TaskPRFile(path: "config/github_token.txt", additions: 1, deletions: 0), TaskPRFile(path: "src/App.swift", additions: 2, deletions: 1)],
                     fileCount: 2),
    ])
    let wire = try ReplyFrame.data(.taskDetail(detail))
    let text = String(decoding: wire, as: UTF8.self)
    try require(!text.contains("sk-live") && !text.contains("github_token"), "task detail filter: a secret-looking title or file name does not reach the phone")
    guard case .taskDetail(let shown) = try JSONDecoder().decode(HostReply.self, from: wire) else { throw CheckError.failed("task detail filter: reply shape") }
    try require(shown.prs[0].files[1].path == "src/App.swift" && shown.prs[0].headSHA == shaA && shown.prs[0].offersMerge,
                "task detail filter: plain paths and the head SHA pass unchanged, so 머지 still shows")
    let secretRepo = PhoneTaskFilter.taskDetail(TaskDetail(taskID: UUID(), prs: [TaskPRDetail(repo: "acme/token-store", number: 1, state: .open, headSHA: shaA, passed: 1)]))
    try require(!secretRepo.prs[0].offersMerge, "task detail filter: a hidden repo name shows no 머지")
    let refusal = try ReplyFrame.data(.prMerge(.refused("bad pass" + "word=" + "hunter2 for gh"))) // copy:fixture
    try require(!String(decoding: refusal, as: UTF8.self).contains("hunter2"), "task merge filter: gh's refusal words pass the phone filter")
}

private func taskDetailLocateGHCheck() throws {
    let home = "/Users/someone"
    let onlyLocal = GitHubCLI.locateGH(environment: [:], home: home, isExecutable: { $0 == home + "/.local/bin/gh" })
    try require(onlyLocal == home + "/.local/bin/gh", "task detail gh: a gh only in ~/.local/bin is found")
    let both = GitHubCLI.locateGH(environment: [:], home: home, isExecutable: { $0 == "/opt/homebrew/bin/gh" || $0 == home + "/.local/bin/gh" })
    try require(both == "/opt/homebrew/bin/gh", "task detail gh: Homebrew's gh still comes first")
    try require(GitHubCLI.locateGH(environment: [:], home: home, isExecutable: { _ in false }) == nil, "task detail gh: no gh anywhere finds none")
}
