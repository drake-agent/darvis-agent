import Foundation
import DarvisCore
import DarvisHost

private actor CodingProbe {
    var cards: [[Int]] = []
    var submits: [Int] = []
    var waits: [UUID] = []
    var inFlight = 0
    var peak = 0
    var received: [Int: [String]] = [:]
    var answer = true
    var outcome: [Int: String] = [:]
    func setAnswer(_ value: Bool) { answer = value }
    func fail(_ step: Int) { outcome[step] = "fail" }
    func approve(_ plan: WorkPlan) -> Bool { cards.append(plan.codingSteps.map(\.id)); return answer }
    func submit(_ step: WorkStep, _ dependencies: [WorkStepResult]) -> UUID {
        submits.append(step.id); inFlight += 1; peak = max(peak, inFlight)
        received[step.id] = dependencies.map(\.output)
        return UUID()
    }
    func ended() { inFlight -= 1 }
    func noteWait(_ task: UUID) { waits.append(task) }
}

private func probeRunner(_ probe: CodingProbe, delay: Duration = .milliseconds(120), draft: @escaping @Sendable (WorkStep, [WorkStepResult]) async throws -> WorkStepOutput = { step, dependencies in
    .init("draft of " + dependencies.map(\.output).joined(separator: " + "))
}) -> WorkPlanRunner {
    WorkPlanRunner(coding: WorkCodingRunner(approve: { await probe.approve($0) },
                                           submit: { await probe.submit($0, $1) },
                                           wait: { step, task in
        await probe.noteWait(task)
        defer { Task { await probe.ended() } }
        try await Task.sleep(for: delay)
        if await probe.outcome[step.id] == "fail" {
            throw WorkStepFailure(output: .init("half done"), message: "에이전트가 실패로 보고")
        }
        return .init("code \(step.id)")
    }), perform: draft)
}

func workPlanCodingCheck() async throws {
    let json = #"{"steps":[{"id":1,"title":"A 테스트","kind":"coding","instruction":"A 함수에 테스트 추가","dependencies":[],"agent":"codex"},{"id":2,"title":"요약","kind":"draft","instruction":"요약","dependencies":[1]}]}"#
    let decoded = try WorkPlanner.decode(json, goal: "테스트 추가", codingAgent: .claude)
    try require(decoded.steps[0].agent == .claude && decoded.steps[1].agent == nil && decoded.projectPath == nil,
                "a planned coding step takes Settings' coding agent; other kinds have none")
    let oldState = #"{"plan":{"goal":"old","steps":[{"id":1,"title":"초안","kind":"draft","instruction":"x","dependencies":[]}]},"results":[{"id":1,"status":"completed","output":"y"}]}"#
    let old = try JSONDecoder().decode(WorkPlanState.self, from: Data(oldState.utf8))
    try old.validate()
    try require(old.codingApproval == nil && old.results[0].taskID == nil && old.plan.projectPath == nil, "an old plan state decodes unchanged")
    var oldRecord = TaskRecord(kind: .codex, title: "t", prompt: "p", target: "Codex")
    oldRecord.workPlanStep = nil
    let roundTrip = try JSONDecoder().decode(TaskRecord.self, from: JSONEncoder().encode(oldRecord))
    try require(roundTrip.workPlanStep == nil, "a record without a plan link decodes")

    let seven = WorkPlan(goal: "g", steps: (1...7).map { .init(id: $0, title: "c\($0)", kind: .coding, instruction: "x", agent: .codex) })
    try require(seven.codingIssue != nil, "a seventh coding step is refused before start")
    let long = WorkPlan(goal: "g", steps: [.init(id: 1, title: "c", kind: .coding, instruction: String(repeating: "가", count: 700), agent: .codex)])
    try require(long.codingIssue != nil, "a coding instruction over 2,000 bytes is refused before start")
    let noAgent = WorkPlan(goal: "g", steps: [.init(id: 1, title: "c", kind: .coding, instruction: "x")])
    try require(noAgent.codingIssue != nil, "a coding step without an agent is refused before start")

    let plan = WorkPlan(goal: "이 저장소에서 A 함수와 B 함수에 각각 테스트를 추가하고 요약", steps: [
        .init(id: 1, title: "A 테스트", kind: .coding, instruction: "A 함수에 테스트 추가", agent: .codex),
        .init(id: 2, title: "B 테스트", kind: .coding, instruction: "B 함수에 테스트 추가", agent: .claude),
        .init(id: 3, title: "요약", kind: .draft, instruction: "두 작업 요약", dependencies: [1, 2]),
        .init(id: 4, title: "비교", kind: .research, instruction: "XCTest와 Swift Testing 비교")
    ], projectPath: "/tmp/repo")
    let probe = CodingProbe()
    let state = try await probeRunner(probe) { step, dependencies in
        .init(step.kind == .research ? "research" : "draft of " + dependencies.map(\.output).joined(separator: " + "))
    }.run(plan) { _ in }
    let cards = await probe.cards, peak = await probe.peak
    try require(cards == [[1, 2]], "one card lists both coding steps")
    try require(peak == 2, "both coding tasks run at the same time after one 허용")
    try require(state.isComplete && state.results[2].output == "draft of code 1 + code 2", "the dependent draft gets both coding outputs")
    try require(state.results[0].taskID != nil && state.results[1].taskID != nil && state.codingApproval?.steps.count == 2,
                "each coding step keeps its task id and the 허용 covers exactly the listed steps")

    let declined = CodingProbe(); await declined.setAnswer(false)
    let stopped = try await probeRunner(declined) { step, _ in .init(step.kind == .research ? "research" : "draft") }.run(plan) { _ in }
    let declinedSubmits = await declined.submits
    try require(declinedSubmits.isEmpty && stopped.results.prefix(3).allSatisfy({ $0.status == .blocked && $0.error == WorkPlanRunner.approvalStopped })
                && stopped.results[3].status == .completed, "거절 stops coding steps and dependents; independent research still runs")

    let failing = CodingProbe(); await failing.fail(1)
    let failed = try await probeRunner(failing).run(plan) { _ in }
    try require(failed.results[0].status == .failed && failed.results[2].status == .blocked && failed.results[1].status == .completed,
                "a coding task that reports failure fails its step and stops the dependent draft")

    var changed = WorkPlanState(plan: plan)
    changed.codingApproval = WorkCodingApproval(plan: WorkPlan(goal: plan.goal, steps: plan.steps.map { step in
        var step = step; if step.id == 2 { step.instruction = "다른 지시" }; return step
    }, projectPath: plan.projectPath))
    let stale = CodingProbe()
    let refused = try await probeRunner(stale).run(plan, resuming: changed) { _ in }
    let staleSubmits = await stale.submits
    try require(staleSubmits == [1] && refused.results[1].status == .failed && refused.results[1].error == WorkPlanRunner.codingNotCovered,
                "a coding step whose instruction no longer matches the 허용 is refused")

    var crashed = WorkPlanState(plan: plan)
    crashed.codingApproval = WorkCodingApproval(plan: plan)
    let first = UUID(), second = UUID()
    crashed.results[0].status = .running; crashed.results[0].taskID = first
    crashed.results[1].status = .running; crashed.results[1].taskID = second
    crashed.interrupt()
    try crashed.prepareToResume()
    try require(crashed.results[0].taskID == first && crashed.results[0].status == .queued, "resume keeps a coding step's task id")
    let resumed = CodingProbe()
    let after = try await probeRunner(resumed).run(plan, resuming: crashed) { _ in }
    let resumedSubmits = await resumed.submits, resumedWaits = await resumed.waits, resumedCards = await resumed.cards
    try require(resumedSubmits.isEmpty && Set(resumedWaits) == [first, second] && resumedCards.isEmpty && after.isComplete,
                "resume reconnects to stored tasks: no second submit and no second card")
    try require(HostClient.planCodingRequestID(plan: first, step: 1) == HostClient.planCodingRequestID(plan: first, step: 1)
                && HostClient.planCodingRequestID(plan: first, step: 1) != HostClient.planCodingRequestID(plan: first, step: 2),
                "a coding step's request id is the same for the same plan and step")

    let slow = CodingProbe()
    let running = Task { try await probeRunner(slow, delay: .seconds(10)).run(plan) { _ in } }
    for _ in 0..<100 where await slow.submits.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
    running.cancel()
    do { _ = try await running.value; throw CheckError.failed("cancelled plan finished") } catch is CancellationError {}

    let card = HostClient.planCodingCard(plan)
    try require(card.acceptsOnlyWholeDraft && card.cwd == "/tmp/repo" && card.command?.contains("A 함수에 테스트 추가") == true
                && card.command?.contains("B 함수에 테스트 추가") == true && card.command?.contains("Claude Code") == true,
                "the coding card lists every coding step and only the Mac form accepts it")
    let prompt = HostClient.planCodingPrompt(plan.steps[2], plan: plan, dependencies: state.results.prefix(2).map { $0 })
    try require(prompt.contains("앞 단계 결과") && prompt.contains("code 1") && prompt.contains("code 2"), "dependency outputs go under 앞 단계 결과")
    let moved = HostClient.planCodingPrompt(plan.steps[2], plan: plan, dependencies: state.results.prefix(2).map { $0 },
                                            elsewhere: [2: "/tmp/repo/.worktrees/darvis-0000abcd"])
    try require(moved.contains("/tmp/repo/.worktrees/darvis-0000abcd") && moved.contains("2. B 테스트") && !prompt.contains(".worktrees"),
                "a dependent step is told where a parallel coding step's changes are when it ran in its own worktree")
    try await workPlanCodingHostCheck(plan)
    print("DARVIS_WORK_PLAN_CODING_OK")
}

private func workPlanCodingHostCheck(_ plan: WorkPlan) async throws {
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("darvis-workplan-coding-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try TaskStore(directory: directory)
    let host = HostClient(store: store, codexExecutable: URL(fileURLWithPath: "/usr/bin/true"), allowedProjects: [], approvalDirectory: directory)

    var noFolder = plan; noFolder.projectPath = nil
    var request = TaskRequest(kind: .workPlan, prompt: plan.goal, target: "Darvis"); request.workPlan = noFolder
    do { _ = try await host.submit(request); throw CheckError.failed("coding plan without a folder started") }
    catch DarvisError.unsupported(let line) { try require(line.contains("폴더"), "no folder: a plain line asks for a project") }
    request.projectPath = directory.path
    do { _ = try await host.submit(request); throw CheckError.failed("coding plan in a folder off the allowed list started") }
    catch DarvisError.unsupported {}
    let stored = await store.all()
    try require(stored.isEmpty, "a refused plan stores nothing")

    var forged = TaskRequest(kind: .codex, prompt: "x", target: "Codex", projectPath: directory.path)
    forged.codexPrompt = CodexPromptDraft(original: "x", text: "x"); forged.workPlanStep = WorkPlanLink(plan: UUID(), step: 1)
    do { _ = try await host.submit(forged); throw CheckError.failed("client plan link accepted") } catch DarvisError.invalidRequest {}
    do { _ = try await host.submitCodex(forged); throw CheckError.failed("client plan link accepted") } catch DarvisError.invalidRequest {}

    func child(_ step: Int, plan: UUID) async throws -> TaskRecord {
        var child = TaskRequest(kind: .codex, prompt: "brief \(step)", target: "Codex", projectPath: directory.path)
        child.codexPrompt = CodexPromptDraft(original: "brief \(step)", text: "brief \(step)")
        child.workPlanStep = WorkPlanLink(plan: plan, step: step)
        return try await store.submit(child)
    }
    let planID = UUID()
    let failed = try await child(1, plan: planID)
    _ = try await store.update(failed.id, generation: 0, status: .running)
    _ = try await store.finishExecution(failed.id, generation: 0, status: .completed, result: "half done", outcome: .failed)
    do { _ = try await host.waitPlanCoding(failed.id); throw CheckError.failed("failed outcome counted as success") } catch is WorkStepFailure {}
    let done = try await child(2, plan: planID)
    _ = try await store.update(done.id, generation: 0, status: .running)
    _ = try await store.finishExecution(done.id, generation: 0, status: .completed, result: "added tests", outcome: .succeeded)
    let output = try await host.waitPlanCoding(done.id)
    let link = await store.get(done.id)?.workPlanStep
    try require(output.text == "added tests" && link == WorkPlanLink(plan: planID, step: 2),
                "a completed coding task gives its final message and keeps its plan link")

    let open = try await child(3, plan: planID)
    let other = try await child(4, plan: UUID())
    await host.cancelPlanCoding(planID)
    let openAfter = await store.get(open.id), otherAfter = await store.get(other.id)
    try require(openAfter?.status.isTerminal == true && otherAfter?.status == .queued, "cancelling a plan stops only its own coding tasks")
}

func workPlanCodingLiveCheck() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("darvis-workplan-coding-live-\(UUID())")
    let repo = root.appendingPathComponent("repo")
    let kept = ProcessInfo.processInfo.environment["DARVIS_EVIDENCE"].map(URL.init(fileURLWithPath:))
    let evidence = kept ?? root.appendingPathComponent("evidence")
    defer { if kept != nil { try? FileManager.default.removeItem(at: root) } }
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
    try Data("def add(a, b):\n    return a + b\n\n\ndef mul(a, b):\n    return a * b\n".utf8).write(to: repo.appendingPathComponent("calc.py"))
    for arguments in [["init", "-q"], ["add", "."], ["-c", "user.name=darvis", "-c", "user.email=darvis@localhost", "commit", "-qm", "init"]] {
        let result = await ChildProcess.spawn(.init(executable: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", repo.path] + arguments, environment: GitHubCLI.commandEnvironment(), input: Data()), timeout: 30)
        try require(result.status == 0, "scratch repo: git \(arguments.first ?? "")")
    }
    let home = FileManager.default.homeDirectoryForCurrentUser
    let store = try TaskStore(directory: root.appendingPathComponent("store"))
    let host = HostClient(store: store, codexExecutable: home.appendingPathComponent(".local/bin/codex"), allowedProjects: [repo],
                          claudeExecutable: home.appendingPathComponent(".local/bin/claude"), approvalDirectory: root, keepGoing: false)
    let goal = "작업 묶음: 이 저장소에서 add 함수와 mul 함수에 각각 테스트를 추가하고 무엇을 했는지 요약"
    let plan = try await host.prepareWorkPlan(WorkPlanCommand.parse(goal) ?? goal)
    try Data(JSONEncoder().encode(plan)).write(to: evidence.appendingPathComponent("plan.json"))
    let independent = plan.codingSteps.filter { step in !step.dependencies.contains(where: { id in plan.codingSteps.contains { $0.id == id } }) }
    try require(independent.count >= 2 && plan.steps.contains { $0.kind == .draft }, "live planner gives two independent coding steps and a draft")
    var request = TaskRequest(kind: .workPlan, prompt: plan.goal, target: "Darvis", projectPath: repo.path); request.workPlan = plan
    let submitted = try await host.submit(request)
    var cards = Set<UUID>()
    for _ in 0..<1800 {
        for task in await store.all() where task.status == .awaitingApproval {
            guard let approval = task.pendingApproval else { continue }
            if task.id == submitted.id { cards.insert(approval.id) }
            var decision = CodexApprovalSubmission(approval: approval, decision: .accept)
            decision.wholeDraft = true
            _ = try? await host.decideApproval(task.id, submission: decision)
        }
        if let record = await store.get(submitted.id), record.status.isTerminal {
            let children = await store.all().filter { $0.workPlanStep?.plan == submitted.id }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(record.workPlan).write(to: evidence.appendingPathComponent("plan-state.json"))
            let times = children.map { ["id": $0.id.uuidString, "step": "\($0.workPlanStep?.step ?? 0)", "agent": $0.kind.rawValue, "status": $0.status.rawValue,
                                        "created": "\($0.createdAt)", "updated": "\($0.updatedAt)", "outcome": $0.agentOutcome?.rawValue ?? ""] }
            try encoder.encode(times).write(to: evidence.appendingPathComponent("coding-tasks.json"))
            guard record.status == .completed, let state = record.workPlan else {
                throw CheckError.failed("live coding plan: \(record.workPlan?.results.compactMap(\.error) ?? []) \(record.error ?? "")")
            }
            let runs = state.results.filter { result in plan.codingSteps.contains { $0.id == result.id } }
            let overlap = runs.allSatisfy { a in runs.allSatisfy { b in (a.startedAt ?? .distantFuture) < (b.finishedAt ?? .distantPast) } }
            try require(cards.count == 1, "one plan card asked for every coding step")
            try require(children.count == plan.codingSteps.count && overlap, "after one 허용 the coding tasks ran at the same time")
            let draft = Array(zip(plan.steps, state.results)).last { $0.0.kind == .draft }?.1.output ?? ""
            try require(draft.contains("add") && draft.contains("mul"), "the draft summarizes both coding results")
            print("DARVIS_WORK_PLAN_CODING_LIVE_OK: \(evidence.path)")
            return
        }
        try await Task.sleep(for: .milliseconds(500))
    }
    _ = try await host.cancel(submitted.id)
    throw CheckError.failed("live coding plan timeout")
}
