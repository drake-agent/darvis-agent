import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    struct CrossReviewContext {
        let root: URL, project: URL, logs: URL
        let codex: URL, claude: URL
        let store: TaskStore, host: HostClient
    }

    static func crossReviewCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-cross-review-" + UUID().uuidString)
        defer { if getenv("DARVIS_CROSS_REVIEW_KEEP") == nil { try? FileManager.default.removeItem(at: root) } else { print("kept \(root.path)") } }
        let project = root.appendingPathComponent("project"), logs = root.appendingPathComponent("logs")
        for folder in [project, logs] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let codex = root.appendingPathComponent("fake-codex.py"), claude = root.appendingPathComponent("fake-claude.py")
        try Data(crossReviewCodexFixture.utf8).write(to: codex)
        try Data(crossReviewClaudeFixture.utf8).write(to: claude)
        for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        try crossReviewGit(project, "init", "-q")
        try "first\n".write(to: project.appendingPathComponent("base.txt"), atomically: true, encoding: .utf8)
        try crossReviewGit(project, "add", ".")
        try crossReviewGit(project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base")
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude, approvalDirectory: root)
        let c = CrossReviewContext(root: root, project: project, logs: logs, codex: codex, claude: claude, store: store, host: host)

        let cases: [(String, (CrossReviewContext) async throws -> Void)] = [
            ("CR-1", crossReviewRules), ("CR-2", crossReviewCodexBuild), ("CR-3", crossReviewClaudeBuild),
            ("CR-4", crossReviewNone), ("CR-5", crossReviewOnce), ("CR-6", crossReviewWorktree),
            ("CR-7", crossReviewNotRun), ("CR-8", crossReviewCard), ("CR-9", crossReviewOldRecord),
            ("CR-10", crossReviewRename), ("CR-11", crossReviewQueuedAtRestart),
        ]
        var failed = 0
        for (name, run) in cases {
            do { try await run(c); print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
        }
        print("CROSS-REVIEW-CHECK ran=\(cases.count) failed=\(failed)")
        if failed > 0 { throw CheckError.failed("cross review: \(failed) failed") }
        print("CROSS_REVIEW_OK")
    }

    static func crossReviewRules(_ c: CrossReviewContext) async throws {
        try require(CrossReview.verdict("좋아요.\nREVIEW: clean") == .clean, "REVIEW: clean is clean")
        try require(CrossReview.verdict("a.swift:3 틀려요.\n`REVIEW: findings`\n") == .findings, "REVIEW: findings, also in backticks")
        try require(CrossReview.verdict("봤어요.") == .missing && CrossReview.verdict(nil) == .missing
                    && CrossReview.verdict("REVIEW: maybe") == .missing && CrossReview.verdict("REVIEW: clean\n그리고 더") == .missing,
                    "no line, no reply, another word or a line not last is missing")
        let id = UUID()
        try require(CrossReview.requestID(for: id) == CrossReview.requestID(for: id) && CrossReview.requestID(for: id) != CrossReview.requestID(for: UUID()),
                    "the review's request id is derived from the build task alone")
        try require(CrossReview.reviewer(of: .codex) == .claude && CrossReview.reviewer(of: .claude) == .codex, "Codex ↔ Claude Code")
        var task = TaskRecord(kind: .codex, title: "고치기", prompt: "고치기", target: "Codex", projectPath: c.project.path, status: .completed)
        task.agentOutcome = .succeeded
        try require(CrossReview.qualifies(task), "a completed 만들기 Codex task that succeeded qualifies")
        for change in [{ (t: inout TaskRecord) in t.agentOutcome = .failed }, { $0.agentOutcome = nil }, { $0.agentMode = .plan },
                       { $0.agentMode = .review }, { $0.agentConversation = true }, { $0.reviewOf = UUID() }, { $0.status = .failed },
                       { $0.externalAgentSession = AgentSession(kind: .codex, threadID: "t", title: "앱", directory: "/tmp", updatedAt: Date()) }] {
            var other = task
            change(&other)
            try require(!CrossReview.qualifies(other), "not qualifying: \(other.agentOutcome?.rawValue ?? "-") \(other.agentMode?.rawValue ?? "-") \(other.status.rawValue)")
        }
        task.crossReview = .init(state: .pending)
        try require(CrossReview.shownLine(task) == "Claude Code 리뷰 중", "pending line")
        task.crossReview = .init(state: .notRun, reason: CrossReview.Reason.diffEmpty)
        try require(CrossReview.shownLine(task) == "리뷰 안 함 · 바뀐 파일 없음", "not run line with its reason")
        let long = String(repeating: "+line\n", count: 5_000)
        let cut = CrossReview.cut(long)
        try require(cut.cut && cut.text.utf8.count < CrossReview.diffLimit + 200 && cut.text.contains("[cut:"), "a long diff is cut with a note")
        let prompt = CrossReview.prompt(build: task, diff: long, skipped: (0..<30).map { String(repeating: "d", count: 300) + "\($0)" })
        try require(prompt.utf8.count <= 24_000, "the prompt fits the coding draft limit (\(prompt.utf8.count))")
        let deep = (0..<20).map { String(repeating: "a/", count: 490) + "f\($0)" }
        let tight = CrossReview.prompt(build: task, diff: String(repeating: "+x\n", count: 9_000), skipped: deep)
        try require(tight.utf8.count <= 24_000 && tight.contains(CrossReview.cutMarker), "long skipped names: still fits, no crash (\(tight.utf8.count))")
        try require(prompt.contains("cut to its first part") && !prompt.contains("which is everything this task changed"),
                    "a cut diff is not called the whole change")
        task.crossReview = .init(state: .clean, partial: true)
        try require(CrossReview.shownLine(task) == "Claude Code 리뷰 · 문제 없음 · 일부만 봄", "a clean verdict on a cut diff says so")
        for path in [".docker/config.json", "deploy/.npmrc", "keys/server.pem", ".env.local", "home/.ssh/id_ed25519", ".aws/credentials"] {
            try require(CrossReview.credentialFile(path), "credential file: \(path)")
        }
        try require(!CrossReview.credentialFile("Sources/Config.swift") && !CrossReview.credentialFile("CLAUDE.md"), "plain files are not credential files")
        try require(CrossReview.credentialText("+    \"auth\": \"ZHJha2U6c2VjcmV0cGFzcw==\"") && !CrossReview.credentialText("+let auth = true")
                    && CrossReview.credentialText("-    \"auth\": \"ZHJha2U6c2VjcmV0cGFzcw==\"")
                    && CrossReview.credentialText("     \"auth\": \"ZHJha2U6c2VjcmV0cGFzcw==\""),
                    "a login stored as a config value is caught")
    }

    static func crossReviewCodexBuild(_ c: CrossReviewContext) async throws {
        try "alex's own edit\n".write(to: c.project.appendingPathComponent("base.txt"), atomically: true, encoding: .utf8)
        defer { try? crossReviewGit(c.project, "checkout", "--", "base.txt") }
        let build = try await crossReviewRun(c, kind: .codex, prompt: "WRITE:added.txt=new line VERDICT_CLEAN|WRITE:base.txt=agent edit")
        try require(build.agentOutcome == .succeeded && build.buildStart?.dirty == ["base.txt"], "the start state names the already-changed file")
        let settled = try await crossReviewSettled(c, build.id)
        let reviews = await crossReviewTasks(c, of: build.id)
        try require(reviews.count == 1, "exactly one review task (\(reviews.count), \(String(describing: settled.crossReview)))")
        let review = reviews[0]
        try require(review.kind == .claude && review.agentMode == .review && review.reviewOf == build.id && review.parentTaskID == nil
                    && review.projectPath == c.project.path && review.requestID == CrossReview.requestID(for: build.id),
                    "Claude Code reviews in 리뷰 mode, linked by reviewOf, in the project folder")
        try require(review.prompt.contains("+new line VERDICT_CLEAN") && review.prompt.contains("added.txt"), "the review prompt carries the run's diff")
        try require(!review.prompt.contains("+agent edit") && !review.prompt.contains("alex's own edit")
                    && review.prompt.contains("Left out (already changed before the task started, not part of this review): base.txt"),
                    "a file already changed at start is left out and named skipped")
        try require(settled.crossReview?.state == .clean && settled.crossReview?.reviewTaskID == review.id, "REVIEW: clean → clean on the build task")
        try crossReviewGit(c.project, "add", ".")
        try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "cr2")
    }

    static func crossReviewClaudeBuild(_ c: CrossReviewContext) async throws {
        let build = try await crossReviewRun(c, kind: .claude, prompt: "WRITE:claude.txt=risky VERDICT_FINDINGS")
        let settled = try await crossReviewSettled(c, build.id)
        let reviews = await crossReviewTasks(c, of: build.id)
        try require(reviews.count == 1 && reviews[0].kind == .codex && reviews[0].agentMode == .review, "one Codex review of a Claude Code build")
        try require(reviews[0].prompt.contains("+risky VERDICT_FINDINGS"), "Codex gets the diff")
        try require(settled.crossReview?.state == .findings, "REVIEW: findings → findings")
        try require(await crossReviewTasks(c, of: reviews[0].id).isEmpty && reviews[0].crossReview == nil, "a review task is not reviewed")
        try crossReviewGit(c.project, "add", ".")
        try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "cr3")
        let silent = try await crossReviewRun(c, kind: .codex, prompt: "WRITE:quiet.txt=VERDICT_NONE")
        try require(try await crossReviewSettled(c, silent.id).crossReview?.state == .missing, "no REVIEW line → missing")
        try crossReviewGit(c.project, "add", ".")
        try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "cr3b")
    }

    static func crossReviewNone(_ c: CrossReviewContext) async throws {
        var ids: [UUID] = []
        ids.append(try await crossReviewRun(c, kind: .codex, prompt: "WRITE:f1.txt=x|OUTCOME:failed").id)
        ids.append(try await crossReviewRun(c, kind: .claude, prompt: "WRITE:f2.txt=x|OUTCOME:none").id)
        ids.append(try await crossReviewRun(c, kind: .codex, prompt: "계획 세우기", mode: .plan).id)
        ids.append(try await crossReviewRun(c, kind: .claude, prompt: "변경 보기", mode: .review).id)
        try await Task.sleep(for: .milliseconds(600))
        for id in ids {
            let record = await c.store.get(id)
            try require(record?.crossReview == nil, "no review state on \(record?.title ?? "-")")
            try require(await crossReviewTasks(c, of: id).isEmpty, "no review task for \(record?.title ?? "-")")
        }
        let failed = await c.store.get(ids[0])
        try require(failed.map { ResultCard.Card($0).action } == "실패" && failed.map { ResultCard.Card($0).success } == false,
                    "a reported failure says 실패 on the result card")
        try crossReviewGit(c.project, "add", ".")
        try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "cr4")
    }

    static func crossReviewOnce(_ c: CrossReviewContext) async throws {
        let build = try await crossReviewRun(c, kind: .codex, prompt: "WRITE:once.txt=VERDICT_CLEAN")
        _ = try await crossReviewSettled(c, build.id)
        await c.host.crossReviewAfter(build.id)
        await c.host.crossReviewAfter(build.id)
        await c.host.resumeCrossReviews()
        let restarted = HostClient(store: c.store, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: c.claude,
                                   approvalDirectory: c.root)
        await restarted.resumeCrossReviews()
        try require(await crossReviewTasks(c, of: build.id).count == 1, "the same end twice and a restart: still one review")

        var request = TaskRequest(kind: .codex, prompt: "WRITE:later.txt=VERDICT_CLEAN", target: "Codex", projectPath: c.project.path)
        request.codexPrompt = .init(original: request.prompt, text: request.prompt)
        let lost = try await c.store.submit(request)
        try await c.store.setBuildStart(lost.id, generation: lost.generation,
                                        start: try crossReviewUnwrap(await AgentWorkspace.startState(c.project, worktree: false), "start state"))
        try "later\n".write(to: c.project.appendingPathComponent("later.txt"), atomically: true, encoding: .utf8)
        _ = try await c.store.update(lost.id, generation: lost.generation, status: .running, progress: "진행")
        _ = try await c.store.finishExecution(lost.id, generation: lost.generation, status: .completed, result: "했어요.", outcome: .succeeded)
        _ = try await c.store.markCrossReview(lost.id, expected: nil, state: .init(state: .pending))
        await restarted.resumeCrossReviews()
        await restarted.resumeCrossReviews()
        try require(try await crossReviewSettled(c, lost.id).crossReview?.state == .clean, "the lost review ran after the restart")
        try require(await crossReviewTasks(c, of: lost.id).count == 1, "and only once")
        try crossReviewGit(c.project, "add", ".")
        try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "cr5")
    }

    static func crossReviewWorktree(_ c: CrossReviewContext) async throws {
        var request = TaskRequest(kind: .codex, prompt: "WRITE:wt.txt=x", target: "Codex", projectPath: c.project.path)
        request.codexPrompt = .init(original: request.prompt, text: request.prompt)
        let build = try await c.store.submit(request)
        let folder = try crossReviewUnwrap(await AgentWorkspace.create(project: c.project, root: build.id), "worktree made")
        try await c.store.setBuildStart(build.id, generation: build.generation,
                                        start: try crossReviewUnwrap(await AgentWorkspace.startState(folder, worktree: true), "worktree start"))
        try "in the worktree\n".write(to: folder.appendingPathComponent("wt.txt"), atomically: true, encoding: .utf8)
        try "project folder only\n".write(to: c.project.appendingPathComponent("elsewhere.txt"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: c.project.appendingPathComponent("elsewhere.txt")) }
        _ = try await c.store.update(build.id, generation: build.generation, status: .running, progress: "진행", threadID: "thread-wt")
        let done = try await c.store.finishExecution(build.id, generation: build.generation, status: .completed, result: "했어요.", outcome: .succeeded)
        guard case .success(let prompt) = await c.host.crossReviewInput(done) else { throw CheckError.failed("worktree build gets a review prompt") }
        try require(prompt.contains("+in the worktree") && !prompt.contains("project folder only"), "the worktree's diff, not the project folder's")
        var followRequest = TaskRequest(kind: .codex, prompt: "결과만 확인해 줘", target: "Codex", projectPath: c.project.path, parentTaskID: build.id)
        followRequest.codexPrompt = .init(original: followRequest.prompt, text: followRequest.prompt)
        let follow = try await c.store.submit(followRequest)
        try await c.store.setBuildStart(follow.id, generation: follow.generation,
                                        start: try crossReviewUnwrap(await AgentWorkspace.startState(folder, worktree: true), "follow-up start"))
        _ = try await c.store.update(follow.id, generation: follow.generation, status: .running, progress: "진행")
        let followed = try await c.store.finishExecution(follow.id, generation: follow.generation, status: .completed, result: "확인했어요.", outcome: .succeeded)
        guard case .failure(let nothing) = await c.host.crossReviewInput(followed), nothing.text == CrossReview.Reason.diffEmpty else {
            throw CheckError.failed("a follow-up that changed nothing in the worktree is not reviewed again")
        }
        try FileManager.default.removeItem(at: folder)
        try crossReviewGit(c.project, "worktree", "prune")
        guard case .failure(let reason) = await c.host.crossReviewInput(done), reason.text == CrossReview.Reason.folderGone else {
            throw CheckError.failed("a removed worktree with its branch left is not reviewed")
        }
        await c.host.crossReviewAfter(build.id)
        let after = await c.store.get(build.id)
        let none = await crossReviewTasks(c, of: build.id).isEmpty
        try require(after?.crossReview?.state == .notRun && after?.crossReview?.reason == CrossReview.Reason.folderGone && none,
                    "stored as not run with its reason")
    }

    static func crossReviewNotRun(_ c: CrossReviewContext) async throws {
        func finished(_ prompt: String, start: Bool = true) async throws -> TaskRecord {
            var request = TaskRequest(kind: .codex, prompt: prompt, target: "Codex", projectPath: c.project.path)
            request.codexPrompt = .init(original: prompt, text: prompt)
            let record = try await c.store.submit(request)
            if start { try await c.store.setBuildStart(record.id, generation: record.generation,
                                                       start: try crossReviewUnwrap(await AgentWorkspace.startState(c.project, worktree: false), "start")) }
            _ = try await c.store.update(record.id, generation: record.generation, status: .running, progress: "진행")
            return try await c.store.finishExecution(record.id, generation: record.generation, status: .completed, result: "했어요.", outcome: .succeeded)
        }
        func reason(_ host: HostClient, _ record: TaskRecord) async -> String? {
            if case .failure(let skip) = await host.crossReviewInput(record) { return skip.text }
            return nil
        }
        let empty = try await finished("아무것도 안 바꿈")
        try require(await reason(c.host, empty) == CrossReview.Reason.diffEmpty, "an empty diff is not reviewed")
        await c.host.crossReviewAfter(empty.id)
        let stored = await c.store.get(empty.id)?.crossReview
        try require(stored?.state == .notRun && stored?.reason == CrossReview.Reason.diffEmpty, "stored as not run · 바뀐 파일 없음")
        try "x\n".write(to: c.project.appendingPathComponent("nostart.txt"), atomically: true, encoding: .utf8)
        let noStart = try await finished("기록 없음", start: false)
        try require(await reason(c.host, noStart) == CrossReview.Reason.noStart, "no recorded start: not reviewed")
        let lonely = HostClient(store: c.store, codexExecutable: c.codex, allowedProjects: [c.project], approvalDirectory: c.root)
        let missing = try await finished("리뷰어 없음")
        try require(await reason(lonely, missing) == CrossReview.Reason.agentMissing(.claude), "the other agent missing: not run")
        let secret = try await finished("키")
        let key = "sk-ant-api03-" + String(repeating: "Ab3x", count: 20)
        try "API_KEY=\(key)\n".write(to: c.project.appendingPathComponent("leak.env.txt"), atomically: true, encoding: .utf8)
        try require(await reason(c.host, secret) == CrossReview.Reason.secret, "a diff that looks like it holds a key is never sent")
        for name in ["nostart.txt", "leak.env.txt"] { try? FileManager.default.removeItem(at: c.project.appendingPathComponent(name)) }
        var forged = TaskRequest(kind: .codex, prompt: "봐 줘", target: "Codex", projectPath: c.project.path)
        forged.codexPrompt = .init(original: "봐 줘", text: "봐 줘")
        forged.reviewOf = empty.id
        var refused = false
        do { _ = try await c.host.submitCodex(forged) } catch DarvisError.invalidRequest { refused = true }
        try require(refused, "a client request carrying reviewOf is refused")
        let docker = try await finished("도커")
        try FileManager.default.createDirectory(at: c.project.appendingPathComponent(".docker"), withIntermediateDirectories: true)
        try "{\"auths\": {\"r.example\": {\"auth\": \"ZHJha2U6c2VjcmV0cGFzcw==\"}}}\n".write(to: c.project.appendingPathComponent(".docker/config.json"), atomically: true, encoding: .utf8)
        try require(await reason(c.host, docker) == CrossReview.Reason.secret, "a registry login file in the change is never sent")
        try? FileManager.default.removeItem(at: c.project.appendingPathComponent(".docker"))
        let deploy = c.project.appendingPathComponent("deploy")
        try FileManager.default.createDirectory(at: deploy, withIntermediateDirectories: true)
        let config = deploy.appendingPathComponent("config.json"), notes = c.project.appendingPathComponent("notes.txt")
        try "{\"auths\": {\"r.example\": {\n  \"auth\": \"ZHJha2U6c2VjcmV0cGFzcw==\"\n}}}\n".write(to: config, atomically: true, encoding: .utf8)
        try "keep\nANTHROPIC_API_KEY=\(key)\n".write(to: notes, atomically: true, encoding: .utf8)
        try crossReviewGit(c.project, "add", ".")
        try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "tracked logins")
        let edits: [(String, () throws -> Void)] = [
            ("로그아웃", { try "{\"auths\": {\"r.example\": {\n}}}\n".write(to: config, atomically: true, encoding: .utf8) }),
            ("키 지우기", { try "keep\n".write(to: notes, atomically: true, encoding: .utf8) }),
            ("문맥", { try "{\"auths\": {\"r.example\": {\n  \"auth\": \"ZHJha2U6c2VjcmV0cGFzcw==\"\n}}, \"currentContext\": \"desktop\"}\n"
                        .write(to: config, atomically: true, encoding: .utf8) }),
        ]
        for (prompt, edit) in edits {
            let build = try await finished(prompt)
            try edit()
            await c.host.crossReviewAfter(build.id)
            let tasks = await crossReviewTasks(c, of: build.id)
            try require(tasks.isEmpty, "\(prompt): no review task stores the login line (\(tasks.count) stored)")
            let stored = await c.store.get(build.id)?.crossReview
            try require(stored?.state == .notRun && stored?.reason == CrossReview.Reason.secret,
                        "\(prompt): stored as not run · 비밀처럼 보이는 내용")
            try require(await reason(c.host, build) == CrossReview.Reason.secret, "\(prompt): the login line is never sent")
            try crossReviewGit(c.project, "checkout", "--", ".")
        }
        try FileManager.default.removeItem(at: deploy)
        try FileManager.default.removeItem(at: notes)
        try crossReviewGit(c.project, "add", "-A")
        try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "drop tracked logins")
    }

    static func crossReviewCard(_ c: CrossReviewContext) async throws {
        var task = TaskRecord(kind: .codex, title: "테스트 고치기", prompt: "테스트 고치기", target: "Codex", status: .completed)
        task.agentOutcome = .succeeded
        task.crossReview = .init(state: .pending)
        let up = ResultCard.Card(task)
        try require(up.success && up.text == "✓ 테스트 고치기 · 결과 보기" && up.reviewLine == "Claude Code 리뷰 중", "pending review line on the card")
        try require(ResultCard.refreshed(up, in: [task]) == nil, "no change, no refresh")
        task.crossReview = .init(state: .clean, reviewTaskID: UUID())
        try require(ResultCard.refreshed(up, in: [task])?.reviewLine == "Claude Code 리뷰 · 문제 없음", "the card up follows the review's end")
        task.crossReview = .init(state: .findings)
        try require(AgentOutcome.shownProgress(task) == "Claude Code 리뷰 · 지적 있음" && TaskCard.showsProgressRow(task, showsWorkDetails: false),
                    "the task card shows the review line, also the phone's simple card")
        task.agentOutcome = .failed
        task.progress = AgentOutcome.failedProgress
        task.crossReview = nil
        let failed = ResultCard.Card(task)
        try require(!failed.success && failed.text == "✗ 테스트 고치기 · 실패", "a reported failure: ✗ … · 실패 ('\(failed.text)')")
        var reviewTask = TaskRecord(kind: .claude, title: "Cross review", prompt: "p", target: "Claude Code", status: .completed)
        reviewTask.reviewOf = task.id
        try require(ResultCard.finished(in: [reviewTask], previous: [reviewTask.id: .running]).isEmpty && AnswerStrip.line(for: reviewTask) == nil,
                    "a review task brings no card and no notch line")
        var ended = task
        ended.crossReview = .init(state: .findings)
        try require(ResultCard.reviewed(in: [ended], previous: [task.id: .pending]).map(\.id) == [task.id]
                    && ResultCard.reviewed(in: [ended], previous: [task.id: .findings]).isEmpty, "a build whose review just ended is shown again, once")
        var phone = task
        phone.crossReview = .init(state: .notRun, reason: CrossReview.Reason.diffEmpty)
        phone.buildStart = BuildStart(directory: "/tmp/p", head: "abc", dirty: ["a"], worktree: false)
        let sent = PhoneTaskFilter.record(phone)
        try require(sent.crossReview?.state == .notRun && sent.crossReview?.reason == nil && sent.buildStart == nil, "phone: state only")
    }

    static func crossReviewRename(_ c: CrossReviewContext) async throws {
        try "tracked\n".write(to: c.project.appendingPathComponent("old.txt"), atomically: true, encoding: .utf8)
        try crossReviewGit(c.project, "add", ".")
        try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "old")
        try "tracked\nalex private edit\n".write(to: c.project.appendingPathComponent("old.txt"), atomically: true, encoding: .utf8)
        var request = TaskRequest(kind: .codex, prompt: "이름 바꾸기", target: "Codex", projectPath: c.project.path)
        request.codexPrompt = .init(original: request.prompt, text: request.prompt)
        let build = try await c.store.submit(request)
        try await c.store.setBuildStart(build.id, generation: build.generation,
                                        start: try crossReviewUnwrap(await AgentWorkspace.startState(c.project, worktree: false), "start"))
        try crossReviewGit(c.project, "mv", "old.txt", "new.txt")
        try crossReviewGit(c.project, "add", "-A")
        try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "rename")
        try "own change\n".write(to: c.project.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
        _ = try await c.store.update(build.id, generation: build.generation, status: .running, progress: "진행")
        let done = try await c.store.finishExecution(build.id, generation: build.generation, status: .completed, result: "했어요.", outcome: .succeeded)
        guard case .failure(let skip) = await c.host.crossReviewInput(done), skip.text == CrossReview.Reason.startFileMoved else {
            throw CheckError.failed("a file changed before the run and then moved: no review, so Alex's edit under the new name is never sent")
        }
        try crossReviewGit(c.project, "add", "-A")
        try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "cr10")
        try "keep\n".write(to: c.project.appendingPathComponent("kept.txt"), atomically: true, encoding: .utf8)
        try crossReviewGit(c.project, "add", ".")
        try crossReviewGit(c.project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "kept")
        try "keep\nlet alexSecretPlan = 42\nfunc alexUnshippedIdea() {}\n".write(to: c.project.appendingPathComponent("kept.txt"), atomically: true, encoding: .utf8)
        var shimRequest = TaskRequest(kind: .codex, prompt: "옮기기", target: "Codex", projectPath: c.project.path)
        shimRequest.codexPrompt = .init(original: shimRequest.prompt, text: shimRequest.prompt)
        let shim = try await c.store.submit(shimRequest)
        try await c.store.setBuildStart(shim.id, generation: shim.generation,
                                        start: try crossReviewUnwrap(await AgentWorkspace.startState(c.project, worktree: false), "start"))
        try "let alexSecretPlan = 42\nfunc alexUnshippedIdea() {}\n".write(to: c.project.appendingPathComponent("moved.swift"), atomically: true, encoding: .utf8)
        try "shim\n".write(to: c.project.appendingPathComponent("kept.txt"), atomically: true, encoding: .utf8)
        _ = try await c.store.update(shim.id, generation: shim.generation, status: .running, progress: "진행")
        let shimDone = try await c.store.finishExecution(shim.id, generation: shim.generation, status: .completed, result: "했어요.", outcome: .succeeded)
        guard case .failure(let carried) = await c.host.crossReviewInput(shimDone), carried.text == CrossReview.Reason.startFileMoved else {
            throw CheckError.failed("his edit copied into a new file (old path kept) is not sent")
        }
        try crossReviewGit(c.project, "checkout", "--", "kept.txt")
        try? FileManager.default.removeItem(at: c.project.appendingPathComponent("moved.swift"))
    }

    static func crossReviewQueuedAtRestart(_ c: CrossReviewContext) async throws {
        let folder = c.root.appendingPathComponent("store-restart", isDirectory: true)
        let first = try TaskStore(directory: folder)
        var request = TaskRequest(kind: .codex, prompt: "WRITE:x=VERDICT_CLEAN", target: "Codex", projectPath: c.project.path)
        request.codexPrompt = .init(original: request.prompt, text: request.prompt)
        let build = try await first.submit(request)
        _ = try await first.update(build.id, generation: build.generation, status: .running, progress: "진행")
        _ = try await first.finishExecution(build.id, generation: build.generation, status: .completed, result: "했어요.", outcome: .succeeded)
        _ = try await first.markCrossReview(build.id, expected: nil, state: .init(state: .pending))
        let prompt = "Cross review\n```diff\n+VERDICT_CLEAN\n```"
        var review = TaskRequest(requestID: CrossReview.requestID(for: build.id), kind: .claude, prompt: prompt, target: "Claude Code", projectPath: c.project.path)
        review.codexPrompt = .init(original: prompt, text: prompt)
        review.agentMode = AgentMode.review.rawValue
        review.reviewOf = build.id
        review.resumable = true
        _ = try await first.submit(review)
        let reopened = try TaskStore(directory: folder)
        try require(await reopened.crossReviewTask(of: build.id)?.status == .queued, "a stored review that never started stays queued over a restart")
        let host = HostClient(store: reopened, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: c.claude, approvalDirectory: c.root)
        await host.resumeReceived()
        await host.resumeCrossReviews()
        await host.resumeCrossReviews()
        let settled = try await inputRecord(reopened, id: build.id) { $0.crossReview.map { $0.state != .pending } == true }
        try require(settled.crossReview?.state == .clean, "it ran after the restart: \(String(describing: settled.crossReview))")
        try require(await reopened.all().filter { $0.reviewOf == build.id }.count == 1, "once")
    }

    static func crossReviewOldRecord(_ c: CrossReviewContext) async throws {
        let record = TaskRecord(kind: .codex, title: "옛 작업", prompt: "옛 작업", target: "Codex", projectPath: "/tmp/p", status: .completed)
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as! [String: Any]
        for key in ["reviewOf", "crossReview", "buildStart"] { object.removeValue(forKey: key) }
        let old = try JSONDecoder().decode(TaskRecord.self, from: JSONSerialization.data(withJSONObject: object))
        try require(old.reviewOf == nil && old.crossReview == nil && old.buildStart == nil && old.id == record.id, "an older record decodes")
    }

    static func crossReviewGit(_ folder: URL, _ arguments: String...) throws {
        let result = ChildProcess.spawnBlocking(.init(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", folder.path] + arguments,
                                                      environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
        try require(result.status == 0, "git \(arguments.joined(separator: " ")): \(result.output)")
    }

    static func crossReviewRun(_ c: CrossReviewContext, kind: TaskKind, prompt: String, mode: AgentMode? = nil) async throws -> TaskRecord {
        var request = TaskRequest(kind: kind, prompt: prompt, target: kind.agentTitle, projectPath: c.project.path)
        request.codexPrompt = .init(original: prompt, text: prompt)
        request.agentMode = mode?.rawValue
        let task = kind == .codex ? try await c.host.submitCodex(request) : try await c.host.submit(request)
        let record = try await inputRecord(c.store, id: task.id) { $0.status.isTerminal }
        guard record.status == .completed else { throw CheckError.failed("\(prompt) ended \(record.status.rawValue): \(record.error ?? "")") }
        return record
    }

    static func crossReviewSettled(_ c: CrossReviewContext, _ id: UUID) async throws -> TaskRecord {
        try await inputRecord(c.store, id: id) { $0.crossReview.map { $0.state != .pending } == true }
    }

    static func crossReviewTasks(_ c: CrossReviewContext, of build: UUID) async -> [TaskRecord] {
        await c.store.all().filter { $0.reviewOf == build }
    }

    static func crossReviewUnwrap<T>(_ value: T?, _ label: String) throws -> T {
        guard let value else { throw CheckError.failed(label) }
        return value
    }

    static var crossReviewFixtureCommon: String { #"""
def build_or_review(text, cwd, review):
 if review:
  log('reviews.jsonl',{'prompt':text})
  if 'VERDICT_CLEAN' in text: return '문제 없어요.\nREVIEW: clean\nDARVIS-OUTCOME: succeeded'
  if 'VERDICT_FINDINGS' in text: return 'claude.txt:1 위험해요.\nREVIEW: findings\nDARVIS-OUTCOME: succeeded'
  return '봤어요.\nDARVIS-OUTCOME: succeeded'
 outcome='succeeded'
 for item in text.split('|'):
  if item.startswith('WRITE:'):
   name,body=item[6:].split('=',1)
   with open(os.path.join(cwd,name),'w') as f:f.write(body+'\n')
  if item.startswith('OUTCOME:'):outcome=item[8:]
 return '했어요.' if outcome=='none' else '했어요.\nDARVIS-OUTCOME: '+outcome
"""# }

    static var crossReviewCodexFixture: String { #"""
#!/usr/bin/python3
import json,os,sys,uuid
logs=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logs')
def emit(x):print(json.dumps(x,ensure_ascii=False),flush=True)
def log(name,value):
 with open(os.path.join(logs,name),'a') as f:f.write(json.dumps(value,ensure_ascii=False)+'\n')
"""# + "\n" + crossReviewFixtureCommon + "\n" + #"""
thread='';cwd=os.getcwd();review=False
for line in sys.stdin:
 v=json.loads(line);method=v.get('method');p=v.get('params',{})
 if method=='initialize':emit({'id':v['id'],'result':{}})
 elif method=='config/read':emit({'id':v['id'],'result':{'config':{}}})
 elif method in ['thread/start','thread/resume']:
  cwd=p.get('cwd',cwd);review='Review mode' in (p.get('developerInstructions') or '')
  thread=p.get('threadId',str(uuid.uuid4()));emit({'id':v['id'],'result':{'thread':{'id':thread}}})
 elif method=='turn/start':
  text=p['input'][0]['text'];turn=str(uuid.uuid4());emit({'id':v['id'],'result':{'turn':{'id':turn}}})
  params={'threadId':thread,'turnId':turn}
  final=build_or_review(text,cwd,review)
  emit({'method':'item/completed','params':dict(params,item={'id':'answer-'+turn,'type':'agentMessage','phase':'final_answer','text':final})})
  emit({'method':'turn/completed','params':dict(params,turn={'id':turn,'status':'completed'})})
"""# }

    static var crossReviewClaudeFixture: String { #"""
#!/usr/bin/env python3
import json,os,sys
logs=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logs')
args=sys.argv[1:]
def log(name,value):
 with open(os.path.join(logs,name),'a') as f:f.write(json.dumps(value,ensure_ascii=False)+'\n')
def emit(value):print(json.dumps(value,ensure_ascii=False),flush=True)
"""# + "\n" + crossReviewFixtureCommon + "\n" + #"""
session=args[args.index('--session-id')+1] if '--session-id' in args else args[args.index('--resume')+1]
system=args[args.index('--append-system-prompt')+1] if '--append-system-prompt' in args else ''
init=json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id'],'response':{}}})
prompt=json.loads(sys.stdin.readline())['message']['content']
emit({'type':'system','subtype':'init','session_id':session,'cwd':os.getcwd(),'tools':[],'mcp_servers':[],'permissionMode':'default'})
final=build_or_review(prompt,os.getcwd(),'Review mode' in system)
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':final}]}})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':final,'permission_denials':[]})
"""# }
}
