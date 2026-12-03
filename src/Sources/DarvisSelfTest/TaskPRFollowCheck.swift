import Foundation
import DarvisCore
import DarvisHost

@MainActor func taskPRFollowCheck() async throws {
    try taskPRFollowPureCheck()
    try await taskPRFollowRouteCheck()
    try await taskPRFollowSettingsCheck()
    try await taskPRFollowRulesCheck()
    try await taskPRFollowSourcesCheck()
    try await taskPRFollowRestartCheck()
    try await taskPRFollowIntentCheck()
    print("TASK_PR_FOLLOW_OK")
}

private final class FollowFakeGH: @unchecked Sendable {
    private let lock = NSLock()
    private var _views: [String: String] = [:]
    private var _folders: [String: (branch: String, origin: String)] = [:]
    private var _calls: [[String]] = []
    var calls: [[String]] { lock.withLock { _calls } }
    func view(_ repo: String, _ selector: String, _ json: String) { lock.withLock { _views["\(repo)|\(selector)"] = json } }
    func folder(_ path: String, branch: String, origin: String) { lock.withLock { _folders[path] = (branch, origin) } }
    func viewed(_ selector: String) -> Bool { calls.contains { $0.first == "/fake/gh" && $0.last == selector } }

    var run: ChildProcess.Run {
        { [self] command, _ in
            lock.withLock {
                let arguments = command.arguments
                _calls.append([command.executable.path] + arguments)
                if command.executable.path == "/usr/bin/git", arguments.count > 2, let folder = _folders[arguments[1]] {
                    return arguments.contains("branch") ? (0, folder.branch + "\n") : (0, folder.origin + "\n")
                }
                guard command.executable.path == "/fake/gh" else { return (2, "fatal: not a git repository") }
                if arguments.first == "pr", let index = arguments.firstIndex(of: "--repo"), let selector = arguments.last {
                    return _views["\(arguments[index + 1])|\(selector)"].map { (0, $0) } ?? (1, "no pull requests found")
                }
                if arguments.first == "api" { return (0, "[]") }
                return (1, "unknown gh call")
            }
        }
    }
}

private struct PRComment { var id: String; var author: String; var body: String }

private func pullJSON(repo: String = "alex/dash", number: Int = 212, branch: String = "canvas-drop", head: String = "aaaa1111",
                      failed: Bool = true, comments: [PRComment] = [], state: String = "OPEN") -> String {
    let rollup: [[String: Any]] = failed ? [["__typename": "CheckRun", "name": "mac", "status": "COMPLETED", "conclusion": "FAILURE",
                                             "detailsUrl": "https://github.com/\(repo)/actions/runs/555/job/1"]] : []
    let object: [String: Any] = [
        "author": ["login": "example-org"], "number": number, "state": state, "headRefName": branch, "headRefOid": head,
        "url": "https://github.com/\(repo)/pull/\(number)", "statusCheckRollup": rollup, "reviews": [],
        "comments": comments.map { ["id": $0.id, "author": ["login": $0.author], "body": $0.body] },
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
}

@MainActor private final class FollowHarness {
    let gh = FollowFakeGH()
    var tasks: [TaskRecord] = []
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    var policy: AgentAsk.Policy = .direct
    var sent: [(UUID, String)] = []
    var notes: [UUID] = []
    var held: [String] = []
    let watch: TaskPRFollowWatch

    init(store: PRFollowStore? = nil) {
        watch = TaskPRFollowWatch(run: gh.run, store: store)
        watch.autoPump = false
        watch.ghPath = { "/fake/gh" }
        watch.tasks = { [unowned self] in self.tasks }
        watch.policy = { [unowned self] in self.policy }
        watch.now = { [unowned self] in self.clock }
        watch.steer = { [unowned self] id, text, note in self.sent.append((id, text)); self.notes.append(note) }
        watch.onHeld = { [unowned self] record in self.held.append(record.id) }
    }

    @discardableResult
    func worker(_ title: String, prompt: String, thread: String, path: String? = nil, status: TaskStatus = .running) -> TaskRecord {
        let task = TaskRecord(kind: .codex, title: title, prompt: prompt, target: "codex", projectPath: path, status: status,
                              createdAt: clock, updatedAt: clock, threadID: thread)
        tasks.append(task)
        return task
    }

    func set(_ id: UUID, _ change: (inout TaskRecord) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&tasks[index])
    }

    func cycle(after minutes: Double = 1.1) async {
        clock = clock.addingTimeInterval(minutes * 60)
        await watch.poll()
        await watch.step()
    }
}

private let pr212 = "https://github.com/alex/dash/pull/212"

@MainActor private func taskPRFollowPureCheck() throws {
    let found = TaskPRFollow.links(in: "PR \(pr212) 리뷰, 그리고 https://GitHub.com/Alex/Dash/pull/212#discussion_r1 · github.com/o/r.git/pull/7 · github.com/o/r/pull/7x")
    try require(found == [.init(repo: "alex/dash", number: 212), .init(repo: "o/r", number: 7)],
                "PR links: once each, lowercased, .git cut, a number glued to letters is no link")
    try require(TaskPRFollow.links(in: "https://github.com/o/r/issues/3 · gitlab.com/o/r/pull/4").isEmpty, "issues and other hosts are not PRs")
    let long = String(repeating: "가나다라마바사아자차", count: 40)
    let events = (1...6).map { AgentPREvent.comment(author: "bob\($0)", body: long, key: "c\($0)") }
    let text = AgentPRReturn.framing(id: "ab12cd34", repo: "alex/dash", number: 212, events: events)
    try require(text.utf8.count > SteerNote.maxBytes, "fixture: the plain PR line is too long for a 한마디")
    let record = AgentPRReturnRecord(id: "ab12cd34", agentPane: "thread:t", agentName: "리뷰", repo: "alex/dash", branch: "b",
                                     number: 212, url: pr212, events: events, text: "", state: .sent)
    try require(TaskPRFollowSummary.row(record).text == "alex/dash PR #212 · 코멘트 6" && TaskPRFollowSummary.row(record).state == "보냄",
                "the card row: PR, counts, a lexicon state")
    try require(TaskPRFollowSummary(targets: [.init(repo: "alex/dash", number: 212)], rows: []).title == "구독 · alex/dash PR #212"
                && TaskPRFollowSummary(targets: [.init(repo: "a/b", number: 1), .init(repo: "a/b", number: 2)], rows: []).title == "구독 PR 2개",
                "the card title")
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func pureFollows(prompt: String = "크래시 고쳐", narration: String? = nil, result: String? = nil,
                     branch: TaskPRFollow.Target? = nil) -> [String] {
        var task = TaskRecord(kind: .codex, title: "고치기", prompt: prompt, target: "codex", projectPath: "/w/dash", status: .running,
                              createdAt: start, updatedAt: start, threadID: "t-cite")
        task.narration = narration
        task.result = result
        let key = TaskPRFollow.workerKey(task, in: [task])
        return TaskPRFollow.follows(tasks: [task], branch: branch.map { [key: $0] } ?? [:]).map { "\($0.target.key) \($0.origin.rawValue)" }
    }
    let own = TaskPRFollow.Target(repo: "alex/dash", number: 212)
    let cited = pureFollows(narration: "참고: https://github.com/vapor/vapor/pull/3200 과 https://github.com/apple/swift-nio/pull/2801, "
                                + "https://github.com/alex/dash/pull/190 에서 같은 문제를 다뤘어요", branch: own)
    try require(cited == ["alex/dash#212 branch"], "PR links the worker only cited are not followed; its branch PR is (\(cited))")
    let named = pureFollows(prompt: "https://github.com/alex/dash/pull/1 https://github.com/alex/dash/pull/2 "
                                + "https://github.com/alex/dash/pull/3 \(pr212) 같이 봐", branch: own)
    try require(named == ["alex/dash#1 named", "alex/dash#2 named", "alex/dash#212 named"],
                "a branch PR first named in the prompt keeps its place in the cap (\(named))")
    let opened: [(narration: String?, result: String?, expected: [String])] = [
        ("PR 열었어요: https://github.com/alex/dash/pull/90", nil, ["alex/dash#90 opened"]),
        ("Opened PR:\n- https://github.com/alex/dash/pull/91", nil, ["alex/dash#91 opened"]),
        (nil, "Created https://github.com/alex/dash/pull/92", ["alex/dash#92 opened"]),
        ("PR 열었어요: https://github.com/alex/dash/pull/90\n참고: https://github.com/vapor/vapor/pull/3200", nil, ["alex/dash#90 opened"]),
        ("The upstream team opened this PR.\nhttps://github.com/vapor/vapor/pull/3200", nil, []),
        ("For reference, the upstream team opened this PR:\n- https://github.com/vapor/vapor/pull/3200", nil, []),
        ("PR 열었어요: https://github.com/alex/dash/pull/212\n- [업스트림 수정](https://github.com/vapor/vapor/pull/3200)(참고)", nil, ["alex/dash#212 opened"]),
        ("Opened PR:\n- [Fix cache (macOS)](https://github.com/alex/dash/pull/212)", nil, ["alex/dash#212 opened"]),
    ]
    for item in opened {
        let got = pureFollows(narration: item.narration, result: item.result)
        try require(got == item.expected, "a link counts as opened only next to an opened word: \(item.narration ?? item.result ?? "") -> \(got)")
    }
}

@MainActor private func taskPRFollowRouteCheck() async throws {
    let h = FollowHarness()
    let reviewer = h.worker("리뷰 · PR #212", prompt: "\(pr212) 리뷰해 줘", thread: "t-review")
    let other = h.worker("메일 초안", prompt: "ACME 메일 초안", thread: "t-mail")
    h.gh.view("alex/dash", "212", pullJSON())
    await h.cycle()
    try require(h.watch.follows.map(\.worker) == ["thread:t-review"] && h.watch.follows.first?.origin == .named,
                "F1 the worker given the PR link follows it; the other worker follows nothing")
    try require(h.sent.count == 1 && h.sent[0].0 == reviewer.id && h.sent[0].1.hasPrefix("[Darvis PR 알림 #")
                && h.sent[0].1.contains("alex/dash PR #212의 CI가 실패했어요 (mac)") && h.sent[0].1.contains("gh run view 555 --log-failed"),
                "F2 the subscribed PR's failed check goes to that worker as a 한마디 (first read: failed checks at head only)")
    try require(!h.sent.contains { $0.0 == other.id }, "F3 a worker without a subscription gets nothing")
    h.gh.view("alex/dash", "212", pullJSON(comments: [PRComment(id: "IC_1", author: "bob", body: "CanvasDropView 테스트가 깨져요"),
                                                      PRComment(id: "IC_2", author: "example-org", body: "고쳤어요")]))
    await h.cycle(after: 2)
    try require(h.sent.count == 1 && h.watch.records.contains { $0.state == .queued },
                "F4 a new comment within 10 minutes of the last send waits (PR 알림's per-PR limit)")
    await h.cycle(after: 9)
    try require(h.sent.count == 2 && h.sent[1].0 == reviewer.id && h.sent[1].1.contains("bob: CanvasDropView 테스트가 깨져요")
                && !h.sent[1].1.contains("고쳤어요"), "F5 the comment then goes to the same worker; the PR author's own comment never")
    h.gh.view("alex/dash", "212", pullJSON(head: "bbbb2222"))
    h.set(reviewer.id) { $0.pendingApproval = CodexApprovalRequest(kind: .command, command: "npm test") }
    await h.cycle(after: 11)
    try require(h.sent.count == 2 && h.watch.records.contains { $0.state == .queued }, "F6 a worker that cannot take a 한마디 now keeps it queued")
    h.set(reviewer.id) { $0.pendingApproval = nil }
    await h.cycle()
    try require(h.sent.count == 3 && h.sent[2].1.contains("CI가 실패했어요"), "F7 and gets it once it can")
    try require(h.watch.summary(for: reviewer)?.rows.count == 3 && h.watch.summary(for: reviewer)?.title == "구독 · alex/dash PR #212"
                && h.watch.summary(for: other) == nil, "F8 the worker's card lists its subscription and the three returns; the other has none")
}

@MainActor private func taskPRFollowSettingsCheck() async throws {
    try require(TaskPRFollowWatch(run: { _, _ in (0, "") }).policy() == .approve,
                "the app's PR-follow watch holds every return for 보내기, whatever an old Mac stored")
    let h = FollowHarness()
    h.policy = .approve
    let reviewer = h.worker("리뷰", prompt: "\(pr212) 리뷰", thread: "t-review")
    h.gh.view("alex/dash", "212", pullJSON())
    await h.cycle()
    try require(h.sent.isEmpty && h.held.count == 1 && h.watch.summary(for: reviewer)?.rows.first?.state == "보낼지 확인 중",
                "S1 물어보고 보내기: held for Alex, nothing sent")
    h.watch.approve(h.held[0])
    await h.watch.step()
    try require(h.sent.count == 1, "S2 보내기 sends it")
    h.gh.view("alex/dash", "212", pullJSON(head: "cccc3333"))
    await h.cycle(after: 11)
    h.watch.refuse(h.held[1])
    await h.cycle(after: 11)
    try require(h.sent.count == 1 && h.watch.summary(for: reviewer)?.rows.first?.state == "안 보냄 · 거절됨", "S3 거절 sends nothing")
    h.policy = .off
    h.gh.view("alex/dash", "212", pullJSON(head: "dddd4444"))
    let calls = h.gh.calls.count
    await h.cycle(after: 11)
    try require(h.gh.calls.count == calls && h.sent.count == 1, "S4 끄기 reads and sends nothing")
}

@MainActor private func taskPRFollowRulesCheck() async throws {
    let h = FollowHarness()
    let reviewer = h.worker("리뷰", prompt: "\(pr212) 리뷰", thread: "t-review")
    h.gh.view("alex/dash", "212", pullJSON(failed: false))
    await h.cycle()
    h.gh.view("alex/dash", "212", pullJSON(failed: false, comments: [PRComment(id: "IC_9", author: "eve",
                                                                                 body: "token ghp_" + String(repeating: "A1b2", count: 9))]))
    await h.cycle()
    try require(h.sent.isEmpty && h.watch.records.first.map { $0.text.isEmpty && $0.state == .refused(AgentPRReturn.secretReason) } == true,
                "R1 a secret-looking comment is refused and not kept")
    h.worker("빌드", prompt: "\(pr212) 끝나면 빌드", thread: "t-build")
    h.gh.view("alex/dash", "212", pullJSON(head: "eeee5555"))
    await h.cycle()
    try require(h.sent.isEmpty && h.watch.status == AgentPRWatch.shared, "R2 a PR two workers follow goes to neither")
    let build = h.tasks.first { $0.threadID == "t-build" }!
    h.watch.unfollow(build, .init(repo: "alex/dash", number: 212))
    h.gh.view("alex/dash", "212", pullJSON(head: "ffff6666"))
    await h.cycle()
    try require(h.sent.count == 1 && h.sent[0].0 == reviewer.id && !h.watch.follows.contains { $0.worker == "thread:t-build" },
                "R3 after the other worker unfollows, the follower gets it")
    h.gh.view("alex/dash", "212", pullJSON(head: "abab7777"))
    h.clock = h.clock.addingTimeInterval(66)
    await h.watch.poll()
    h.set(reviewer.id) { $0.status = .completed }
    h.clock = h.clock.addingTimeInterval(11 * 60)
    await h.watch.step()
    try require(h.sent.count == 1 && h.watch.records.contains { $0.state == .refused(TaskPRFollow.endedReason) },
                "R4 a worker whose turn ended gets nothing (일꾼 끝남)")
    await h.cycle()
    try require(h.watch.follows.isEmpty, "R5 an ended worker follows nothing")
    let h2 = FollowHarness()
    h2.policy = .approve
    h2.worker("리뷰", prompt: "\(pr212)", thread: "t")
    h2.gh.view("alex/dash", "212", pullJSON())
    await h2.cycle()
    h2.gh.view("alex/dash", "212", pullJSON(state: "MERGED"))
    await h2.cycle()
    try require(h2.watch.records.first?.state == .cancelled, "R6 a merged PR cancels its open return")
}

@MainActor private func taskPRFollowSourcesCheck() async throws {
    let c = FollowHarness()
    c.worker("고치기", prompt: "캔버스 고쳐", thread: "t-cite", path: "/w/dash")
    c.gh.folder("/w/dash", branch: "canvas-drop", origin: "git@github.com:Alex/dash.git")
    c.gh.view("alex/dash", "canvas-drop", pullJSON(number: 77))
    c.gh.view("alex/dash", "77", pullJSON(number: 77))
    c.gh.view("vapor/vapor", "3200", pullJSON(repo: "vapor/vapor", number: 3200))
    if let id = c.tasks.first?.id { c.set(id) { $0.narration = "참고: https://github.com/vapor/vapor/pull/3200" } }
    await c.cycle()
    try require(!c.gh.viewed("3200") && !c.watch.records.contains { $0.repo == "vapor/vapor" }
                && c.watch.follows.map { "\($0.target.key) \($0.origin.rawValue)" } == ["alex/dash#77 branch"],
                "a cited upstream PR is not read and sends nothing; the branch PR is followed")
    let h = FollowHarness()
    let builder = h.worker("고치기", prompt: "캔버스 고쳐", thread: "t-fix", path: "/w/dash")
    h.gh.folder("/w/dash", branch: "canvas-drop", origin: "git@github.com:Alex/dash.git")
    h.gh.view("alex/dash", "canvas-drop", pullJSON(number: 77))
    h.gh.view("alex/dash", "77", pullJSON(number: 77))
    h.worker("메인", prompt: "정리", thread: "t-main", path: "/w/main")
    h.gh.folder("/w/main", branch: "main", origin: "https://github.com/alex/dash")
    await h.cycle()
    try require(h.watch.follows.map { "\($0.worker) \($0.target.key) \($0.origin.rawValue)" } == ["thread:t-fix alex/dash#77 branch"],
                "O1 a worker on a branch follows its PR; one on main follows none")
    try require(h.sent.count == 1 && h.sent[0].0 == builder.id && !h.gh.viewed("main"), "O2 that PR's news goes to it")
    h.set(builder.id) { $0.narration = "PR 열었어요: https://github.com/alex/dash/pull/90" }
    h.watch.follow(builder, .init(repo: "alex/darvis", number: 5))
    h.gh.view("alex/dash", "90", pullJSON(number: 90, failed: false))
    h.gh.view("alex/darvis", "5", pullJSON(repo: "alex/darvis", number: 5, failed: false))
    await h.cycle()
    try require(h.watch.follows.map { "\($0.target.key) \($0.origin.rawValue)" } == ["alex/dash#90 opened", "alex/darvis#5 explicit", "alex/dash#77 branch"],
                "O3 opened, explicit and branch subscriptions, in that order")
    var next = TaskRecord(kind: .codex, title: "고치기 2", prompt: "계속", target: "codex", projectPath: "/w/dash", status: .running,
                          createdAt: h.clock, updatedAt: h.clock, threadID: "t-fix")
    next.parentTaskID = builder.id
    h.set(builder.id) { $0.status = .completed }
    h.tasks.append(next)
    h.gh.view("alex/darvis", "5", pullJSON(repo: "alex/darvis", number: 5, comments: [PRComment(id: "IC_5", author: "sol", body: "nit")]))
    await h.cycle(after: 11)
    try require(h.sent.last?.0 == next.id && h.sent.last?.1.contains("sol: nit") == true, "O4 the follow-up turn of the same worker gets it")

    let h3 = FollowHarness()
    h3.policy = .approve
    h3.worker("고치기", prompt: "캔버스 고쳐", thread: "t-fix", path: "/w/dash")
    h3.gh.folder("/w/dash", branch: "canvas-drop", origin: "https://github.com/alex/dash")
    h3.gh.view("alex/dash", "canvas-drop", pullJSON(number: 77, failed: false))
    h3.gh.view("alex/dash", "77", pullJSON(number: 77, failed: false))
    await h3.cycle()
    h3.gh.view("alex/dash", "77", pullJSON(number: 77, failed: false, comments: [PRComment(id: "IC_7", author: "bob", body: "여기 봐 줘")]))
    await h3.cycle()
    try require(h3.held.count == 1, "fixture: the branch PR's comment is held")
    h3.gh.view("alex/dash", "canvas-drop", "network timeout")
    await h3.cycle()
    try require(h3.watch.records.first?.state == .held && h3.watch.follows.map(\.target.number) == [77]
                && h3.watch.status == AgentPRWatch.readFailed, "V1 a failed branch read keeps the subscription and the held return")
    let h5 = FollowHarness()
    h5.policy = .approve
    h5.worker("고치기", prompt: "캔버스 고쳐", thread: "t-fix", path: "/w/dash")
    h5.gh.folder("/w/dash", branch: "canvas-drop", origin: "https://github.com/alex/dash")
    h5.gh.view("alex/dash", "canvas-drop", pullJSON(number: 77, failed: false))
    h5.gh.view("alex/dash", "77", pullJSON(number: 77, failed: false))
    await h5.cycle()
    h5.gh.view("alex/dash", "77", pullJSON(number: 77, failed: false, comments: [PRComment(id: "IC_7", author: "bob", body: "여기 봐 줘")]))
    await h5.cycle()
    try require(h5.held.count == 1, "fixture: the branch PR's comment is held")
    h5.gh.folder("/w/dash", branch: "other-branch", origin: "https://github.com/alex/dash")
    h5.watch.approve(h5.held[0])
    await h5.watch.step()
    try require(h5.sent.isEmpty && h5.watch.records.first?.state == .cancelled && h5.watch.follows.isEmpty,
                "V4 after a branch switch between polls the old PR's approved return is not sent")
    h3.gh.folder("/w/dash", branch: "other-branch", origin: "https://github.com/alex/dash")
    h3.gh.view("alex/dash", "other-branch", "network timeout")
    await h3.cycle()
    try require(h3.watch.follows.isEmpty && h3.watch.records.first?.state == .cancelled,
                "V3 after a branch switch a failed read follows nothing; the old PR's held return ends")
    let h6 = FollowHarness()
    let waiting = h6.worker("고치기", prompt: "캔버스 고쳐", thread: "t-fix", path: "/w/dash")
    h6.set(waiting.id) { $0.pendingApproval = CodexApprovalRequest(kind: .command, command: "npm test") }
    h6.gh.folder("/w/dash", branch: "canvas-drop", origin: "https://github.com/alex/dash")
    h6.gh.view("alex/dash", "canvas-drop", pullJSON(number: 77))
    h6.gh.view("alex/dash", "77", pullJSON(number: 77))
    await h6.cycle()
    try require(h6.sent.isEmpty && h6.watch.records.first?.state == .queued, "fixture: the branch PR's failed check waits behind the approval")
    func gitRuns() -> Int { h6.gh.calls.filter { $0.first == "/usr/bin/git" }.count }
    let before = gitRuns()
    for _ in 1...5 { h6.clock = h6.clock.addingTimeInterval(2); await h6.watch.step() }
    try require(gitRuns() == before, "V5 a queued return that cannot be sent runs no git per send pass (\(gitRuns() - before) runs)")
    h6.set(waiting.id) { $0.pendingApproval = nil }
    await h6.watch.step()
    try require(h6.sent.count == 1 && gitRuns() > before, "V5 once the turn can take it, the branch is read and the return is sent")
    let h4 = FollowHarness()
    h4.policy = .approve
    h4.worker("리뷰", prompt: "\(pr212) 리뷰", thread: "t-review")
    h4.gh.view("alex/dash", "212", pullJSON())
    await h4.cycle()
    h4.worker("빌드", prompt: "\(pr212) 끝나면 빌드", thread: "t-build")
    h4.watch.approve(h4.held[0])
    await h4.watch.step()
    try require(h4.sent.isEmpty && h4.watch.records.first?.state == .refused(TaskPRFollow.sharedReason),
                "V2 a PR a second worker followed since the last poll goes to neither")
}

@MainActor private func taskPRFollowRestartCheck() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-pr-follow-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let before = FollowHarness(store: PRFollowStore(directory: folder))
    let reviewer = before.worker("리뷰", prompt: "\(pr212) 리뷰", thread: "t-review")
    before.gh.view("alex/dash", "212", pullJSON())
    await before.cycle()
    let alice = PRComment(id: "IC_1", author: "alice", body: "README도 봐 주세요")
    before.gh.view("alex/dash", "212", pullJSON(comments: [alice]))
    await before.cycle(after: 11)
    try require(before.sent.count == 2 && before.sent[0].1.contains("CI가 실패") && before.sent[1].1.contains("alice:"),
                "fixture: the red check and alice's comment went to the worker before the quit")
    let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(PRFollowStore.fileName))) as? [String: Any]
    try require(stored?["baselines"] != nil && !(String(data: try Data(contentsOf: folder.appendingPathComponent(PRFollowStore.fileName)), encoding: .utf8) ?? "").contains("README"),
                "RS1 pr-follow.json holds the baseline and no PR comment text of a sent return")
    try require(PRFollowStore(directory: folder).loaded?.records.first?.events.first == .checkFailed(name: "mac", conclusion: "FAILURE", runID: "555", key: "212|aaaa1111|mac"),
                "RS1b a sent return keeps its failed check's name and run (이건 제가 맡을게요 reads them)")

    let after = FollowHarness(store: PRFollowStore(directory: folder))
    after.clock = before.clock.addingTimeInterval(30 * 60)
    var ended = reviewer
    ended.status = .unknown
    after.tasks = [ended]
    after.gh.view("alex/dash", "212", pullJSON(comments: [alice, PRComment(id: "IC_2", author: "bob", body: "테스트 하나 더 깨져요")]))
    try require(after.watch.records.count == 2 && after.watch.records.allSatisfy { $0.state == .sent },
                "RS2 the returns already sent come back from disk")
    await after.cycle()
    try require(after.sent.isEmpty, "RS3 with no worker at work nothing goes, and nothing is lost")
    var next = TaskRecord(kind: .codex, title: "리뷰 2", prompt: "계속", target: "codex", status: .running,
                          createdAt: after.clock, updatedAt: after.clock, threadID: "t-review")
    next.parentTaskID = reviewer.id
    after.tasks.append(next)
    await after.cycle(after: 11)
    try require(after.sent.count == 1 && after.sent[0].0 == next.id && after.sent[0].1.contains("bob: 테스트 하나 더 깨져요")
                && !after.sent[0].1.contains("CI가 실패") && !after.sent[0].1.contains("alice"),
                "RS4 the comment made while Darvis was down is returned once; the red check and alice's comment are not returned again (\(after.sent.map(\.1)))")
    await after.cycle(after: 11)
    await after.cycle(after: 11)
    try require(after.sent.count == 1, "RS5 and only once")
}

@MainActor private func taskPRFollowIntentCheck() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-pr-follow-intent-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(PRFollowStore.fileName)
    let h = FollowHarness(store: PRFollowStore(directory: folder))
    let reviewer = h.worker("리뷰", prompt: "\(pr212) 리뷰", thread: "t-review")
    h.gh.view("alex/dash", "212", pullJSON())
    var onDisk: AgentPRReturnRecord?
    h.watch.steer = { [unowned h] id, text, note in
        onDisk = (try? JSONDecoder().decode(PRFollowSnapshot.self, from: Data(contentsOf: file)))?.records.first { $0.steerID == note }
        h.sent.append((id, text)); h.notes.append(note)
    }
    await h.cycle()
    try require(h.sent.count == 1 && onDisk?.awaitsConfirmation == true && onDisk?.text == h.sent[0].1,
                "IN1 the return's 한마디 id and line are stored before the 한마디 is typed")
    try require(PRFollowStore(directory: folder).loaded?.records.first?.sendConfirmed == true, "IN2 and marked sent once the call came back")

    func stopped(note: UUID, noted: Bool, confirmed: Bool = true) async throws -> FollowHarness {
        let record = { () -> AgentPRReturnRecord in
            var record = AgentPRReturnRecord(id: "ab12cd34", agentPane: "thread:t-review", agentName: "리뷰", repo: "alex/dash",
                                             branch: "canvas-drop", number: 212, url: pr212, events: [], text: "[Darvis PR 알림 #ab12cd34] 줄",
                                             createdAt: h.clock, state: .sent)
            record.steerID = note; record.sendConfirmed = false; record.sentAt = h.clock; record.approved = true
            return record
        }()
        try PRFollowStore(directory: folder).save(PRFollowSnapshot(records: [record]))
        let r = FollowHarness(store: PRFollowStore(directory: folder))
        r.clock = h.clock.addingTimeInterval(20 * 60)
        var task = reviewer
        if noted { task.steerNotes = [SteerNote(id: note, text: record.text, createdAt: h.clock, sentAt: confirmed ? h.clock : nil,
                                               failure: confirmed ? nil : SteerNote.unconfirmed)] }
        r.tasks = [task]
        r.gh.view("alex/dash", "212", pullJSON(failed: false))
        await r.cycle()
        return r
    }
    let taken = UUID()
    let a = try await stopped(note: taken, noted: true)
    try require(a.sent.isEmpty && a.watch.records.first?.sendConfirmed == true && a.watch.records.first?.state == .sent,
                "IN3 a note the host marked sent is sent, never typed again")
    let unsure = try await stopped(note: UUID(), noted: true, confirmed: false)
    try require(unsure.sent.isEmpty && unsure.watch.records.first?.state == .refused(SteerNote.unconfirmed),
                "IN3b a note whose delivery is unknown is closed as not sent (never typed again, never counted as delivered)")
    let lost = UUID()
    let b = try await stopped(note: lost, noted: false)
    try require(b.sent.count == 1 && b.notes == [lost] && b.watch.records.first?.sendConfirmed == true,
                "IN4 a return the host never took is typed once, with its stored id (\(b.notes))")
    await b.cycle(after: 11)
    try require(b.sent.count == 1, "IN5 and not again")
}
