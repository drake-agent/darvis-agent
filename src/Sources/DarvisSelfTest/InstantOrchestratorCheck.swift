import Foundation
import DarvisCore
import DarvisHost

private actor StubInstantRunner: InstantWorkerRunner {
    var launched: [InstantWorkerRequest] = []
    var resumed: [(taskID: String, sessionID: String, followUp: String)] = []
    var cancelled: [UUID] = []
    var activeNow = 0
    var maxObservedConcurrency = 0
    var script: [String: (delayMs: Int, outcome: InstantOutcome, sessionID: String?, files: [String], summary: String)] = [:]
    var holdTasks: Set<String> = []
    private var heldContinuations: [String: CheckedContinuation<InstantWorkerOutcome, Error>] = [:]

    func configure(_ map: [String: (delayMs: Int, outcome: InstantOutcome, sessionID: String?, files: [String], summary: String)]) {
        script = map
    }

    func hold(_ taskIDs: Set<String>) { holdTasks = taskIDs }

    func release(_ taskID: String, outcome: InstantWorkerOutcome) {
        if let cont = heldContinuations.removeValue(forKey: taskID) {
            cont.resume(returning: outcome)
        }
    }

    func launch(_ request: InstantWorkerRequest) async throws -> InstantWorkerOutcome {
        launched.append(request)
        activeNow += 1
        maxObservedConcurrency = max(maxObservedConcurrency, activeNow)
        defer { activeNow -= 1 }

        if holdTasks.contains(request.taskID) {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    heldContinuations[request.taskID] = cont
                }
            } onCancel: {
                Task { await self.cancelHeld(request.taskID) }
            }
        }

        let plan = script[request.taskID] ?? (0, .succeeded, "sess-\(request.taskID)", [], "done \(request.taskID)")
        if plan.delayMs > 0 {
            try await Task.sleep(for: .milliseconds(plan.delayMs))
        }
        return InstantWorkerOutcome(
            sessionID: plan.sessionID,
            report: InstantReport(outcome: plan.outcome, summary: plan.summary, filesModified: plan.files)
        )
    }

    func resume(_ request: InstantWorkerRequest, sessionID: String, followUp: String) async throws -> InstantWorkerOutcome {
        resumed.append((request.taskID, sessionID, followUp))
        return InstantWorkerOutcome(
            sessionID: sessionID,
            report: InstantReport(outcome: .succeeded, summary: "resumed: \(followUp)", filesModified: ["updated.html"])
        )
    }

    func cancel(dispatchID: UUID) async {
        cancelled.append(dispatchID)
    }

    private func cancelHeld(_ taskID: String) {
        if let cont = heldContinuations.removeValue(forKey: taskID) {
            cont.resume(throwing: CancellationError())
        }
    }
}

private actor FailingProvisioner: InstantWorkspaceProvisioner {
    let inner: LocalInstantWorkspaceProvisioner
    var failPrepareTaskIDs: Set<String> = []
    var failCleanup = false
    var cleanedPaths: [String] = []

    init(scratchRoot: URL) { self.inner = LocalInstantWorkspaceProvisioner(scratchRoot: scratchRoot) }
    func setFailPrepare(_ ids: Set<String>) { failPrepareTaskIDs = ids }
    func setFailCleanup(_ fail: Bool) { failCleanup = fail }

    func prepare(runID: UUID, taskID: String, mode: InstantWorkspaceMode, rootFolder: String) async throws -> InstantWorkspace {
        if failPrepareTaskIDs.contains(taskID) {
            throw InstantRunError.workspaceFailed("simulated prepare failure for \(taskID)")
        }
        return try await inner.prepare(runID: runID, taskID: taskID, mode: mode, rootFolder: rootFolder)
    }

    func cleanup(runID: UUID, taskID: String, workspace: InstantWorkspace, rootFolder: String) async throws {
        cleanedPaths.append(workspace.path)
        if failCleanup {
            throw InstantRunError.workspaceFailed("simulated cleanup failure")
        }
        try await inner.cleanup(runID: runID, taskID: taskID, workspace: workspace, rootFolder: rootFolder)
    }
}

private actor ArtifactCollector {
    var received: [(UUID, [InstantArtifact])] = []
    func record(_ runID: UUID, _ items: [InstantArtifact]) { received.append((runID, items)) }
}

extension SelfTest {
    static func instantOrchestratorCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-instant-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeSecret = "ghp_" + String(repeating: "a", count: 36)
        do {
            try InstantDAG.validate(objective: "cycle", tasks: [
                InstantTask(id: "a", title: "A", spec: "s", dependencies: ["b"]),
                InstantTask(id: "b", title: "B", spec: "s", dependencies: ["a"]),
            ], maxDepth: 3)
            throw CheckError.failed("accepted DAG cycle")
        } catch InstantRunError.cycleDetected {}

        do {
            try InstantDAG.validate(objective: "bad dep", tasks: [
                InstantTask(id: "a", title: "A", spec: "s", dependencies: ["missing"]),
            ], maxDepth: 3)
            throw CheckError.failed("accepted unknown dependency")
        } catch InstantRunError.unknownDependency {}

        do {
            try InstantDAG.validate(objective: "bad id", tasks: [
                InstantTask(id: "../escape", title: "A", spec: "s"),
            ], maxDepth: 3)
            throw CheckError.failed("accepted path-traversal task id")
        } catch InstantRunError.invalidTaskID {}

        do {
            try InstantDAG.validate(objective: "case dup", tasks: [
                InstantTask(id: "Mock-A", title: "A", spec: "s"),
                InstantTask(id: "mock-a", title: "B", spec: "s"),
            ], maxDepth: 3)
            throw CheckError.failed("accepted case-insensitive duplicate task id")
        } catch InstantRunError.duplicateTaskID {}

        do {
            try InstantDAG.validate(objective: "secret", tasks: [
                InstantTask(id: "a", title: "A", spec: "use \(fakeSecret)"),
            ], maxDepth: 3)
            throw CheckError.failed("accepted secret in task spec")
        } catch InstantRunError.secretDetected {}

        do {
            try InstantDAG.validate(objective: "secret model", tasks: [
                InstantTask(id: "a", title: "A", spec: "ok", model: fakeSecret),
            ], maxDepth: 3)
            throw CheckError.failed("accepted secret in task model")
        } catch InstantRunError.secretDetected {}

        let storeFile = root.appendingPathComponent("instant-runs.json")
        let scratchRoot = root.appendingPathComponent("scratch", isDirectory: true)
        let store = InstantRunStore(file: storeFile)
        let provisioner = LocalInstantWorkspaceProvisioner(scratchRoot: scratchRoot)
        let runner = StubInstantRunner()
        let artifacts = ArtifactCollector()
        await runner.configure([
            "mock-a": (20, .succeeded, "sess-a", ["notes.md", "preview-a.png", "mockup-a.html", "../../etc/passwd", "/etc/hosts"], "시안 A 완료"),
            "mock-b": (20, .succeeded, "sess-b", ["mockup-b.html"], "시안 B 완료"),
            "synth": (10, .succeeded, "sess-synth", ["comparison.md"], "비교 정리 완료"),
        ])

        let engine = InstantRunEngine(store: store, provisioner: provisioner, runner: runner, endpointPath: "/tmp/test.endpoint") { runID, items in
            await artifacts.record(runID, items)
        }

        let started = try await engine.startRun(
            objective: "3가지 노치 시안 빠르게 비교",
            rootFolder: root.path,
            tasks: [
                InstantTask(id: "mock-a", title: "시안 A", spec: "HTML 목업 A", workerKind: .claude, workspaceMode: .scratch),
                InstantTask(id: "mock-b", title: "시안 B", spec: "HTML 목업 B", workerKind: .codex, workspaceMode: .scratch),
                InstantTask(id: "synth", title: "비교 요약", spec: "A/B 비교", dependencies: ["mock-a", "mock-b"], workerKind: .agy, workspaceMode: .scratch),
            ],
            maxConcurrency: 2
        )
        let settled = try await engine.waitUntilSettled(runID: started.id, timeoutSeconds: 5.0)
        try require(settled.state == .completed, "DAG run settles as completed")
        try require(settled.tasks.allSatisfy { $0.status == .hibernated }, "completed tasks with sessionIDs auto-hibernate")
        let launchOrder = await runner.launched.map(\.taskID)
        try require(launchOrder.count == 3 && launchOrder.last == "synth", "dependent task synth runs only after mock-a and mock-b finish")
        let maxConc = await runner.maxObservedConcurrency
        try require(maxConc <= 2, "engine enforces maxConcurrency (\(maxConc))")

        let firstReq = await runner.launched.first
        try require(firstReq?.environment["DARVIS_TRACK"] == "instant"
                    && firstReq?.environment["DARVIS_RUN_ID"] == started.id.uuidString
                    && firstReq?.preamble.contains("darvis-agent-hook decide") == true
                    && firstReq?.preamble.contains("darvis-agent-hook done") == false,
                    "worker receives Instant Track env vars and accurate live preamble")

        let projected = await engine.artifacts(runID: started.id)
        let receivedArtifacts = await artifacts.received
        try require(projected.count == 5
                    && projected[0].kind == .htmlMockup && projected[1].kind == .htmlMockup
                    && projected[2].kind == .image
                    && projected[3].kind == .codeDiff && projected[4].kind == .codeDiff
                    && projected.allSatisfy { $0.id.hasPrefix("\(started.id.uuidString):") }
                    && !projected.contains { $0.path.contains("/etc/") }
                    && !receivedArtifacts.isEmpty,
                    "artifacts sort HTML->image->codeDiff, carry run-scoped IDs, and reject escaping paths")

        let statusOutput = InstantDAG.formatStatus(settled)
        try require(statusOutput.contains(started.id.uuidString), "formatStatus prints full run UUID for follow-up calls")

        let stressRunner = StubInstantRunner()
        let stressEngine = InstantRunEngine(store: store, provisioner: provisioner, runner: stressRunner)
        let stressTasks = (1...18).map { i in
            InstantTask(id: "t\(i)", title: "T\(i)", spec: "work \(i)", workspaceMode: .scratch)
        }
        let stressRun = try await stressEngine.startRun(objective: "병렬 완료 레이스 검증", rootFolder: root.path,
                                                        tasks: stressTasks, maxConcurrency: 6)
        let stressSettled = try await stressEngine.waitUntilSettled(runID: stressRun.id, timeoutSeconds: 10.0)
        try require(stressSettled.state == .completed && stressSettled.tasks.count == 18
                    && stressSettled.tasks.allSatisfy { $0.status == .hibernated },
                    "18 parallel completions settle with zero lost updates")

        let crashFile = root.appendingPathComponent("crash-recovery.json")
        let crashStore = InstantRunStore(file: crashFile)
        let crashDispatch = InstantDispatch(taskID: "hung", workerKind: .claude, workspacePath: root.path)
        let crashedRun = InstantRun(objective: "크래시 복구", rootFolder: root.path, state: .active, tasks: [
            InstantTask(id: "hung", title: "실행중", spec: "s", status: .running, activeDispatchID: crashDispatch.id, dispatches: [crashDispatch]),
            InstantTask(id: "after", title: "후속", spec: "s", dependencies: ["hung"], status: .pending),
        ])
        _ = try await crashStore.insert(crashedRun)
        let recoveredStore = InstantRunStore(file: crashFile)
        let recovered = await recoveredStore.run(crashedRun.id)
        try require(recovered?.state == .failed
                    && recovered?.task("hung")?.status == .failed
                    && recovered?.task("hung")?.activeDispatchID == nil
                    && recovered?.task("after")?.status == .cancelled,
                    "InstantRunStore recovers stale .running tasks to .failed and cancels dependents on launch")

        let resumedStart = try await engine.resumeTask(runID: started.id, taskID: "mock-a", followUp: "여백을 20% 늘려 줘")
        try require(resumedStart.task("mock-a")?.status == .running, "resumeTask wakes hibernated task")
        let afterResume = try await engine.waitUntilSettled(runID: started.id, timeoutSeconds: 3.0)
        let resumeCalls = await runner.resumed
        try require(afterResume.state == .completed && resumeCalls.count == 1
                    && resumeCalls[0].sessionID == "sess-a" && resumeCalls[0].followUp == "여백을 20% 늘려 줘",
                    "resumeTask passes saved sessionID and followUp cleanly")

        let holdRunner = StubInstantRunner()
        await holdRunner.hold(["root-a", "child-1", "grandchild-1", "slot-1", "slot-2"])
        let cascadeEngine = InstantRunEngine(store: store, provisioner: provisioner, runner: holdRunner)
        let nestedRun = try await cascadeEngine.startRun(
            objective: "중첩 워커 테스트",
            rootFolder: root.path,
            tasks: [InstantTask(id: "root-a", title: "루트", spec: "작업", workspaceMode: .scratch)],
            maxDepth: 2,
            maxConcurrency: 4
        )
        _ = try await cascadeEngine.spawnSubtask(runID: nestedRun.id, parentTaskID: "root-a", id: "child-1", title: "자식", spec: "하위 1")
        _ = try await cascadeEngine.spawnSubtask(runID: nestedRun.id, parentTaskID: "child-1", id: "grandchild-1", title: "손자", spec: "하위 2")
        do {
            _ = try await cascadeEngine.spawnSubtask(runID: nestedRun.id, parentTaskID: "grandchild-1", id: "too-deep", title: "초과", spec: "깊이 3")
            throw CheckError.failed("allowed subtask past maxDepth")
        } catch InstantRunError.maxDepthExceeded(depth: 3, maxDepth: 2) {}

        let activeRootDispatch = await cascadeEngine.run(nestedRun.id)?.task("root-a")?.activeDispatchID
        guard let activeRootDispatch else { throw CheckError.failed("missing activeRootDispatch") }
        let afterParentFail = try await cascadeEngine.recordDone(
            runID: nestedRun.id, taskID: "root-a", dispatchID: activeRootDispatch,
            report: InstantReport(outcome: .failed, summary: "부모 실패")
        )
        try require(afterParentFail.task("root-a")?.status == .failed
                    && afterParentFail.task("child-1")?.status == .cancelled
                    && afterParentFail.task("grandchild-1")?.status == .cancelled,
                    "parent failure cascades cancellation to all nested child subtasks")

        let slotRun = try await cascadeEngine.startRun(
            objective: "슬롯 해제 테스트",
            rootFolder: root.path,
            tasks: [
                InstantTask(id: "slot-1", title: "1", spec: "s", workspaceMode: .scratch),
                InstantTask(id: "slot-2", title: "2", spec: "s", workspaceMode: .scratch),
            ],
            maxConcurrency: 1
        )
        try require(slotRun.task("slot-1")?.status == .running && slotRun.task("slot-2")?.status == .pending,
                    "maxConcurrency 1 holds slot-2 pending")
        let afterSlotCancel = try await cascadeEngine.cancelTask(runID: slotRun.id, taskID: "slot-1")
        try require(afterSlotCancel.task("slot-1")?.status == .cancelled && afterSlotCancel.task("slot-2")?.status == .running,
                    "cancelTask immediately schedules remaining ready task into freed slot")
        _ = try await cascadeEngine.cancelRun(runID: slotRun.id)

        let failProv = FailingProvisioner(scratchRoot: scratchRoot)
        await failProv.setFailPrepare(["bad-ws"])
        let wsRunner = StubInstantRunner()
        let wsEngine = InstantRunEngine(store: store, provisioner: failProv, runner: wsRunner)
        let wsRun = try await wsEngine.startRun(
            objective: "작업 공간 실패 복구",
            rootFolder: root.path,
            tasks: [
                InstantTask(id: "bad-ws", title: "실패", spec: "s", workspaceMode: .scratch),
                InstantTask(id: "good-ws", title: "성공", spec: "s", workspaceMode: .scratch),
            ],
            maxConcurrency: 1
        )
        let wsSettled = try await wsEngine.waitUntilSettled(runID: wsRun.id, timeoutSeconds: 3.0)
        try require(wsSettled.task("bad-ws")?.status == .failed
                    && wsSettled.task("bad-ws")?.latestDispatch?.workspaceOwned == false
                    && wsSettled.task("bad-ws")?.latestDispatch?.workspacePath == ""
                    && wsSettled.task("good-ws")?.status == .hibernated,
                    "prepare failure leaves workspaceOwned=false and immediately schedules next ready task")

        await failProv.setFailCleanup(true)
        do {
            _ = try await wsEngine.discard(runID: wsRun.id)
            throw CheckError.failed("discard succeeded despite cleanup failure")
        } catch InstantRunError.workspaceFailed {}
        let notDiscarded = await wsEngine.run(wsRun.id)
        try require(notDiscarded?.state != .discarded, "run is NOT marked discarded when workspace cleanup fails")
        await failProv.setFailCleanup(false)
        let nowDiscarded = try await wsEngine.discard(runID: wsRun.id)
        try require(nowDiscarded.state == .discarded, "discard succeeds once cleanup succeeds")
        try require((await wsEngine.artifacts(runID: wsRun.id)).isEmpty, "discarded run returns zero Canvas artifacts")

        do {
            _ = try await engine.promote(runID: started.id, taskIDs: ["nonexistent"], kind: .pullRequest, target: "https://example.com/pr/1")
            throw CheckError.failed("promote accepted nonexistent taskID")
        } catch InstantRunError.taskNotFound {}

        let promoted = try await engine.promote(runID: started.id, taskIDs: ["mock-a"], kind: .pullRequest, target: "https://github.com/example-org/darvis/pull/999")
        try require(promoted.state == .promoted && promoted.promotions.count == 1 && promoted.promotions[0].kind == .pullRequest,
                    "promote records provenance for verified completed tasks")

        let scratchPath = started.task("mock-a")?.latestDispatch?.workspacePath ?? ""
        try require(!scratchPath.isEmpty && FileManager.default.fileExists(atPath: scratchPath), "scratch folder exists before discard")
        let discarded = try await engine.discard(runID: started.id)
        try require(discarded.state == .discarded && !FileManager.default.fileExists(atPath: scratchPath),
                    "discard cleans up scratch workspace and marks run discarded")

        do {
            _ = try await engine.cancelRun(runID: started.id)
            throw CheckError.failed("cancelRun allowed on discarded run")
        } catch InstantRunError.runNotActive(.discarded) {}

        let tools = ConversationTools(instantRuns: engine)
        let tasksJSON = #"[{"id":"idea-1","title":"아이디어 1","spec":"초안 작성","worker":"claude","workspace":"scratch"}]"#
        let startCall = try ConversationTools.parse("instant_run_start", arguments: [
            "objective": "빠른 프로토타입", "folder": "", "tasks_json": tasksJSON, "max_concurrency": 2,
        ])
        let statusText = try await tools.performConfirmed(startCall, confirm: { _ in .accepted })
        try require(statusText.contains("즉시 실행") && statusText.contains("idea-1"), "instant_run_start launches via ConversationTools")

        for badArgs: [String: Any] in [
            ["objective": "x", "folder": "", "tasks_json": #"[{"id":"a","title":"A","spec":"s","unknown_key":1}]"#],
            ["objective": "x", "folder": "", "tasks_json": #"[{"id":"a","title":"A","spec":"s","depends_on":"b"}]"#],
            ["objective": "x", "folder": "", "tasks_json": #"[{"id":"a","title":"A","spec":"s","workspace":"worktree"}]"#],
        ] {
            do {
                _ = try ConversationTools.parse("instant_run_start", arguments: badArgs)
                throw CheckError.failed("accepted invalid instant_run_start args: \(badArgs)")
            } catch is DarvisError {}
        }
        do {
            _ = try ConversationTools.parse("instant_run_finish", arguments: [
                "run_id": started.id.uuidString, "action": "discard", "task_id": "mock-a", "target": "",
            ])
            throw CheckError.failed("accepted task_id on discard")
        } catch is DarvisError {}

        let cancelCall = try ConversationTools.parse("instant_run_finish", arguments: [
            "run_id": stressRun.id.uuidString, "action": "cancel", "task_id": "", "target": "",
        ])
        let discardCall = try ConversationTools.parse("instant_run_finish", arguments: [
            "run_id": stressRun.id.uuidString, "action": "discard", "task_id": "", "target": "",
        ])
        let promoteCall = try ConversationTools.parse("instant_run_finish", arguments: [
            "run_id": stressRun.id.uuidString, "action": "promote_dasks", "task_id": "", "target": "노치 시안 본작업",
        ])
        let cancelCard = await tools.approval(for: cancelCall)
        let discardCard = await tools.approval(for: discardCall)
        let promoteCard = await tools.approval(for: promoteCall)
        try require(cancelCard == nil && discardCard?.irreversible == "instant_run_finish" && promoteCard?.irreversible == "instant_run_finish",
                    "instant_run_finish gates discard/promote with irreversible mark while cancel stays ungated")

        do {
            _ = try await tools.perform(discardCall)
            throw CheckError.failed("ungated tools.perform executed discard")
        } catch is DarvisError {}
        do {
            _ = try await tools.performApproved(discardCall, pin: nil, approved: nil)
            throw CheckError.failed("tools.performApproved with nil approval executed discard")
        } catch is DarvisError {}
        do {
            _ = try await tools.performApproved(discardCall, pin: nil, approved: promoteCard)
            throw CheckError.failed("tools.performApproved with mismatched approval card executed discard")
        } catch is DarvisError {}
        let approvedDiscard = try await tools.performConfirmed(discardCall, confirm: { _ in .accepted })
        try require(approvedDiscard.contains("폐기"), "approved discard executes cleanly via performConfirmed")

        let codexArgs = LocalInstantWorkerRunner.buildArguments(kind: .codex, prompt: "make mockup", sessionID: nil, model: nil)
        let codexResumeArgs = LocalInstantWorkerRunner.buildArguments(kind: .codex, prompt: "tweak", sessionID: "thr-1", model: nil)
        let agyResumeArgs = LocalInstantWorkerRunner.buildArguments(kind: .agy, prompt: "tweak", sessionID: "conv-1", model: nil)
        try require(codexArgs.contains("--skip-git-repo-check")
                    && codexResumeArgs.contains("--skip-git-repo-check") && codexResumeArgs.contains("resume")
                    && agyResumeArgs.contains("--conversation") && !agyResumeArgs.contains("--resume"),
                    "CLI arguments use --skip-git-repo-check for Codex and --conversation for Antigravity")

        let parsed = LocalInstantWorkerRunner.parseOutcome(
            status: 0,
            output: #"{"session_id":"cli-sess-42","result":"완료했습니다","files_modified":["out.html"]}"#,
            fallbackSessionID: nil
        )
        try require(parsed.sessionID == "cli-sess-42"
                    && parsed.report.outcome == .succeeded
                    && parsed.report.summary == "완료했습니다"
                    && parsed.report.filesModified == ["out.html"],
                    "LocalInstantWorkerRunner parses structured JSON CLI output")

        let codexNDJSON = #"""
        {"type":"thread.started","thread_id":"codex-thr-9"}
        {"type":"item.completed","item":{"type":"agent_message","text":"목업을 만들었습니다.\n```json\n{\"files_modified\":[\"card.html\"]}\n```"}}
        """#
        let parsedCodex = LocalInstantWorkerRunner.parseOutcome(status: 0, output: codexNDJSON, fallbackSessionID: nil)
        try require(parsedCodex.sessionID == "codex-thr-9" && parsedCodex.report.filesModified.contains("card.html"),
                    "LocalInstantWorkerRunner parses Codex NDJSON thread_id and embedded JSON file list")

        let wsProbeDir = root.appendingPathComponent("ws-probe", isDirectory: true)
        try FileManager.default.createDirectory(at: wsProbeDir, withIntermediateDirectories: true)
        let liveRunner = LocalInstantWorkerRunner(
            claudeExecutable: URL(fileURLWithPath: "/usr/bin/true"),
            runCommand: { cmd, _ in
                if let dir = cmd.directory {
                    do {
                        try "<html>ok</html>".write(to: dir.appendingPathComponent("mockup.html"), atomically: true, encoding: .utf8)
                    } catch {}
                }
                return (0, #"{"session_id":"s-live","result":"HTML 시안을 만들었어요."}"#)
            }
        )
        let liveReq = InstantWorkerRequest(runID: UUID(), taskID: "probe", dispatchID: UUID(), depth: 0,
                                           workerKind: .claude, workspacePath: wsProbeDir.path, workspaceMode: .scratch,
                                           preamble: "go", environment: [:])
        let liveOut = try await liveRunner.launch(liveReq)
        try require(liveOut.sessionID == "s-live" && liveOut.report.filesModified.contains("mockup.html"),
                    "LocalInstantWorkerRunner discovers files created in scratch workspace even when worker replies in natural language")

        let sharedReq = InstantWorkerRequest(runID: UUID(), taskID: "shared-probe", dispatchID: UUID(), depth: 0,
                                             workerKind: .claude, workspacePath: wsProbeDir.path, workspaceMode: .shared,
                                             preamble: "go", environment: [:])
        let sharedRunner = LocalInstantWorkerRunner(
            claudeExecutable: URL(fileURLWithPath: "/usr/bin/true"),
            runCommand: { cmd, _ in
                if let dir = cmd.directory {
                    do {
                        try "sibling".write(to: dir.appendingPathComponent("sibling.html"), atomically: true, encoding: .utf8)
                    } catch {}
                }
                return (0, #"{"session_id":"s-shared","result":"완료"}"#)
            }
        )
        let sharedOut = try await sharedRunner.launch(sharedReq)
        try require(!sharedOut.report.filesModified.contains("sibling.html"),
                    "LocalInstantWorkerRunner does not cross-attribute files in .shared workspace")

        let wtRepo = root.appendingPathComponent("wt-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: wtRepo, withIntermediateDirectories: true)
        func runGit(_ args: [String]) async throws {
            let cmd = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                           arguments: ["-C", wtRepo.path, "-c", "core.hooksPath=/dev/null"] + args,
                                           environment: GitHubCLI.commandEnvironment(), input: Data())
            let res = await ChildProcess.executeLocal(cmd, timeout: 15)
            guard res.status == 0 else { throw CheckError.failed("git \(args.joined(separator: " ")) failed: \(res.output)") }
        }
        try await runGit(["init"])
        try await runGit(["config", "user.email", "test@example.com"])
        try await runGit(["config", "user.name", "Test"])
        try "init".write(to: wtRepo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try await runGit(["add", "README.md"])
        try await runGit(["commit", "-m", "init"])
        let wtRunner = LocalInstantWorkerRunner(
            claudeExecutable: URL(fileURLWithPath: "/usr/bin/true"),
            runCommand: { _, _ in
                do {
                    try "<html>ko</html>".write(to: wtRepo.appendingPathComponent("시안.html"), atomically: true, encoding: .utf8)
                    try "<html>committed</html>".write(to: wtRepo.appendingPathComponent("mockup.html"), atomically: true, encoding: .utf8)
                } catch {}
                let addCmd = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                                  arguments: ["-C", wtRepo.path, "add", "mockup.html"],
                                                  environment: GitHubCLI.commandEnvironment(), input: Data())
                _ = await ChildProcess.executeLocal(addCmd, timeout: 10)
                let commitCmd = ChildProcess.Command(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                                     arguments: ["-C", wtRepo.path, "-c", "core.hooksPath=/dev/null", "commit", "-m", "add mockup"],
                                                     environment: GitHubCLI.commandEnvironment(), input: Data())
                _ = await ChildProcess.executeLocal(commitCmd, timeout: 10)
                return (0, #"{"session_id":"s-wt","result":"완료"}"#)
            }
        )
        let wtReq = InstantWorkerRequest(runID: UUID(), taskID: "wt-probe", dispatchID: UUID(), depth: 0,
                                         workerKind: .claude, workspacePath: wtRepo.path, workspaceMode: .worktree,
                                         preamble: "go", environment: [:])
        let wtOut = try await wtRunner.launch(wtReq)
        try require(wtOut.report.filesModified.contains("시안.html") && wtOut.report.filesModified.contains("mockup.html"),
                    "worktree discovery captures unescaped Korean filenames AND committed files (\(wtOut.report.filesModified))")

        let collideRunID = UUID()
        let existingScratch = LocalInstantWorkspaceProvisioner.expectedScratchFolder(scratchRoot: scratchRoot, runID: collideRunID, taskID: "exist")
        try FileManager.default.createDirectory(at: existingScratch, withIntermediateDirectories: true)
        do {
            _ = try await provisioner.prepare(runID: collideRunID, taskID: "exist", mode: .scratch, rootFolder: root.path)
            throw CheckError.failed("prepare claimed pre-existing scratch folder")
        } catch InstantRunError.workspaceFailed {}

        let partRunner = StubInstantRunner()
        await partRunner.hold(["b"])
        await partRunner.configure([
            "a": (5, .succeeded, "sa", ["a.html"], "A 완료"),
            "c": (5, .succeeded, "sc", ["c.html"], "C 완료"),
        ])
        let partEngine = InstantRunEngine(store: store, provisioner: provisioner, runner: partRunner)
        let partRun = try await partEngine.startRun(
            objective: "부분 승격 후 잔여 작업 진행",
            rootFolder: root.path,
            tasks: [
                InstantTask(id: "a", title: "A", spec: "s", workspaceMode: .scratch),
                InstantTask(id: "b", title: "B", spec: "s", workspaceMode: .scratch),
                InstantTask(id: "c", title: "C", spec: "s", dependencies: ["b"], workspaceMode: .scratch),
            ],
            maxConcurrency: 3
        )
        let waitA = Deadline(seconds: 2.0)
        while !waitA.expired {
            if await partEngine.run(partRun.id)?.task("a")?.status == .hibernated { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let afterPartialPromote = try await partEngine.promote(runID: partRun.id, taskIDs: ["a"], kind: .pullRequest, target: "https://example.com/pr/42")
        try require(afterPartialPromote.state == .active && afterPartialPromote.promotions.count == 1,
                    "promoting task A while B/C remain keeps run active")
        await partRunner.release("b", outcome: InstantWorkerOutcome(sessionID: "sb", report: InstantReport(outcome: .succeeded, summary: "B 완료")))
        let partSettled = try await partEngine.waitUntilSettled(runID: partRun.id, timeoutSeconds: 3.0)
        try require(partSettled.state == .promoted && partSettled.task("c")?.status == .hibernated,
                    "after partial promote, downstream task C runs and settles whole run as promoted")

        let recoverFile = root.appendingPathComponent("recover-pending.json")
        let recStore1 = InstantRunStore(file: recoverFile)
        let recDisp = InstantDispatch(taskID: "a", workerKind: .claude, workspacePath: root.path)
        let recRun = InstantRun(objective: "재시작 독립 작업 복구", rootFolder: root.path, state: .active, tasks: [
            InstantTask(id: "a", title: "A", spec: "s", status: .running, activeDispatchID: recDisp.id, dispatches: [recDisp]),
            InstantTask(id: "b", title: "B", spec: "s", status: .pending, workspaceMode: .scratch),
        ])
        _ = try await recStore1.insert(recRun)
        let recStore2 = InstantRunStore(file: recoverFile)
        let recRunner = StubInstantRunner()
        let recEngine = InstantRunEngine(store: recStore2, provisioner: provisioner, runner: recRunner)
        await recEngine.recoverPendingRuns()
        let recSettled = try await recEngine.waitUntilSettled(runID: recRun.id, timeoutSeconds: 3.0)
        try require(recSettled.task("a")?.status == .failed && recSettled.task("b")?.status == .hibernated,
                    "recoverPendingRuns schedules independent pending task B after restart recovery")

        print("DARVIS_INSTANT_ORCHESTRATOR_OK")
    }
}
