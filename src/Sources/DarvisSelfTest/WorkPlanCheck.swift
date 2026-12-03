import Foundation
import DarvisCore
import DarvisHost

private actor WorkProbe {
    var active = 0
    var peak = 0
    var calls: [Int] = []
    var received: [Int: [String]] = [:]
    var states: [WorkPlanState] = []
    func save(_ state: WorkPlanState) { states.append(state) }
    func perform(_ step: WorkStep, _ dependencies: [WorkStepResult]) async throws -> WorkStepOutput {
        active += 1; peak = max(peak, active); calls.append(step.id)
        received[step.id] = dependencies.map(\.output)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(50))
        if step.instruction == "fail" { throw DarvisError.transport("synthetic read failure") }
        return .init("verified output \(step.id)")
    }
}

func workPlanCheck() async throws {
    let plan = WorkPlan(goal: "공개 자료 두 개를 읽고 문서 초안으로 정리", steps: [
        .init(id: 1, title: "첫 자료", kind: .readPage, instruction: "https://example.com"),
        .init(id: 2, title: "둘째 자료", kind: .readPage, instruction: "https://example.org"),
        .init(id: 3, title: "초안", kind: .draft, instruction: "두 자료를 합쳐라", dependencies: [1, 2])
    ])
    let probe = WorkProbe()
    let runner = WorkPlanRunner { try await probe.perform($0, $1) }
    let state = try await runner.run(plan) { await probe.save($0) }
    let peak = await probe.peak, received = await probe.received
    try require(state.isComplete && peak == 2 && received[3] == ["verified output 1", "verified output 2"], "parallel reads feed exact completed outputs into the dependent draft")

    let failedPlan = WorkPlan(goal: "failure isolation", steps: [
        .init(id: 1, title: "실패", kind: .draft, instruction: "fail"),
        .init(id: 2, title: "의존", kind: .draft, instruction: "must not run", dependencies: [1]),
        .init(id: 3, title: "독립", kind: .draft, instruction: "independent"),
        .init(id: 4, title: "발신", kind: .unsupported, instruction: "Slack에 보내기")
    ])
    let failureProbe = WorkProbe()
    let failure = try await WorkPlanRunner { try await failureProbe.perform($0, $1) }.run(failedPlan) { await failureProbe.save($0) }
    let calls = await failureProbe.calls, serialPeak = await failureProbe.peak
    try require(calls == [1, 3] && serialPeak == 1 && failure.results.map(\.status) == [.failed, .blocked, .completed, .blocked], "failure blocks dependents, unsupported apps never execute, independent work survives, model work is serial")

    var cyclic = plan
    cyclic.steps[0].dependencies = [3]
    do { try cyclic.validate(); throw CheckError.failed("cycle accepted") } catch is DarvisError {}
    var missing = plan
    missing.steps[2].dependencies = [88]
    do { try missing.validate(); throw CheckError.failed("missing dependency accepted") } catch is DarvisError {}
    var duplicate = plan
    duplicate.steps[1].id = 1
    do { try duplicate.validate(); throw CheckError.failed("duplicate ID accepted") } catch is DarvisError {}
    var oversizedID = plan; oversizedID.steps[0].id = Int.max
    do { try oversizedID.validate(); throw CheckError.failed("unbounded ID accepted") } catch is DarvisError {}
    try require(WorkPlanCommand.parse("작업 묶음: 비교해 줘") == "비교해 줘", "graph and input boundaries reject invalid work")

    let suggested = [
        "두 제품 공개 자료를 읽고 비교해서 문서로 정리해 줘",
        "세 사이트 내용을 요약해서 텍스트 편집기에 저장해 줘",
        "여러 페이지를 읽고 보고서로 만들어서 문서에 넣어 줘",
        "아이폰과 갤럭시 사양 비교해서 표로 정리하고 메모로 저장해 줘",
        "https://example.com https://example.org 두 글 요약해서 저장해 줘",
        "몇 군데 자료 찾아서 초안 써줘, TextEdit에 저장까지",
    ]
    let notSuggested = [
        "오늘 서울 날씨 어때?",
        "이 페이지 요약해 줘",
        "이 페이지 요약해서 저장해 줘",
        "두 제품 비교해 줘",
        "두 제품 비교해서 정리해 줘",
        "작업 묶음: 두 제품 비교해서 문서로 정리해 줘",
        "클로드한테 두 제품 비교해서 문서로 정리해 달라고 해",
        "Codex: 두 파일 비교해서 정리하고 저장해 줘",
        "프로젝트 코드 두 파일 비교해서 고쳐 줘",
        "모두 정리해서 저장해 줘",
        "",
    ]
    for text in suggested { try require(WorkPlanSuggestion.shouldSuggest(text), "suggests a plan: \(text)") }
    for text in notSuggested { try require(!WorkPlanSuggestion.shouldSuggest(text), "no plan for: \(text)") }

    let stopped = Task {
        try await WorkPlanRunner { _, _ in
            try await Task.sleep(for: .seconds(5))
            throw CheckError.failed("cancelled step resumed")
        }.run(plan) { _ in }
    }
    try await Task.sleep(for: .milliseconds(50)); stopped.cancel()
    do { _ = try await stopped.value; throw CheckError.failed("cancellation lost") } catch is CancellationError {}
    try require(true, "cancellation propagates through all running steps")

    var result = WorkStepResult(id: 1); result.status = .completed; result.output = "SYNTHETIC_DOCUMENT_TEXT"
    let executor = WorkStepExecutor(confirm: { approval in
        try require(approval.command?.contains("SYNTHETIC_DOCUMENT_TEXT") == true, "document approval contains exact final text")
        return .declined
    })
    do {
        _ = try await executor.perform(.init(id: 2, title: "문서", kind: .document, instruction: "문서", dependencies: [1]), dependencies: [result], goal: "test")
        throw CheckError.failed("declined document executed")
    } catch is WorkApprovalStop {}

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-workplan-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try TaskStore(directory: directory)
    var request = TaskRequest(kind: .workPlan, prompt: plan.goal, target: "Darvis"); request.workPlan = plan
    let record = try await store.submit(request)
    _ = try await store.update(record.id, generation: 0, status: .running)
    _ = try await store.updateWorkPlan(record.id, generation: 0, state: state)
    let approval = CodexApprovalRequest(kind: .browser, command: "synthetic", cwd: "TextEdit")
    try await store.awaitApproval(record.id, generation: 0, approval: approval)
    let resumed = try TaskStore(directory: directory)
    let recovered = await resumed.get(record.id)
    try require(recovered?.status == .unknown && recovered?.workPlan?.results == state.results && recovered?.pendingApproval == nil, "restart preserves results and never replays or reuses approval")

    let hostDirectory = directory.appendingPathComponent("host")
    let hostStore = try TaskStore(directory: hostDirectory)
    let host = HostClient(store: hostStore, codexExecutable: nil, allowedProjects: [], approvalDirectory: hostDirectory)
    let blockedPlan = WorkPlan(goal: "Slack에 보내기", steps: [.init(id: 1, title: "Slack", kind: .unsupported, instruction: "Slack 연결 필요")])
    var blockedRequest = TaskRequest(kind: .workPlan, prompt: blockedPlan.goal, target: "Darvis"); blockedRequest.workPlan = blockedPlan
    let submitted = try await host.submit(blockedRequest)
    var finished: TaskRecord?
    for _ in 0..<100 {
        finished = await hostStore.get(submitted.id)
        if finished?.status.isTerminal == true { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    try require(finished?.status == .failed && finished?.workPlan?.results.first?.status == .blocked, "host executes plan and refuses to count missing integrations as success")
    let repeated = try await host.submit(blockedRequest)
    try require(repeated.id == submitted.id, "same request is idempotent")
    let oldReply = try await HostRPC.handle(JSONEncoder().encode(HostCall.listIncludingMissions(offset: 0)), client: host)
    let newReply = try await HostRPC.handle(JSONEncoder().encode(HostCall.listIncludingWorkPlans(offset: 0)), client: host)
    guard case .tasks(let oldRecords, _) = try JSONDecoder().decode(HostReply.self, from: oldReply),
          case .tasks(let newRecords, _) = try JSONDecoder().decode(HostReply.self, from: newReply) else { throw CheckError.failed("RPC reply") }
    try require(oldRecords.isEmpty && newRecords.count == 1, "old phones never receive an unknown task kind; new phones see work plans")
    try await workPlanRecoveryCheck(directory: directory.resolvingSymlinksInPath())
    try await workPlanCodingCheck()
    print("DARVIS_WORK_PLAN_OK")
}

private func workPlanRecoveryCheck(directory: URL) async throws {
    let files = WorkArtifacts(directory: directory.appendingPathComponent("artifacts"))
    let payload = "검사 문서\n출처: https://example.com"
    let receipt = try files.save(payload, step: 1)
    try require(try files.save(payload, step: 1) == receipt, "same artifact is reused with an identical path and checksum")
    let plan = WorkPlan(goal: "recover", steps: [
        .init(id: 1, title: "완료한 초안", kind: .draft, instruction: "keep"),
        .init(id: 2, title: "남은 저장", kind: .saveDocument, instruction: "save", dependencies: [1])
    ])
    var state = WorkPlanState(plan: plan)
    state.results[0].status = .completed; state.results[0].output = payload; state.results[0].artifact = receipt
    state.results[1].status = .failed
    let store = try TaskStore(directory: directory.appendingPathComponent("resume"))
    var request = TaskRequest(kind: .workPlan, prompt: plan.goal, target: "Darvis"); request.workPlan = plan
    let record = try await store.submit(request)
    _ = try await store.update(record.id, generation: 0, status: .running)
    _ = try await store.updateWorkPlan(record.id, generation: 0, state: state)
    _ = try await store.update(record.id, generation: 0, status: .failed)
    let queued = try await store.resumeWorkPlan(record.id, generation: 0)
    let repeated = try await store.resumeWorkPlan(record.id, generation: 0)
    try require(queued == repeated && queued.generation == 1, "retrying the same resume request never starts a second generation")
    let executor = WorkStepExecutor(artifacts: files, confirm: { _ in .declined })
    let result = try await WorkPlanRunner(verify: { if let receipt = $0.artifact { try files.verify(receipt, step: $0.id) } }) { step, dependencies in
        guard step.id == 2 else { throw CheckError.failed("completed step replayed") }
        return try await executor.perform(step, dependencies: dependencies, goal: plan.goal)
    }.run(plan, resuming: queued.workPlan) { _ in }
    try require(result.isComplete && result.results[0] == state.results[0] && result.results[1].artifact != nil, "resume retains completed output and saves only the remaining artifact")
    try Data("user edit".utf8).write(to: URL(fileURLWithPath: receipt.path))
    do { _ = try files.save(payload, step: 1); throw CheckError.failed("overwrote user edit") } catch is DarvisError {}
    do {
        _ = try await WorkPlanRunner(verify: { if let receipt = $0.artifact { try files.verify(receipt, step: $0.id) } }) { _, _ in
            throw CheckError.failed("ran after artifact changed")
        }.run(plan, resuming: result) { _ in }
        throw CheckError.failed("modified artifact accepted")
    } catch is DarvisError {}
    try require(try String(contentsOfFile: receipt.path, encoding: .utf8) == "user edit", "modified artifacts stop recovery without overwriting user edits")
    let outside = directory.appendingPathComponent("outside.txt")
    try Data("outside".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(at: files.location(step: 3), withDestinationURL: outside)
    do { _ = try files.save("outside", step: 3); throw CheckError.failed("followed symlink") } catch is DarvisError {}
    try require(try String(contentsOf: outside, encoding: .utf8) == "outside", "artifact path rejects symbolic links")
    let chrome = WorkStepExecutor(chromePortName: "not-a-real-port", confirm: { approval in
        try require(approval.reason?.contains("Codex") == true && ChromeTabConsent.isRead(approval),
                    "Chrome confirmation comes from the shared tab-read check and discloses downstream model use")
        return .declined
    })
    do { _ = try await chrome.perform(.init(id: 1, title: "탭", kind: .readChromeTab, instruction: "현재 탭"), dependencies: [], goal: "read"); throw CheckError.failed("declined Chrome read") } catch is WorkApprovalStop {}
    var legacy = WorkPlanState(plan: .init(goal: "old", steps: [.init(id: 1, title: "자료", kind: .draft, instruction: "x"), .init(id: 2, title: "문서", kind: .document, instruction: "x", dependencies: [1])]))
    legacy.results[1].status = .unknown; legacy.results[1].startedAt = Date()
    try legacy.prepareToResume()
    try require(legacy.results[1].status == .blocked, "legacy unsaved document with uncertain effects cannot replay")
    let failedOutput = try await WorkPlanRunner { _, _ in
        throw WorkStepFailure(output: .init(payload, artifact: receipt), message: "synthetic app-open failure")
    }.run(.init(goal: "partial", steps: [.init(id: 1, title: "문서", kind: .draft, instruction: "fixture")])) { _ in }
    try require(failedOutput.results[0].status == .failed && failedOutput.results[0].artifact == receipt && failedOutput.results[0].output == payload,
                "app-open failure retains the saved artifact and text without claiming completion")

    let hostDirectory = directory.appendingPathComponent("resume-host")
    let hostStore = try TaskStore(directory: hostDirectory)
    let parent = try await hostStore.submit(request)
    var hostState = WorkPlanState(plan: plan)
    hostState.results[0].status = .completed; hostState.results[0].output = payload
    hostState.results[1].status = .failed
    _ = try await hostStore.update(parent.id, generation: 0, status: .running)
    _ = try await hostStore.updateWorkPlan(parent.id, generation: 0, state: hostState)
    _ = try await hostStore.update(parent.id, generation: 0, status: .failed)
    let host = HostClient(store: hostStore, codexExecutable: nil, allowedProjects: [], approvalDirectory: hostDirectory)
    let response = try await HostRPC.handle(JSONEncoder().encode(HostCall.resumeWorkPlan(taskID: parent.id, generation: 0)), client: host)
    guard case .task = try JSONDecoder().decode(HostReply.self, from: response) else { throw CheckError.failed("resume RPC") }
    var finished: TaskRecord?
    for _ in 0..<100 {
        finished = await hostStore.get(parent.id)
        if finished?.status.isTerminal == true { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    let replay = try await host.resumeWorkPlan(parent.id, generation: 0)
    try require(finished?.status == .completed && replay.generation == 1 && replay.workPlan?.results[0] == hostState.results[0],
                "RPC resume completes the real file operation once without needing to regenerate the completed draft")
}

func workPlanLiveFlowCheck() async throws {
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("darvis-workplan-flow-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try TaskStore(directory: directory)
    let executable = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/codex")
    let host = HostClient(store: store, codexExecutable: executable, allowedProjects: [], approvalDirectory: directory)
    let goal = "https://example.com 을 읽고 실제 본문을 한국어 두 문장으로 요약해. 출처 https://example.com 을 포함해 Darvis 작업 폴더의 텍스트 파일로 저장해. TextEdit나 다른 앱은 열지 마."
    let plan = try await host.prepareWorkPlan(goal)
    try require(plan.steps.contains { $0.kind == .readPage } && plan.steps.contains { $0.kind == .draft }
        && plan.steps.contains { $0.kind == .saveDocument }
        && plan.steps.allSatisfy { [.readPage, .draft, .saveDocument].contains($0.kind) }, "live Codex builds a validated read-draft-save plan")
    var request = TaskRequest(kind: .workPlan, prompt: plan.goal, target: "Darvis"); request.workPlan = plan
    let submitted = try await host.submit(request)
    for _ in 0..<1200 {
        if let record = await store.get(submitted.id), record.status.isTerminal {
            guard record.status == .completed, let result = record.workPlan?.results.last(where: { $0.artifact != nil }),
                  let receipt = result.artifact else {
                throw CheckError.failed("live flow: \(record.workPlan?.results.compactMap(\.error) ?? []) \(record.error ?? "")")
            }
            let text = try String(contentsOfFile: receipt.path, encoding: .utf8)
            try require(text == result.output && text.contains("https://example.com"), "live read and Codex draft reach the actual file without losing the source URL")
            print("DARVIS_WORK_PLAN_LIVE_FLOW_OK")
            return
        }
        try await Task.sleep(for: .milliseconds(200))
    }
    _ = try await host.cancel(submitted.id)
    throw CheckError.failed("live work plan timeout")
}

func workPlanLiveDocumentCheck() async throws {
    guard NativeAppAccess.isTrusted else { throw DarvisError.unsupported(NativeAppAccess.guidance) }
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("darvis-workplan-document-\(UUID())")
    let artifacts = WorkArtifacts(directory: directory)
    var result = WorkStepResult(id: 1); result.status = .completed; result.output = "Darvis 문서 연결 검사\n공개 예제 자료: https://example.com"
    let executor = WorkStepExecutor(artifacts: artifacts, confirm: { _ in .accepted })
    let output = try await executor.perform(.init(id: 2, title: "문서", kind: .document, instruction: "검사 문서 열기", dependencies: [1]), dependencies: [result], goal: "synthetic document check")
    try require(output.artifact != nil && output.text == result.output, "TextEdit shows the exact saved file and text")
    let repeated = try await executor.perform(.init(id: 2, title: "문서", kind: .document, instruction: "검사 문서 열기", dependencies: [1]), dependencies: [result], goal: "synthetic document check")
    try require(repeated.artifact == output.artifact, "reopening the same step keeps one matching TextEdit document and the same file")
    print("DARVIS_WORK_PLAN_LIVE_DOCUMENT_OK: \(directory.path)")
}

func workPlanLiveReadCheck() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-workplan-live-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try TaskStore(directory: directory)
    let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: directory)
    let plan = WorkPlan(goal: "공개 예제 문서 두 개를 읽기", steps: [
        .init(id: 1, title: "Example com", kind: .readPage, instruction: "https://example.com"),
        .init(id: 2, title: "Example org", kind: .readPage, instruction: "https://example.org")
    ])
    var request = TaskRequest(kind: .workPlan, prompt: plan.goal, target: "Darvis"); request.workPlan = plan
    let task = try await host.submit(request)
    for _ in 0..<200 {
        if let record = await store.get(task.id), record.status.isTerminal {
            try require(record.status == .completed && record.workPlan?.completedCount == 2,
                        "real public reads complete through HostClient: \(record.workPlan?.results.map { $0.error ?? $0.status.title } ?? [])")
            try require(record.workPlan?.results.allSatisfy { $0.output.contains("Example Domain") && $0.output.contains("https://example.") } == true,
                        "stored results contain actual fetched text and source URLs")
            print("DARVIS_WORK_PLAN_LIVE_READ_OK")
            return
        }
        try await Task.sleep(for: .milliseconds(200))
    }
    _ = try await host.cancel(task.id)
    throw CheckError.failed("live work plan timeout")
}
