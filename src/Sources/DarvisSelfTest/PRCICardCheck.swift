import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

func prCICardCheck() async throws {
    try prCICardFieldsCheck()
    try prCILaneParseCheck()
    try await prCIDetailCheck()
    try await prCIRerunCheck()
    try prCIFilterCheck()
    try await prCIOlderMacCheck()
    print("PR_CI_CARDS_OK")
}

private let headA = "0123456789abcdef0123456789abcdef01234567"
private let headB = "89abcdef0123456789abcdef0123456789abcdef"
private let darvis = "example-org/darvis"

private final class CardFakeGH: @unchecked Sendable {
    private let lock = NSLock()
    private var _views: [String: String] = [:]
    private var _calls: [[String]] = []
    var annotations: String? = "[]"
    var ciYAML: String?
    var runs: String = "[]"
    var rerunStatus: Int32 = 0
    var rerunOutput = ""

    var calls: [[String]] { lock.withLock { _calls } }
    var rerunCalls: [[String]] { calls.filter { $0.count > 2 && $0[1] == "run" && $0[2] == "rerun" } }
    var apiCalls: [[String]] { calls.filter { $0.count > 1 && $0[1] == "api" } }
    func view(_ repo: String, _ number: Int, _ json: String) { lock.withLock { _views["\(repo)#\(number)"] = json } }
    var tools: TaskDetailRead.Tools { TaskDetailRead.Tools(gh: "/fake/gh", run: run) }

    var run: ChildProcess.Run {
        { [self] command, _ in
            lock.withLock {
                let arguments = command.arguments
                _calls.append([command.executable.path] + arguments)
                if command.executable.path == "/usr/bin/git" {
                    guard arguments.count > 2, arguments[1].hasPrefix("/p/darvis") else { return (128, "fatal: not a git repository") }
                    return arguments.contains("branch") ? (0, "darvis/abcd1234\n") : (0, "https://github.com/example-org/darvis.git\n")
                }
                guard command.executable.path == "/fake/gh", arguments.count > 1 else { return (1, "unknown gh call") }
                if arguments[0] == "api" {
                    guard let host = arguments.firstIndex(of: "--hostname"), arguments[host + 1] == "github.com",
                          let path = arguments.last else { return (1, "no host") }
                    if path.contains("/annotations") { return annotations.map { (0, $0) } ?? (1, "HTTP 502") }
                    if path.contains("/contents/.github/workflows/ci.yml") { return ciYAML.map { (0, $0) } ?? (1, "HTTP 404") }
                    return (1, "unknown api path")
                }
                guard let repoIndex = arguments.firstIndex(of: "--repo"), arguments[repoIndex + 1].hasPrefix("github.com/") else { return (1, "no host in --repo") }
                let repo = String(arguments[repoIndex + 1].dropFirst("github.com/".count))
                switch (arguments[0], arguments[1]) {
                case ("pr", "list"): return (0, "[]")
                case ("pr", "view"):
                    guard let json = _views["\(repo)#\(arguments[2])"] else { return (1, "GraphQL: Could not resolve to a PullRequest") }
                    return (0, json)
                case ("run", "list"): return (0, runs)
                case ("run", "rerun"): return (rerunStatus, rerunOutput)
                default: return (1, "unknown gh call")
                }
            }
        }
    }
}

private func macRun(_ conclusion: String?, status: String = "COMPLETED", job: Int = 900) -> [String: Any] {
    var entry: [String: Any] = ["__typename": "CheckRun", "name": "mac", "workflowName": "CI", "status": status,
                                "detailsUrl": "https://github.com/example-org/darvis/actions/runs/77/job/\(job)"]
    if let conclusion { entry["conclusion"] = conclusion }
    return entry
}

private func prJSON(number: Int, repo: String = darvis, title: String = "darvis.t-search-tidy: 검색 화면 정리", state: String = "OPEN", // copy:fixture
                    draft: Bool = false, head: String = headA, checks: [[String: Any]] = [macRun("SUCCESS")],
                    body: String = "## Review pass 1\nverdict: clean (blocking: 0, follow-ups: 1); full answer: x") -> String {
    let object: [String: Any] = [
        "number": number, "title": title, "url": "https://github.com/\(repo)/pull/\(number)", "state": state, "isDraft": draft,
        "headRefOid": head, "headRefName": "darvis/abcd1234", "isCrossRepository": false, "mergeStateStatus": "CLEAN",
        "statusCheckRollup": checks, "files": [["path": "src/Search.swift", "additions": 12, "deletions": 3]], "changedFiles": 4,
        "additions": 30, "deletions": 8, "commits": [["oid": "a"], ["oid": "b"], ["oid": "c"]], "body": body,
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
}

private func annotationsJSON(_ messages: [String]) -> String {
    let items = messages.map { ["message": $0, "annotation_level": "failure", "path": ".github"] }
    return String(decoding: try! JSONSerialization.data(withJSONObject: items), as: UTF8.self)
}

private func runsJSON(_ runs: [(Int, String, String, String)]) -> String {
    let items = runs.map { ["databaseId": $0.0, "headSha": $0.1, "status": $0.2, "conclusion": $0.3] as [String: Any] }
    return String(decoding: try! JSONSerialization.data(withJSONObject: items), as: UTF8.self)
}

private func prTask(_ number: Int = 42, repo: String = darvis) -> TaskRecord {
    var task = TaskRecord(kind: .codex, title: "검색", prompt: "검색 화면 정리해 줘", target: "Codex", projectPath: "/q/none", // copy:fixture
                          status: .completed, progress: "완료") // copy:fixture
    task.result = "PR: https://github.com/\(repo)/pull/\(number)"
    return task
}

private let redLaneD = ["Process completed with exit code 1.", "selftests failed: lane-d(rc=1)", "mode failed: --inactivity (rc=1)"]

private func prCICardFieldsCheck() throws {
    guard let read = TaskPRRead.parse(prJSON(number: 42), repo: darvis, number: 42) else { throw CheckError.failed("pr card: fixture read parses") }
    var pr = read.detail
    if let lanes = read.lanes(failedLanes: nil) { pr.lanes = lanes.lanes; pr.ciFailed = lanes.failed }
    try require(pr.number == 42 && pr.scope == "darvis.t-search-tidy" && pr.shortTitle == "검색 화면 정리", // copy:fixture
                "pr card: number, scope (title before the first \": \") and the rest of the title")
    try require(pr.state == .open && TaskPRDetail.State.open.word == "열림" && TaskPRDetail.State.draft.word == "초안"
                && TaskPRDetail.State.merged.word == "머지됨" && TaskPRDetail.State.closed.word == "닫힘", "pr card: state words")
    try require(pr.additions == 30 && pr.deletions == 8 && pr.fileCount == 4 && pr.commitCount == 3, "pr card: +/−, files and commits")
    try require(pr.shortHead == "0123456" && pr.shortHead.count == 7, "pr card: the short head is 7 characters")
    try require(pr.lanes == TaskCILane.all(.passed) && pr.ciFailed == false && !pr.showsCICard, "pr card: a green mac job shows six green lanes and no CI card")
    try require(pr.review == "리뷰 통과", "pr card: the last Dasks review verdict is its review line")
    let untitled = TaskPRRead.parse(prJSON(number: 43, title: "Fix search", body: ""), repo: darvis, number: 43)?.detail
    try require(untitled?.scope == nil && untitled?.shortTitle == "Fix search" && untitled?.review == nil,
                "pr card: no scope without \": \", no review line without a verdict")
    try require(TaskPRReview.line("verdict: open (blocking: 3, follow-ups: 2)\nmore\nverdict: open (blocking: 2, follow-ups: 0)") == "리뷰 막힘 2",
                "pr card: the last of several verdicts wins")
    let twice = TaskPRRead.parse(prJSON(number: 44, checks: [macRun("FAILURE", job: 950), macRun("SUCCESS", job: 900)]), repo: darvis, number: 44)
    try require(twice?.macJob == TaskPRRead.MacJob(check: .failed, jobID: 950), "pr card: the mac run with the higher job id is the one shown")
    let running = TaskPRRead.parse(prJSON(number: 45, checks: [macRun(nil, status: "IN_PROGRESS")]), repo: darvis, number: 45)
    try require(running?.lanes(failedLanes: nil)?.lanes == TaskCILane.all(.running), "pr card: a running mac job shows six running lanes")
    let other = TaskPRRead.parse(prJSON(number: 9, repo: "alex/dash"), repo: "alex/dash", number: 9)
    try require(other?.lanes(failedLanes: nil) == nil && other?.detail.passed == 1, "pr card: another repo's PR has no lanes, only counts")
    let noMac = TaskPRRead.parse(prJSON(number: 46, checks: [["__typename": "CheckRun", "name": "lint", "status": "COMPLETED", "conclusion": "SUCCESS"]]),
                                 repo: darvis, number: 46)
    try require(noMac?.lanes(failedLanes: nil) == nil, "pr card: a darvis PR without the mac job has no lanes")
    let old = "{\"number\":47,\"title\":\"t\",\"url\":\"u\",\"state\":\"OPEN\",\"isDraft\":false,\"headRefOid\":\"\(headA)\",\"headRefName\":\"b\",\"isCrossRepository\":false,\"mergeStateStatus\":\"CLEAN\",\"statusCheckRollup\":[],\"files\":[],\"changedFiles\":0}"
    try require(TaskPRRead.parse(old, repo: darvis, number: 47).map { $0.additions == nil && $0.commitCount == nil && $0.macJob == nil } == true,
                "pr card: a read without the card fields still parses")
}

private func prCILaneParseCheck() throws {
    let lanes = TaskCILanes.parse(redLaneD)
    try require(lanes?.map(\.state) == [.passed, .passed, .passed, .failed, .passed, .passed] && lanes?[3].modes == ["--inactivity"],
                "lanes: lane-d with mode failed: --inactivity marks lane D failed with --inactivity")
    let many = TaskCILanes.parse(["mode failed: --claude (rc=1)", "pin failed: --task-migration (rc=1)", "mode failed: --inactivity (rc=1)",
                                  "python suite failed: scripts/tests -t . (rc=1)",
                                  "selftests failed: lane-b(rc=1) --reading-focus(marker) default(rc=1) pins(rc=1) lane-d(rc=1) python(rc=1)"],
                                 laneOf: TaskCILanes.laneLists("lane_b_modes=(\n --call-stop --claude\n)\nlane_d_modes=(\n --inactivity\n)\nlane_e_modes=(\n --acp-worker\n)"))
    try require(many?.map(\.state) == [.failed, .failed, .failed, .failed, .passed, .failed], "lanes: the summary line names every red lane")
    try require(many?[1].modes == ["--claude"] && many?[3].modes == ["--inactivity"] && many?[2].modes == ["--task-migration"]
                && many?[5].modes == ["scripts/tests"], "lanes: with two of B/D/E red the ci.yml lists place each mode; pins go to C, suites to F")
    try require(TaskCILanes.parse(["Process completed with exit code 1."]) == nil, "lanes: no summary line (a build failure) reads no lanes")
    let cut = (1...10).map { "mode failed: --d\($0) (rc=1)" }
    let dList = TaskCILanes.laneLists("lane_d_modes=(\n" + (1...12).map { " --d\($0)" }.joined(separator: "\n") + "\n)")
    try require(TaskCILanes.needsLaneLists(cut) && !TaskCILanes.needsLaneLists(redLaneD), "lanes: a cut summary needs ci.yml's lists, one red mode lane does not")
    let cutLanes = TaskCILanes.parse(cut, laneOf: dList)
    try require(cutLanes?.map(\.state) == [.unknown, .unknown, .unknown, .failed, .unknown, .unknown] && cutLanes?[3].modes.count == TaskCILane.maxModes,
                "lanes: with the summary cut, the lane the kept mode lines name is red and the others unknown")
}

private func prCIDetailCheck() async throws {
    let gh = CardFakeGH()
    gh.view(darvis, 42, prJSON(number: 42, checks: [macRun("FAILURE")]))
    gh.annotations = annotationsJSON(redLaneD)
    let task = prTask()
    let detail = try await TaskDetailRead.detail(task.id, tasks: [task], tools: gh.tools)
    let pr = detail.prs.first
    try require(pr?.lanes?.map(\.state) == [.passed, .passed, .passed, .failed, .passed, .passed] && pr?.lanes?[3].modes == ["--inactivity"]
                && pr?.ciFailed == true && pr?.showsCICard == true && pr?.offersRerun == true,
                "ci card: one red lane from the job's annotations shows the CI card with that lane, its mode and 다시 돌리기")
    try require(gh.apiCalls.count == 1 && gh.rerunCalls.isEmpty, "ci card: one annotations read, no rerun on a read")
    _ = try await TaskDetailRead.detail(task.id, tasks: [task], tools: gh.tools)
    try require(gh.apiCalls.count == 1, "ci card: a finished job's lanes are read once")
    let early = CardFakeGH()
    early.view(darvis, 42, prJSON(number: 42, checks: [macRun("FAILURE", job: 901)]))
    early.annotations = annotationsJSON(["Process completed with exit code 1."])
    let earlyPR = try await TaskDetailRead.detail(task.id, tasks: [task], tools: early.tools).prs.first
    try require(earlyPR?.lanes == TaskCILane.all(.unknown) && earlyPR?.showsCICard == true && earlyPR?.offersRerun == true,
                "ci card: a red mac job with no lane line shows six unknown lanes and 다시 돌리기")
    let broken = CardFakeGH()
    broken.view(darvis, 42, prJSON(number: 42, checks: [macRun("FAILURE", job: 902)]))
    broken.annotations = nil
    let brokenPR = try await TaskDetailRead.detail(task.id, tasks: [task], tools: broken.tools).prs.first
    try require(brokenPR?.lanes == TaskCILane.all(.unknown) && brokenPR?.ciFailed == true, "ci card: a failed annotations read shows unknown lanes")
    let closed = CardFakeGH()
    closed.view(darvis, 42, prJSON(number: 42, state: "CLOSED", checks: [macRun("FAILURE")]))
    closed.annotations = annotationsJSON(redLaneD)
    let closedPR = try await TaskDetailRead.detail(task.id, tasks: [task], tools: closed.tools).prs.first
    try require(closedPR?.showsCICard == true && closedPR?.offersRerun == false, "ci card: a closed PR offers no 다시 돌리기")
    let cut = CardFakeGH()
    cut.view(darvis, 42, prJSON(number: 42, checks: [macRun("FAILURE", job: 903)]))
    cut.annotations = annotationsJSON((1...10).map { "mode failed: --d\($0) (rc=1)" })
    cut.ciYAML = "lane_d_modes=(\n" + (1...10).map { " --d\($0)" }.joined(separator: "\n") + "\n)"
    let cutPR = try await TaskDetailRead.detail(task.id, tasks: [task], tools: cut.tools).prs.first
    try require(cutPR?.lanes?[3].state == .failed && cutPR?.lanes?[3].modes.first == "--d1" && cutPR?.showsCICard == true,
                "ci card: a run whose summary line was cut still marks the lane its mode lines name")
}

private func prCIRerunCheck() async throws {
    let task = prTask()
    func fake(state: String = "OPEN", draft: Bool = false, head: String = headA,
              runs: [(Int, String, String, String)] = [(70, headA, "completed", "failure"), (77, headA, "completed", "failure"), (99, headB, "completed", "failure")]) -> CardFakeGH {
        let gh = CardFakeGH()
        gh.view(darvis, 42, prJSON(number: 42, state: state, draft: draft, head: head, checks: [macRun("FAILURE")]))
        gh.runs = runsJSON(runs)
        return gh
    }
    let gh = fake()
    let outcome = await TaskDetailRead.rerunCI(taskID: task.id, repo: darvis, number: 42, head: headA, tasks: [task], tools: gh.tools)
    try require(outcome == .started && outcome.line == TaskCIRerunOutcome.startedText, "rerun: an open task PR at the shown head starts the rerun")
    try require(gh.rerunCalls.map { Array($0.dropFirst()) } == [["run", "rerun", "77", "--failed", "--repo", "github.com/example-org/darvis"]],
                "rerun: gh run rerun <latest run of that head> --failed --repo github.com/example-org/darvis, once")
    let listCall = gh.calls.first { $0.count > 2 && $0[1] == "run" && $0[2] == "list" } ?? []
    try require(listCall.contains("--commit") && listCall[(listCall.firstIndex(of: "--commit") ?? 0) + 1] == headA && listCall.contains("ci.yml"),
                "rerun: the run is looked up by the exact head on the CI workflow")
    let draft = await TaskDetailRead.rerunCI(taskID: task.id, repo: darvis, number: 42, head: headA, tasks: [task], tools: fake(draft: true).tools)
    try require(draft == .started, "rerun: a draft PR may rerun")

    func refused(_ label: String, _ reason: String, gh: CardFakeGH, repo: String = darvis, number: Int = 42, head: String = headA,
                 tasks: [TaskRecord]? = nil, id: UUID? = nil) async throws {
        let outcome = await TaskDetailRead.rerunCI(taskID: id ?? task.id, repo: repo, number: number, head: head, tasks: tasks ?? [task], tools: gh.tools)
        try require(outcome == .refused(reason) && gh.rerunCalls.isEmpty, "rerun: \(label) is refused (\(reason)) with no gh run rerun")
    }
    try await refused("a closed PR", TaskMergeRule.Reason.notOpen, gh: fake(state: "CLOSED"))
    try await refused("a merged PR", TaskMergeRule.Reason.notOpen, gh: fake(state: "MERGED"))
    try await refused("a moved head", TaskMergeRule.Reason.headMoved, gh: fake(head: headB))
    try await refused("a PR the task does not list", TaskMergeRule.Reason.notTaskPR, gh: fake(), number: 43)
    let otherTask = prTask(9, repo: "alex/dash")
    let other = CardFakeGH()
    other.view("alex/dash", 9, prJSON(number: 9, repo: "alex/dash"))
    try await refused("a repo other than example-org/darvis", TaskCIRerunRule.Reason.notDarvis, gh: other, repo: "alex/dash", number: 9,
                      tasks: [otherTask], id: otherTask.id)
    try require(!other.calls.contains { $0.contains("view") }, "rerun: another repo is refused before any read")
    try await refused("no CI run for that head", TaskCIRerunRule.Reason.noRun, gh: fake(runs: [(99, headB, "completed", "failure")]))
    try await refused("a run still going", TaskCIRerunRule.Reason.running, gh: fake(runs: [(80, headA, "in_progress", "")]))
    try await refused("a green run", TaskCIRerunRule.Reason.notFailed, gh: fake(runs: [(80, headA, "completed", "success")]))
    let unreadable = fake()
    unreadable.runs = "HTTP 502"
    try await refused("an unreadable run list", TaskMergeRule.Reason.unreadable, gh: unreadable)
    let noPR = CardFakeGH()
    noPR.runs = runsJSON([(77, headA, "completed", "failure")])
    try await refused("an unreadable PR", TaskMergeRule.Reason.unreadable, gh: noPR)
    let order = gh.calls.compactMap { $0.count > 2 && $0[0] == "/fake/gh" ? "\($0[1]) \($0[2])" : nil }
    try require(order.suffix(3) == ["run list", "pr view", "run rerun"], "rerun: the PR is read after the run lookup, right before the rerun")
    try await refused("a task that is not there", TaskMergeRule.Reason.noTask, gh: fake(), id: UUID())
    try await refused("a head that is no SHA", TaskMergeRule.Reason.headMoved, gh: fake(), head: "0123456")
    let no = fake()
    no.rerunStatus = 1; no.rerunOutput = "X run 77 cannot be rerun; its workflow file may be broken"
    let said = await TaskDetailRead.rerunCI(taskID: task.id, repo: darvis, number: 42, head: headA, tasks: [task], tools: no.tools)
    try require(said == .refused("run 77 cannot be rerun; its workflow file may be broken"), "rerun: gh's refusal is the toast's reason")
    let slow = fake()
    slow.rerunStatus = -1
    let unknown = await TaskDetailRead.rerunCI(taskID: task.id, repo: darvis, number: 42, head: headA, tasks: [task], tools: slow.tools)
    try require(unknown == .unconfirmed, "rerun: a gh timeout answers 다시 돌리기 확인 필요")
}

private func prCIFilterCheck() throws {
    let key = "sk-proj-" + String(repeating: "Ab3", count: 12)
    var pr = TaskPRDetail(repo: darvis, number: 42, title: "t", state: .open, headSHA: headA)
    pr.review = "리뷰 통과 \(key)"
    pr.lanes = [TaskCILane(letter: "D", state: .failed, modes: ["--inactivity", key])]
    pr.ciFailed = true
    let shown = PhoneTaskFilter.taskDetail(TaskDetail(taskID: UUID(), prs: [pr])).prs[0]
    try require(!(shown.review ?? "").contains(key) && !(shown.lanes ?? []).flatMap(\.modes).contains { $0.contains(key) }
                && shown.lanes?[0].modes.first == "--inactivity", "filter: the review line and mode names go through the phone filter")
    let reply = PhoneTaskFilter.reply(.ciRerun(.refused("gh: token \(key)")))
    guard case .ciRerun(.refused(let reason)) = reply, !reason.contains(key) else { throw CheckError.failed("filter: a rerun refusal goes through the phone filter") }
}

@MainActor private func prCIOlderMacCheck() async throws {
    let old = try JSONDecoder().decode(HostInfo.self, from: Data("{\"name\":\"Mac\",\"supportsTaskDetail\":true}".utf8))
    try require(old.supportsPRCards == nil, "older mac: its info has no PR card flag")
    let model = DarvisViewModel()
    let task = prTask()
    model.supportsPRCards = false
    try require(!model.showsPRCards(task), "older mac: no PR card without the flag")
    model.supportsPRCards = true
    try require(model.showsPRCards(task), "pr card: a Mac with the flag shows the cards under a coding task")
    var openDetail = TaskDetail(taskID: task.id, prs: [TaskPRDetail(repo: darvis, number: 42, title: "t", state: .open, headSHA: headA)])
    let stale = Date().addingTimeInterval(-120)
    model.prCards[task.id] = openDetail
    model.prCardReads[task.id] = (stale, task.updatedAt)
    await model.refreshPRCards(task)
    try require(model.prCardReads[task.id]?.at != stale, "pr card: an open PR's read older than a minute is read again on a finished task")
    let fresh = Date().addingTimeInterval(-10)
    model.prCardReads[task.id] = (fresh, task.updatedAt)
    await model.refreshPRCards(task)
    try require(model.prCardReads[task.id]?.at == fresh, "pr card: a read under a minute old is kept")
    openDetail.prs[0].state = .merged
    model.prCards[task.id] = openDetail
    model.prCardReads[task.id] = (stale, task.updatedAt)
    await model.refreshPRCards(task)
    try require(model.prCardReads[task.id]?.at == stale, "pr card: a read with no open PR is kept until the task changes")
    let chat = TaskRecord(kind: .conversation, title: "답", prompt: "안녕", target: "Darvis", status: .completed) // copy:fixture
    try require(!model.showsPRCards(chat), "pr card: never under a conversation turn")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-pr-ci-cards-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let host = HostClient(store: try TaskStore(directory: root), codexExecutable: URL(fileURLWithPath: "/usr/bin/true"), allowedProjects: [root],
                          approvalDirectory: root)
    let info = try await HostRPC.handle(try JSONEncoder().encode(HostCall.info), client: host)
    guard case .info(let current) = try JSONDecoder().decode(HostReply.self, from: info) else { throw CheckError.failed("info: reply") }
    try require(current.supportsPRCards == true, "pr card: the Mac's info says it feeds PR cards and takes 다시 돌리기")
}
