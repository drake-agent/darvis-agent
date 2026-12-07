import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    struct TeamRunContext {
        let root: URL, project: URL, logs: URL
        let codex: URL, claude: URL
        let store: TaskStore, host: HostClient
    }

    static func teamRunCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-team-run-" + UUID().uuidString)
        defer { if getenv("DARVIS_TEAM_RUN_KEEP") == nil { try? FileManager.default.removeItem(at: root) } else { print("kept \(root.path)") } }
        let project = root.appendingPathComponent("project"), logs = root.appendingPathComponent("logs")
        for folder in [project, logs] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let codex = root.appendingPathComponent("fake-codex.py"), claude = root.appendingPathComponent("fake-claude.py")
        try Data(teamRunCodexFixture.utf8).write(to: codex)
        try Data(teamRunClaudeFixture.utf8).write(to: claude)
        for script in [codex, claude] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        try crossReviewGit(project, "init", "-q")
        try "first\n".write(to: project.appendingPathComponent("base.txt"), atomically: true, encoding: .utf8)
        try "store/*.swift\n".write(to: project.appendingPathComponent(Attention.riskFileName), atomically: true, encoding: .utf8)
        try crossReviewGit(project, "add", ".")
        try crossReviewGit(project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base")
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude, approvalDirectory: root,
                              keepGoing: false, teamRun: { true })
        let c = TeamRunContext(root: root, project: project, logs: logs, codex: codex, claude: claude, store: store, host: host)

        let cases: [(String, (TeamRunContext) async throws -> Void)] = [
            ("TR-1", teamRunRules), ("TR-2", teamRunAttack), ("TR-3", teamRunFixCodex), ("TR-4", teamRunTwoPasses),
            ("TR-5", teamRunFixClaude), ("TR-6", teamRunAttackRestart), ("TR-7", teamRunFixRestart), ("TR-8", teamRunOff),
            ("TR-9", teamRunAgentMissing), ("TR-10", teamRunRecheckRestart), ("TR-11", teamRunRecheckSecret),
            ("TR-12", teamRunQuotaCircuitBreaker),
        ]
        var failed = 0
        for (name, run) in cases {
            do { try await run(c); print("PASS \(name)") }
            catch { failed += 1; print("FAIL \(name): \(error)") }
            try? crossReviewGit(project, "add", "-A")
            try? crossReviewGit(project, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", name, "--allow-empty")
        }
        print("TEAM-RUN-CHECK ran=\(cases.count) failed=\(failed)")
        if failed > 0 { throw CheckError.failed("team run: \(failed) failed") }
        print("TEAM_RUN_OK")
    }

    static func teamRunRules(_ c: TeamRunContext) async throws {
        let reply = "읽었어요.\n- A1 [race] one record per save | two saves at once | one record | 200 seeded orderings\n`A2 [Data-Loss] kept | quit mid-write | kept | kill test`\nB3 [race] not a case\nATTACK: cases\nDARVIS-OUTCOME: succeeded"
        let cases = try crossReviewUnwrap(TeamRun.cases(reply), "cases parsed")
        try require(cases.components(separatedBy: "\n").count == 2 && cases.hasPrefix("A1 [race] one record") && cases.contains("A2 [data-loss] kept"),
                    "two A<n> lines, kinds normalized: \(cases)")
        try require(TeamRun.cases("ATTACK: none\nDARVIS-OUTCOME: succeeded") == nil, "no case lines: nil")
        let many = (1...12).map { "A\($0) [logic] x | y | z | t" }.joined(separator: "\n")
        try require(TeamRun.cases(many)?.components(separatedBy: "\n").count == TeamRun.caseLimit, "at most \(TeamRun.caseLimit) cases")
        let build = TeamRun.buildPrompt("고쳐 줘", cases: cases, attacker: .claude)
        try require(build.hasPrefix("고쳐 줘") && build.contains("first write a test that fails") && build.contains("A2 [data-loss]"),
                    "the build prompt keeps the request and adds the cases")
        try require(TeamRun.buildPrompt("고쳐 줘", cases: nil, attacker: .claude) == "고쳐 줘", "no cases: the prompt as it was")
        let big = TeamRun.recheckPrompt(findings: String(repeating: "f", count: 7_810), diff: String(repeating: "+x\n", count: 5_323),
                                        skipped: [], builder: .codex)
        try require(big.utf8.count <= 24_000 && big.contains(CrossReview.cutMarker), "pass 2 fits the draft limit with long findings (\(big.utf8.count))")
        let findings = TeamRun.findings("a.swift:3 틀려요.\nREVIEW: findings\nDARVIS-OUTCOME: succeeded")
        try require(findings == "a.swift:3 틀려요.", "findings without the verdict and outcome lines: \(findings)")
        let id = UUID()
        try require(TeamRun.requestID(for: id, step: .fix) == TeamRun.requestID(for: id, step: .fix)
                    && TeamRun.requestID(for: id, step: .fix) != TeamRun.requestID(for: id, step: .recheck)
                    && TeamRun.requestID(for: id, step: .attack) != CrossReview.requestID(for: id), "step request ids are derived per build and step")
        var task = TaskRecord(kind: .codex, title: "t", prompt: "t", target: "Codex", status: .running)
        task.teamRun = TeamRunState(attack: .done)
        try require(TeamRun.steps(task).map(\.word) == ["공격", "만들기", "리뷰", "고치기", "재리뷰"]
                    && TeamRun.steps(task).map(\.mark) == [.done, .now, .pending, .pending, .pending], "running build: 공격 ✓ 만들기 ▸")
        task.status = .completed; task.agentOutcome = .succeeded
        task.crossReview = .init(state: .findings); task.teamRun?.fix = .pending
        try require(TeamRun.steps(task).map(\.mark) == [.done, .done, .done, .now, .pending] && !CodingFanIn.reviewFinal(task),
                    "fixing: 고치기 ▸, the verdict waits")
        task.teamRun?.fix = .done; task.teamRun?.recheck = .done; task.crossReview = .init(state: .clean)
        try require(TeamRun.steps(task).map(\.mark) == [.done, .done, .done, .done, .done] && CodingFanIn.reviewFinal(task)
                    && CrossReview.shownLine(task) == "Claude Code 재리뷰 · 문제 없음", "after pass 2: all ✓ and the 재리뷰 line")
        var clean = TaskRecord(kind: .codex, title: "t", prompt: "t", target: "Codex", status: .completed)
        clean.teamRun = TeamRunState(attack: .failed); clean.crossReview = .init(state: .clean)
        try require(TeamRun.steps(clean).map(\.mark) == [.failed, .done, .done, .skipped, .skipped], "clean at pass 1: no fix round")
        try require(TeamRun.steps(TaskRecord(kind: .codex, title: "t", prompt: "t", target: "Codex")).isEmpty, "no team run: no steps")
        var phone = task
        phone.teamRun = TeamRunState(attack: .done, cases: "A1 [race] x", fix: .done, recheck: .done, reason: "r")
        let sent = PhoneTaskFilter.record(phone).teamRun
        try require(sent?.attack == .done && sent?.recheck == .done && sent?.cases == nil && sent?.reason == nil,
                    "phone: phases only")
        try require(!CrossReview.qualifies({ var t = task; t.teamOf = TeamRunLink(build: id, step: .fix); return t }())
                    && !Attention.eligible({ var t = task; t.teamOf = TeamRunLink(build: id, step: .fix); return t }()),
                    "a team step is never reviewed or judged on its own")
    }

    static func teamRunAttack(_ c: TeamRunContext) async throws {
        let build = try await teamRunStart(c, kind: .codex, prompt: "WRITE:a.txt=fine")
        let settled = try await teamRunSettled(c, build.id)
        let attacks = await c.store.all().filter { $0.teamOf == TeamRunLink(build: build.id, step: .attack) }
        try require(attacks.count == 1 && attacks[0].kind == .claude && attacks[0].agentMode == .review && attacks[0].reviewOf == build.id
                    && attacks[0].requestID == TeamRun.requestID(for: build.id, step: .attack), "one Claude Code attack in 리뷰 mode")
        try require(attacks[0].prompt.contains("WRITE:a.txt=fine") && attacks[0].prompt.contains("A<n> [race|data-loss|approval|security|logic]"),
                    "the attack gets the build's request and the case form")
        try require(settled.teamRun?.attack == .done && settled.teamRun?.cases?.hasPrefix("A1 [race]") == true, "the cases are stored on the build")
        let builds = teamRunLog(c, "codex-turns.jsonl").filter { ($0["text"] as? String)?.contains("WRITE:a.txt=fine") == true }
        try require(builds.count == 1, "the build ran once (\(builds.count))")
        let sent = builds[0]["text"] as? String ?? ""
        try require(sent.contains("A1 [race] two saves keep one record") && sent.contains("first write a test that fails"),
                    "the build's prompt carries the attack's cases")
        try require(settled.crossReview?.state == .clean && settled.teamRun?.fix == nil && settled.attention != nil,
                    "clean review: no fix round, and the verdict is judged")
        await c.host.crossReviewAfter(build.id)
        await c.host.resumeTeamRuns()
        try require(await c.store.all().filter { $0.teamOf?.build == build.id }.count == 1, "seen again and resumed: still one attack")
    }

    static func teamRunFixCodex(_ c: TeamRunContext) async throws {
        let build = try await teamRunStart(c, kind: .codex, prompt: "WRITE:b.txt=BUG_MARK")
        let settled = try await teamRunSettled(c, build.id)
        let fixes = await c.store.all().filter { $0.teamOf == TeamRunLink(build: build.id, step: .fix) }
        let rechecks = await c.store.all().filter { $0.teamOf == TeamRunLink(build: build.id, step: .recheck) }
        let review = try crossReviewUnwrap(await c.store.crossReviewTask(of: build.id), "pass 1 review")
        try require(fixes.count == 1 && rechecks.count == 1, "one fix and one pass 2 (\(fixes.count), \(rechecks.count))")
        let fix = fixes[0], recheck = rechecks[0]
        try require(fix.kind == .codex && fix.parentTaskID == build.id && (fix.agentMode ?? .build) == .build && fix.crossReview == nil,
                    "the fix is a follow-up of the build in its own agent, never reviewed on its own")
        let buildThread = try crossReviewUnwrap(settled.threadID, "build thread")
        let resumed = teamRunLog(c, "codex-threads.jsonl").filter { $0["method"] as? String == "thread/resume" }.compactMap { $0["thread"] as? String }
        try require(resumed.contains(buildThread) && fix.threadID == buildThread, "Codex resumed the build's own thread \(buildThread): \(resumed)")
        try require(fix.prompt.contains("BUG_MARK") && !fix.prompt.contains("WRITE:") && !fix.prompt.contains("```diff"),
                    "the fix gets the findings only (no request, no diff)")
        let reviewSession = try crossReviewUnwrap(review.threadID, "review session")
        let claudeRuns = teamRunLog(c, "claude-args.jsonl")
        try require(claudeRuns.contains { ($0["resume"] as? String) == reviewSession && ($0["prompt"] as? String)?.contains("Pass 2") == true },
                    "Claude Code resumed its own review session \(reviewSession) for pass 2")
        try require(recheck.parentTaskID == review.id && recheck.reviewOf == build.id && recheck.agentMode == .review, "pass 2 follows the review task")
        try require(recheck.prompt.contains("+FIXED_MARK") && recheck.prompt.contains("Your earlier findings") && recheck.prompt.contains("b.txt:1 BUG_MARK"),
                    "pass 2 gets the run's change as it is now (read like pass 1) and its earlier findings")
        try require(settled.crossReview?.state == .clean && settled.crossReview?.reviewTaskID == recheck.id
                    && settled.teamRun?.fix == .done && settled.teamRun?.recheck == .done, "pass 2's verdict stands: clean")
        try require(CrossReview.shownLine(settled) == "Claude Code 재리뷰 · 문제 없음" && settled.attention != nil, "card line and verdict after pass 2")
    }

    static func teamRunTwoPasses(_ c: TeamRunContext) async throws {
        let build = try await teamRunStart(c, kind: .codex, prompt: "WRITE:c.txt=BUG_MARK STILL_BAD")
        let settled = try await teamRunSettled(c, build.id)
        try await Task.sleep(for: .milliseconds(500))
        let steps = await c.store.all().filter { $0.teamOf?.build == build.id }
        try require(steps.filter { $0.teamOf?.step == .fix }.count == 1 && steps.filter { $0.teamOf?.step == .recheck }.count == 1,
                    "one fix and one pass 2, never more")
        try require(settled.crossReview?.state == .findings && settled.teamRun?.recheck == .done, "pass 2 found it again: findings stand")
        try require(settled.attention?.kind == .look && settled.attention?.reason == .reviewFindings, "Attention: look · 리뷰 지적")
        await c.host.crossReviewAfter(build.id)
        await c.host.resumeTeamRuns()
        try require(await c.store.all().filter { $0.teamOf?.build == build.id }.count == steps.count, "seen again: nothing new")
    }

    static func teamRunFixClaude(_ c: TeamRunContext) async throws {
        let build = try await teamRunStart(c, kind: .claude, prompt: "WRITE:d.txt=BUG_MARK")
        let settled = try await teamRunSettled(c, build.id)
        let session = try crossReviewUnwrap(settled.threadID, "build session")
        let fix = try crossReviewUnwrap(await c.store.teamTask(of: build.id, step: .fix), "fix")
        try require(fix.kind == .claude && teamRunLog(c, "claude-args.jsonl").contains {
            ($0["resume"] as? String) == session && ($0["prompt"] as? String)?.contains("Cross review of your change") == true
        }, "Claude Code resumed the build's own session \(session) with the findings")
        let review = try crossReviewUnwrap(await c.store.crossReviewTask(of: build.id), "review")
        let reviewThread = try crossReviewUnwrap(review.threadID, "review thread")
        try require(teamRunLog(c, "codex-threads.jsonl").contains { $0["method"] as? String == "thread/resume" && $0["thread"] as? String == reviewThread },
                    "Codex resumed its own review thread for pass 2")
        try require(settled.crossReview?.state == .clean && settled.teamRun?.recheck == .done, "pass 2 clean")
    }

    static func teamRunAttackRestart(_ c: TeamRunContext) async throws {
        let folder = c.root.appendingPathComponent("store-attack-restart", isDirectory: true)
        let first = try TaskStore(directory: folder)
        var request = TaskRequest(kind: .codex, prompt: "WRITE:e.txt=restart", target: "Codex", projectPath: c.project.path)
        request.codexPrompt = .init(original: request.prompt, text: request.prompt)
        let build = try await first.submit(request)
        _ = try await first.markTeamRun(build.id, step: .attack, expected: nil, to: .pending)
        let prompt = TeamRun.attackPrompt(build: build)
        var attack = TaskRequest(requestID: TeamRun.requestID(for: build.id, step: .attack), kind: .claude, prompt: prompt, target: "Claude Code",
                                 projectPath: c.project.path)
        attack.codexPrompt = .init(original: prompt, text: prompt)
        attack.agentMode = AgentMode.review.rawValue
        attack.reviewOf = build.id
        attack.teamOf = TeamRunLink(build: build.id, step: .attack)
        attack.resumable = true
        _ = try await first.submit(attack)
        let reopened = try TaskStore(directory: folder)
        let heldAttack = await reopened.teamTask(of: build.id, step: .attack)
        try require(await reopened.get(build.id)?.status == .queued && heldAttack?.status == .queued,
                    "the held build and its attack stay queued over a restart")
        let host = HostClient(store: reopened, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: c.claude,
                              approvalDirectory: c.root, keepGoing: false, teamRun: { true })
        await host.resumeReceived()
        await host.resumeTeamRuns()
        await host.resumeTeamRuns()
        let done = try await teamRunWait(reopened, build.id) { $0.status.isTerminal }
        try require(done.status == .completed && done.teamRun?.attack == .done, "the build ran after its attack")
        try require(await reopened.all().filter { $0.teamOf?.build == build.id && $0.teamOf?.step == .attack }.count == 1, "one attack")
        let runs = teamRunLog(c, "codex-turns.jsonl").filter { ($0["text"] as? String)?.contains("WRITE:e.txt=restart") == true }
        try require(runs.count == 1 && (runs[0]["text"] as? String)?.contains("A1 [race]") == true, "one build run, with the cases (\(runs.count))")
        _ = try await teamRunSettled(TeamRunContext(root: c.root, project: c.project, logs: c.logs, codex: c.codex, claude: c.claude,
                                                    store: reopened, host: host), build.id)
    }

    static func teamRunFixRestart(_ c: TeamRunContext) async throws {
        let folder = c.root.appendingPathComponent("store-fix-restart", isDirectory: true)
        let plain = try TaskStore(directory: folder)
        let quiet = HostClient(store: plain, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: c.claude,
                               approvalDirectory: c.root, keepGoing: false)
        let quietContext = TeamRunContext(root: c.root, project: c.project, logs: c.logs, codex: c.codex, claude: c.claude, store: plain, host: quiet)
        let build = try await teamRunStart(quietContext, kind: .codex, prompt: "WRITE:f.txt=BUG_MARK")
        let reviewed = try await teamRunSettled(quietContext, build.id)
        try require(reviewed.crossReview?.state == .findings && reviewed.teamRun == nil, "team run off: findings stand, no team run")
        _ = try await plain.markTeamRun(build.id, step: .fix, expected: nil, to: .pending)
        let review = try crossReviewUnwrap(await plain.crossReviewTask(of: build.id), "review")
        let prompt = TeamRun.fixPrompt(findings: TeamRun.findings(review.result), reviewer: .claude)
        var fix = TaskRequest(requestID: TeamRun.requestID(for: build.id, step: .fix), kind: .codex, prompt: prompt, target: "Codex",
                              projectPath: c.project.path, parentTaskID: build.id)
        fix.teamOf = TeamRunLink(build: build.id, step: .fix)
        fix.resumable = true
        _ = try await plain.submit(fix)
        let reopened = try TaskStore(directory: folder)
        try require(await reopened.teamTask(of: build.id, step: .fix)?.status == .queued, "the stored fix stays queued over a restart")
        let host = HostClient(store: reopened, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: c.claude,
                              approvalDirectory: c.root, keepGoing: false, teamRun: { true })
        let before = teamRunLog(c, "codex-threads.jsonl").count
        await host.resumeTeamRuns()
        await host.resumeTeamRuns()
        let settled = try await teamRunSettled(TeamRunContext(root: c.root, project: c.project, logs: c.logs, codex: c.codex, claude: c.claude,
                                                              store: reopened, host: host), build.id)
        let resumes = teamRunLog(c, "codex-threads.jsonl").dropFirst(before).filter { $0["method"] as? String == "thread/resume" }
        try require(resumes.count == 1 && resumes[0]["thread"] as? String == build.threadID, "the fix ran once, in the build's own thread")
        try require(await reopened.all().filter { $0.teamOf?.build == build.id }.count == 2, "one fix and one pass 2")
        try require(settled.crossReview?.state == .clean && settled.teamRun?.recheck == .done, "pass 2 ran after the restart")
    }

    static func teamRunOff(_ c: TeamRunContext) async throws {
        let off = HostClient(store: c.store, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: c.claude,
                             approvalDirectory: c.root, keepGoing: false, teamRun: { false })
        let context = TeamRunContext(root: c.root, project: c.project, logs: c.logs, codex: c.codex, claude: c.claude, store: c.store, host: off)
        let build = try await teamRunStart(context, kind: .codex, prompt: "WRITE:g.txt=BUG_MARK")
        let settled = try await teamRunSettled(context, build.id)
        try await Task.sleep(for: .milliseconds(500))
        let steps = await c.store.all().filter { $0.teamOf?.build == build.id }
        try require(settled.teamRun == nil && steps.isEmpty, "no team step at all")
        try require(settled.crossReview?.state == .findings && settled.attention?.reason == .reviewFindings && TeamRun.steps(settled).isEmpty,
                    "findings stand and Attention judges, as before")
    }

    static func teamRunAgentMissing(_ c: TeamRunContext) async throws {
        let lone = HostClient(store: c.store, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: nil,
                              approvalDirectory: c.root, keepGoing: false, teamRun: { true })
        let context = TeamRunContext(root: c.root, project: c.project, logs: c.logs, codex: c.codex, claude: c.claude, store: c.store, host: lone)
        let build = try await teamRunStart(context, kind: .codex, prompt: "WRITE:h.txt=fine")
        let done = try await teamRunWait(c.store, build.id) { $0.crossReview.map { $0.state != .pending } == true && $0.attention != nil }
        try require(done.teamRun?.attack == .failed && done.teamRun?.reason == "Claude Code 없음" && done.status == .completed,
                    "attack not run (Claude Code 없음), the build ran")
        try require(TeamRun.steps(done).first?.mark == .failed, "the card shows 공격 ✗")
    }

    static func teamRunRecheckRestart(_ c: TeamRunContext) async throws {
        let folder = c.root.appendingPathComponent("store-recheck-restart", isDirectory: true)
        let plain = try TaskStore(directory: folder)
        let quiet = HostClient(store: plain, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: c.claude,
                               approvalDirectory: c.root, keepGoing: false)
        let quietContext = TeamRunContext(root: c.root, project: c.project, logs: c.logs, codex: c.codex, claude: c.claude, store: plain, host: quiet)
        let build = try await teamRunStart(quietContext, kind: .codex, prompt: "WRITE:k.txt=BUG_MARK")
        _ = try await teamRunSettled(quietContext, build.id)
        _ = try await plain.markTeamRun(build.id, step: .fix, expected: nil, to: .pending)
        try "FIXED_MARK\n".write(to: c.project.appendingPathComponent("k.txt"), atomically: true, encoding: .utf8)
        _ = try await plain.markTeamRun(build.id, step: .fix, expected: .pending, to: .done)
        let reopened = try TaskStore(directory: folder)
        try require(!CodingFanIn.reviewFinal(try crossReviewUnwrap(await reopened.get(build.id), "build")), "fix done, pass 2 not marked: still open")
        let host = HostClient(store: reopened, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: c.claude,
                              approvalDirectory: c.root, keepGoing: false, teamRun: { true })
        await host.resumeTeamRuns()
        await host.resumeTeamRuns()
        let settled = try await teamRunSettled(TeamRunContext(root: c.root, project: c.project, logs: c.logs, codex: c.codex, claude: c.claude,
                                                              store: reopened, host: host), build.id)
        let rechecks = await reopened.all().filter { $0.teamOf == TeamRunLink(build: build.id, step: .recheck) }
        try require(rechecks.count == 1 && settled.teamRun?.recheck == .done && settled.crossReview?.state == .clean,
                    "pass 2 ran once after the restart (\(rechecks.count))")
    }

    static func teamRunQuotaCircuitBreaker(_ c: TeamRunContext) async throws {
        let now = Date()
        let fullClaude = PlanUsageSnapshot(readings: [
            UsageReading(agent: .claude, windows: [UsageWindow(id: "five_hour", minutes: 300, usedPercent: 98, resetsAt: now.addingTimeInterval(3600))], readAt: now)
        ])
        let host = HostClient(store: c.store, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: c.claude,
                              approvalDirectory: c.root, keepGoing: false, teamRun: { true }, planUsage: { fullClaude })
        let context = TeamRunContext(root: c.root, project: c.project, logs: c.logs, codex: c.codex, claude: c.claude, store: c.store, host: host)
        let build = try await teamRunStart(context, kind: .codex, prompt: "WRITE:q-team.txt=fine")
        let done = try await teamRunWait(c.store, build.id) { $0.crossReview.map { $0.state != .pending } == true && $0.attention != nil }
        try require(done.status == .completed && done.teamRun?.attack == .failed
                    && (done.teamRun?.reason?.hasPrefix("사용 한도 근접 · Claude 5시간 98%") == true),
                    "attack skips cleanly at 98% quota while build completes (\(String(describing: done.teamRun)))")
        try require(done.crossReview?.state == .notRun
                    && (done.crossReview?.reason?.hasPrefix("사용 한도 근접 · Claude 5시간 98%") == true),
                    "cross review also skips cleanly at 98% quota (\(String(describing: done.crossReview)))")

        let rFolder = c.root.appendingPathComponent("store-attack-quota-restart", isDirectory: true)
        let rStore = try TaskStore(directory: rFolder)
        var rReq = TaskRequest(kind: .codex, prompt: "WRITE:q-resume.txt=fine", target: "Codex", projectPath: c.project.path)
        rReq.codexPrompt = .init(original: rReq.prompt, text: rReq.prompt)
        let rBuild = try await rStore.submit(rReq)
        _ = try await rStore.markTeamRun(rBuild.id, step: .attack, expected: nil, to: .pending)
        let rReopened = try TaskStore(directory: rFolder)
        let rHost = HostClient(store: rReopened, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: c.claude,
                               approvalDirectory: c.root, keepGoing: false, teamRun: { true }, planUsage: { fullClaude })
        await rHost.resumeTeamRuns()
        let rDone = try await teamRunWait(rReopened, rBuild.id) { $0.status.isTerminal && $0.crossReview != nil }
        try require(rDone.status == .completed && rDone.teamRun?.attack == .failed
                    && (rDone.teamRun?.reason?.hasPrefix("사용 한도 근접 · Claude 5시간 98%") == true),
                    "pending attack on restart under quota releases build instead of stranding it in queued")
        try? FileManager.default.removeItem(at: c.project.appendingPathComponent("q-resume.txt"))

        let hugeFindings = String(repeating: "finding detail line\n", count: 500)
        let hugeSkipped = (0..<25).map { String(repeating: "dir/", count: 200) + "file\($0).swift" }
        let hugeDiff = String(repeating: "+let line = 1\n", count: 3_000)
        let recheck = TeamRun.recheckPrompt(findings: hugeFindings, diff: hugeDiff, skipped: hugeSkipped, builder: .codex)
        try require(recheck.utf8.count <= CrossReview.promptLimit
                    && recheck.contains("REVIEW: clean") && recheck.contains("REVIEW: findings"),
                    "recheckPrompt strictly fits promptLimit (\(recheck.utf8.count)) and keeps REVIEW: footer")

        let rcFolder = c.root.appendingPathComponent("store-recheck-quota-atomic", isDirectory: true)
        let rcStore = try TaskStore(directory: rcFolder)
        var rcBuildReq = TaskRequest(kind: .codex, prompt: "WRITE:rc.txt=BUG_MARK", target: "Codex", projectPath: c.project.path)
        rcBuildReq.codexPrompt = .init(original: rcBuildReq.prompt, text: rcBuildReq.prompt)
        let rcBuild = try await rcStore.submit(rcBuildReq)
        _ = try await rcStore.update(rcBuild.id, generation: rcBuild.generation, status: .running, progress: "진행", threadID: "thread-rc")
        _ = try await rcStore.finishExecution(rcBuild.id, generation: rcBuild.generation, status: .completed, result: "했어요.", outcome: .succeeded)
        var rcRevReq = TaskRequest(requestID: CrossReview.requestID(for: rcBuild.id), kind: .claude, prompt: "p", target: "Claude Code", projectPath: c.project.path)
        rcRevReq.agentMode = AgentMode.review.rawValue; rcRevReq.reviewOf = rcBuild.id
        let rcRev = try await rcStore.submit(rcRevReq)
        _ = try await rcStore.update(rcRev.id, generation: rcRev.generation, status: .running, progress: "리뷰", threadID: "thread-rev-rc")
        _ = try await rcStore.finishExecution(rcRev.id, generation: rcRev.generation, status: .completed, result: "a.swift:1 bug\nREVIEW: findings", outcome: .succeeded)
        _ = try await rcStore.markCrossReview(rcBuild.id, expected: nil, state: .init(state: .findings, reviewTaskID: rcRev.id))
        _ = try await rcStore.markTeamRun(rcBuild.id, step: .fix, expected: nil, to: .done)
        _ = try await rcStore.markTeamRun(rcBuild.id, step: .recheck, expected: nil, to: .pending)
        var rcRecheckReq = TaskRequest(requestID: TeamRun.requestID(for: rcBuild.id, step: .recheck), kind: .claude, prompt: "p2",
                                       target: "Claude Code", projectPath: c.project.path, parentTaskID: rcRev.id)
        rcRecheckReq.agentMode = AgentMode.review.rawValue; rcRecheckReq.reviewOf = rcBuild.id
        rcRecheckReq.teamOf = TeamRunLink(build: rcBuild.id, step: .recheck); rcRecheckReq.resumable = true
        let rcRecheck = try await rcStore.submit(rcRecheckReq)
        let rcReopened = try TaskStore(directory: rcFolder)
        let rcHost = HostClient(store: rcReopened, codexExecutable: c.codex, allowedProjects: [c.project], claudeExecutable: c.claude,
                                approvalDirectory: c.root, keepGoing: false, teamRun: { true }, planUsage: { fullClaude })
        await rcHost.resumeTeamRuns()
        let rcBuildAfter = await rcReopened.get(rcBuild.id)
        let rcRecheckAfter = await rcReopened.get(rcRecheck.id)
        try require(rcBuildAfter?.crossReview?.state == .findings && rcBuildAfter?.teamRun?.recheck == .failed
                    && rcRecheckAfter?.status == .cancelled,
                    "queued recheck under quota is atomically cancelled while pass-1 findings stay intact")
    }

    static func teamRunRecheckSecret(_ c: TeamRunContext) async throws {
        let build = try await teamRunStart(c, kind: .codex, prompt: "WRITE:w.txt=BUG_MARK WEBHOOK_MARK")
        let settled = try await teamRunSettled(c, build.id)
        let fix = try crossReviewUnwrap(await c.store.teamTask(of: build.id, step: .fix), "fix")
        try require(fix.status == .completed && settled.teamRun?.fix == .done, "the fix ran")
        let recheck = await c.store.teamTask(of: build.id, step: .recheck)
        try require(settled.teamRun?.recheck == .failed && settled.teamRun?.reason == CrossReview.Reason.secret && recheck == nil, "pass 2 not sent: \(String(describing: settled.teamRun))")
        try require(settled.crossReview?.state == .findings && settled.attention?.reason == .reviewFindings, "pass 1's verdict stands")
    }

    static func teamRunStart(_ c: TeamRunContext, kind: TaskKind, prompt: String) async throws -> TaskRecord {
        var request = TaskRequest(kind: kind, prompt: prompt, target: kind.agentTitle, projectPath: c.project.path)
        request.codexPrompt = .init(original: prompt, text: prompt)
        let task = kind == .codex ? try await c.host.submitCodex(request) : try await c.host.submit(request)
        let record = try await teamRunWait(c.store, task.id) { $0.status.isTerminal }
        guard record.status == .completed else { throw CheckError.failed("\(prompt) ended \(record.status.rawValue): \(record.error ?? "")") }
        return record
    }

    static func teamRunSettled(_ c: TeamRunContext, _ id: UUID) async throws -> TaskRecord {
        try await teamRunWait(c.store, id) { $0.crossReview.map { $0.state != .pending } == true && CodingFanIn.reviewFinal($0) && $0.attention != nil }
    }

    static func teamRunWait(_ store: TaskStore, _ id: UUID, _ matches: (TaskRecord) -> Bool) async throws -> TaskRecord {
        for _ in 0..<3_000 {
            if let record = await store.get(id), matches(record) { return record }
            try await Task.sleep(for: .milliseconds(20))
        }
        let latest = await store.get(id)
        throw CheckError.failed("team run wait: \(latest?.status.rawValue ?? "missing") review=\(latest?.crossReview?.state.rawValue ?? "-") team=\(String(describing: latest?.teamRun))")
    }

    static func teamRunLog(_ c: TeamRunContext, _ name: String) -> [[String: Any]] {
        guard let text = try? String(contentsOf: c.logs.appendingPathComponent(name), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    static var teamRunFixtureCommon: String { #"""
import re
def answer(text, cwd, review):
 if 'Attack before the build' in text:
  return 'A1 [race] two saves keep one record | two saves at once | one record | 200 seeded orderings\nA2 [data-loss] nothing lost | quit mid-write | kept | kill test\nATTACK: cases\nDARVIS-OUTCOME: succeeded'
 if 'Pass 2 of your cross review' in text:
  if 'STILL_BAD' in text: return 'still bad STILL_BAD\nREVIEW: findings\nDARVIS-OUTCOME: succeeded'
  return 'fixed\nREVIEW: clean\nDARVIS-OUTCOME: succeeded'
 if review:
  bad=[l for l in text.split('\n') if l.startswith('+') and 'BUG_MARK' in l]
  if bad:
   names=re.findall(r'\+\+\+ b/(\S+)',text)
   return ''.join(n+':1 BUG_MARK '+('STILL_BAD ' if 'STILL_BAD' in text else '')+('WEBHOOK_MARK ' if 'WEBHOOK_MARK' in text else '')+'wrong\n' for n in names)+'REVIEW: findings\nDARVIS-OUTCOME: succeeded'
  return 'fine\nREVIEW: clean\nDARVIS-OUTCOME: succeeded'
 if 'Cross review of your change' in text:
  for name in re.findall(r'^(\S+):1 BUG_MARK',text,re.M):
   hook='https://hooks.slack'+'.com/services/T'+'ABCDEFG12/B'+'ABCDEFG12/'+'x'*24
   with open(os.path.join(cwd,name),'w') as f:f.write('FIXED_MARK\n'+('url = '+hook+'\n' if 'WEBHOOK_MARK' in text else ''))
  return 'fixed\nDARVIS-OUTCOME: succeeded'
 for item in text.split('\n')[0].split('|'):
  if item.startswith('WRITE:'):
   name,body=item[6:].split('=',1)
   with open(os.path.join(cwd,name),'w') as f:f.write(body+'\n')
 return 'done\nDARVIS-OUTCOME: succeeded'
"""# }

    static var teamRunCodexFixture: String { #"""
#!/usr/bin/python3
import json,os,sys,uuid
logs=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logs')
def emit(x):print(json.dumps(x,ensure_ascii=False),flush=True)
def log(name,value):
 with open(os.path.join(logs,name),'a') as f:f.write(json.dumps(value,ensure_ascii=False)+'\n')
"""# + "\n" + teamRunFixtureCommon + "\n" + #"""
thread='';cwd=os.getcwd();review=False
for line in sys.stdin:
 v=json.loads(line);method=v.get('method');p=v.get('params',{})
 if method=='initialize':emit({'id':v['id'],'result':{}})
 elif method=='config/read':emit({'id':v['id'],'result':{'config':{}}})
 elif method in ['thread/start','thread/resume']:
  cwd=p.get('cwd',cwd);review='Review mode' in (p.get('developerInstructions') or '')
  thread=p.get('threadId') or str(uuid.uuid4());log('codex-threads.jsonl',{'method':method,'thread':thread})
  emit({'id':v['id'],'result':{'thread':{'id':thread}}})
 elif method=='turn/start':
  text=p['input'][0]['text'];turn=str(uuid.uuid4());emit({'id':v['id'],'result':{'turn':{'id':turn}}})
  log('codex-turns.jsonl',{'thread':thread,'text':text})
  params={'threadId':thread,'turnId':turn}
  final=answer(text,cwd,review)
  emit({'method':'item/completed','params':dict(params,item={'id':'answer-'+turn,'type':'agentMessage','phase':'final_answer','text':final})})
  emit({'method':'turn/completed','params':dict(params,turn={'id':turn,'status':'completed'})})
"""# }

    static var teamRunClaudeFixture: String { #"""
#!/usr/bin/env python3
import json,os,sys
logs=os.path.join(os.path.dirname(os.path.abspath(__file__)),'logs')
args=sys.argv[1:]
def log(name,value):
 with open(os.path.join(logs,name),'a') as f:f.write(json.dumps(value,ensure_ascii=False)+'\n')
def emit(value):print(json.dumps(value,ensure_ascii=False),flush=True)
"""# + "\n" + teamRunFixtureCommon + "\n" + #"""
resume=args[args.index('--resume')+1] if '--resume' in args else None
session=resume or args[args.index('--session-id')+1]
system=args[args.index('--append-system-prompt')+1] if '--append-system-prompt' in args else ''
init=json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id'],'response':{}}})
prompt=json.loads(sys.stdin.readline())['message']['content']
log('claude-args.jsonl',{'resume':resume,'session':session,'prompt':prompt})
emit({'type':'system','subtype':'init','session_id':session,'cwd':os.getcwd(),'tools':[],'mcp_servers':[],'permissionMode':'default'})
final=answer(prompt,os.getcwd(),'Review mode' in system)
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':final}]}})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':final,'permission_denials':[]})
"""# }
}
