import Foundation
import DarvisCore
import DarvisHost
import DarvisTraceKit

extension SelfTest {
    typealias TraceReplay = TraceTools.TraceReplay
    typealias ReplayError = TraceTools.ReplayError
    typealias ReplayBranch = TraceTools.ReplayBranch
    static func replayTrace(_ recorded: [TraceEvent], in root: URL, faultSeed: UInt64? = nil,
                            branch: ReplayBranch? = nil, expiryEdge: Bool = false) async throws -> TraceReplay {
        try await TraceTools.replayTrace(recorded, in: root, faultSeed: faultSeed, branch: branch, expiryEdge: expiryEdge)
    }
    static func branchTrace(_ recorded: [TraceEvent], at: Int, change: ReplayBranch.Change, writingTo target: URL) async throws -> TraceReplay {
        try await TraceTools.branchTrace(recorded, at: at, change: change, writingTo: target)
    }

    static func traceReplayCheck(_ path: String?) async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-replay-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root); TraceRecorder.shared.configure(directory: nil, enabled: nil) }
        let source = path.map { URL(fileURLWithPath: $0) } ?? replayFixture
        let read = try TraceRecorder.read(source)
        guard read.skipped == 0 else { throw ReplayError.unsupported("\(read.skipped) unreadable lines in \(source.lastPathComponent)") }
        let recorded = read.events

        let run = try await replayTrace(recorded, in: root.appendingPathComponent("same"))
        run.differences.forEach { print("     \($0)") }
        run.violations.forEach { print("     \($0)") }
        try require(run.fake.contains("DONE") && !run.fake.contains("FAIL"), "fake app-server used every recorded line (\(run.fake.split(separator: "\n").last ?? ""))")
        try require(run.differences.isEmpty, "replay takes the recorded status, result, approval and step lanes")
        try require(run.violations.isEmpty, "replay trace keeps every rule")
        guard path == nil else { print("DARVIS_TRACE_REPLAY_OK"); return }

        let changedApproval = try rewrite(recorded, kind: .wireIn) { $0.replacingOccurrences(of: #""swift test""#, with: #""swift build""#) }
        do {
            _ = try await replayTrace(changedApproval, in: root.appendingPathComponent("approval"))
            throw CheckError.failed("changed approval request replayed without notice")
        } catch let error as ReplayError {
            guard case .approvalDiffers = error else { throw error }
            print("PASS: a changed approval request is caught before the recorded decision is replayed")
        }

        let changedRequest = try rewrite(recorded, kind: .wireOut) { $0.replacingOccurrences(of: #""method":"turn\/start""#, with: #""method":"turn\/begin""#)
            .replacingOccurrences(of: #""method":"turn/start""#, with: #""method":"turn/begin""#) }
        let diverged = try await replayTrace(changedRequest, in: root.appendingPathComponent("request"))
        diverged.differences.forEach { print("     (expected) \($0)") }
        try require(diverged.fake.contains("FAIL") && diverged.fake.contains("expected turn/begin") && !diverged.differences.isEmpty,
                    "a request the recording did not have stops the fake and shows up as a difference")

        let changedParams = try rewrite(recorded, kind: .wireOut) { $0.replacingOccurrences(of: #""text":"command""#, with: #""text":"other""#) }
        let otherParams = try await replayTrace(changedParams, in: root.appendingPathComponent("params"))
        try require(otherParams.fake.contains("FAIL") && otherParams.fake.contains("params differ"), "changed request params stop the fake")

        let cancelled = root.appendingPathComponent("cancel.jsonl")
        try await recordCodexRun(mode: "cancel", to: cancelled)
        let cancelRun = try await replayTrace(try TraceRecorder.read(cancelled).events, in: root.appendingPathComponent("cancel"))
        cancelRun.differences.forEach { print("     \($0)") }
        try require(cancelRun.fake.contains("PAUSE 0") && !cancelRun.fake.contains("FAIL") && cancelRun.differences.isEmpty
                    && cancelRun.violations.isEmpty && cancelRun.recorded["approval"]?.contains("cancel") == true,
                    "a cancelled run replays its cancel at the recorded point (\(cancelRun.fake.split(separator: "\n").last ?? ""))")

        let ruled = root.appendingPathComponent("rule.jsonl")
        try await recordCodexRun(mode: "rule", to: ruled)
        let ruleRun = try await replayTrace(try TraceRecorder.read(ruled).events, in: root.appendingPathComponent("rule"))
        ruleRun.differences.forEach { print("     \($0)") }
        ruleRun.violations.forEach { print("     \($0)") }
        try require(!ruleRun.fake.contains("FAIL") && ruleRun.differences.isEmpty && ruleRun.violations.isEmpty
                    && ruleRun.replayed["approval"]?.contains { $0.hasPrefix("approval.auto ") } == true,
                    "a run a standing rule allowed replays with its rule (\(ruleRun.fake.split(separator: "\n").last ?? ""))")
        let midway = root.appendingPathComponent("rule-midway.jsonl")
        try await recordCodexRun(mode: "rule-midway", to: midway)
        let midwayRun = try await replayTrace(try TraceRecorder.read(midway).events, in: root.appendingPathComponent("rule-midway"))
        midwayRun.differences.forEach { print("     \($0)") }
        try require(!midwayRun.fake.contains("FAIL") && midwayRun.differences.isEmpty && midwayRun.violations.isEmpty
                    && midwayRun.replayed["approval"]?.first?.hasPrefix("approval.await ") == true,
                    "a rule added mid-run answers only the cards after it in the replay")

        try require(cancelRun.fake.contains("Darvis ended the session as recorded"), "the cancelled run's end is Darvis's own (`[eof]` self)")

        try await inactivityReplayCheck(in: root.appendingPathComponent("inactivity"))
        try await unansweredInterruptReplayCheck(in: root.appendingPathComponent("deaf"))
        try await launchReplayCheck(in: root.appendingPathComponent("plan"))
        try await userSideReplayCheck(in: root.appendingPathComponent("user"))
        print("DARVIS_TRACE_REPLAY_OK")
    }

    static func traceRecordFixture(_ out: String?) async throws {
        guard let out else { throw CheckError.failed("usage: darvis-selftest --trace-record <out.jsonl> [inactivity]") }
        if CommandLine.arguments.last == "inactivity" {
            try await recordInactivityRun(to: URL(fileURLWithPath: out))
        } else if CommandLine.arguments.last == "plan" {
            try await recordPlanRun(to: URL(fileURLWithPath: out))
        } else if let mode = CommandLine.arguments.last, ["steer", "ask"].contains(mode) {
            try await recordTalkRun(mode, to: URL(fileURLWithPath: out))
        } else if let mode = CommandLine.arguments.last, ["secret", "local-command"].contains(mode) {
            try await recordCodexRun(mode: mode, to: URL(fileURLWithPath: out))
        } else {
            try await recordCodexRun(mode: "command", to: URL(fileURLWithPath: out))
        }
        print("DARVIS_TRACE_RECORDED \(out)")
    }

    static func inactivityReplayCheck(in root: URL) async throws {
        let recorded = try TraceRecorder.read(inactivityTraceFixture).events
        try require(recorded.contains { $0.kind == .timerFired && $0.name == "inactivity" }, "the inactivity fixture has its timer line")
        try require(TraceCheck.check(recorded).isEmpty, "the inactivity fixture keeps every rule")
        let run = try await replayTrace(recorded, in: root)
        run.differences.forEach { print("     \($0)") }
        run.violations.forEach { print("     \($0)") }
        try require(run.fake.contains("DONE") && !run.fake.contains("FAIL") && run.differences.isEmpty && run.violations.isEmpty
                    && run.replayed["timer"] == ["inactivity"] && run.replayed["status"]?.last?.hasPrefix("unknown") == true,
                    "an inactivity-interrupted run replays its timer at the recorded point (\(run.fake.split(separator: "\n").last ?? ""))")
        let uncaused = TraceCheck.check(recorded.filter { $0.kind != .timerFired })
        try require(uncaused.map(\.rule) == [.interruptWithoutCause], "an interrupt with no cancel or timer line before it is flagged (\(uncaused))")
        print("PASS: the inactivity timer replays where it fired, and an interrupt without a cause is flagged")
    }

    static func unansweredInterruptReplayCheck(in root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (name, stop) in [("deaf-stop", true), ("deaf-idle", false)] {
            let file = root.appendingPathComponent("\(name).jsonl")
            try await recordScriptedRun(quietFixture, request: .init(kind: .codex, prompt: "deaf", target: "Codex", projectPath: ""), inactivity: stop ? 600 : 3, grace: 1, stop: stop, to: file) { done in
                try require(done.status.isTerminal && done.status != .completed, "recorded \(name) run ended \(done.status.rawValue): \(done.error ?? "")")
            }
            let recorded = try TraceRecorder.read(file).events
            let timer = stop ? "cancel-fallback" : "interrupt-grace"
            try require(recorded.contains { $0.kind == .timerFired && $0.name == timer }, "the \(name) run fired \(timer)")
            let run = try await replayTrace(recorded, in: root.appendingPathComponent(name))
            run.differences.forEach { print("     \($0)") }
            try require(run.fake.contains("DONE") && !run.fake.contains("FAIL") && run.differences.isEmpty && run.violations.isEmpty,
                        "a run ended by \(timer) replays (\(run.fake.split(separator: "\n").last ?? ""))")
        }
    }

    static let quietFixture = #"""
    #!/usr/bin/python3
    import json,sys
    def emit(v): print(json.dumps(v),flush=True)
    deaf=False
    for line in sys.stdin:
        v=json.loads(line); m=v.get('method')
        if m=='initialize': emit({'id':v['id'],'result':{}})
        elif m=='thread/start': emit({'id':v['id'],'result':{'thread':{'id':'thread'}}})
        elif m=='turn/start':
            deaf=v['params']['input'][0]['text']=='deaf'
            emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
        elif m=='turn/interrupt' and not deaf:
            emit({'id':v['id'],'result':{}})
            emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':'interrupted'}}})
    """#

    static func launchReplayCheck(in root: URL) async throws {
        let recorded = try TraceRecorder.read(planTraceFixture).events
        let launch = try unwrapOrFail(recorded.first { $0.kind == .launch }?.text.flatMap(CodexLaunch.init(traceText:)), "the plan fixture has a launch line")
        try require(launch.mode == .plan && launch.instruction == .mode, "the plan fixture's launch is a 계획 run")
        let run = try await replayTrace(recorded, in: root.appendingPathComponent("with-launch"))
        run.differences.forEach { print("     \($0)") }
        try require(run.fake.contains("DONE") && !run.fake.contains("FAIL") && run.differences.isEmpty && run.violations.isEmpty
                    && run.replayed["launch"] == run.recorded["launch"],
                    "a 계획 run replays from its launch line (\(run.fake.split(separator: "\n").last ?? ""))")
        let rebuilt = try await replayTrace(recorded.filter { $0.kind != .launch }, in: root.appendingPathComponent("without-launch"))
        try require(rebuilt.fake.contains("FAIL") && !rebuilt.differences.isEmpty,
                    "without its launch line the same trace does not replay (\(rebuilt.fake.split(separator: "\n").last ?? ""))")
        let noProject = recorded.map { event -> TraceEvent in
            guard event.kind == .acceptPersisted else { return event }
            var copy = event; copy.project = nil; return copy
        }
        let conversationLike = try await replayTrace(noProject, in: root.appendingPathComponent("no-project"))
        try require(conversationLike.fake.contains("DONE") && !conversationLike.fake.contains("FAIL") && conversationLike.differences.isEmpty,
                    "a trace whose accept line has no project replays in its launch folder (\(conversationLike.fake.split(separator: "\n").last ?? ""))")
        try require(!(launch.cwd.isEmpty) && !(recorded.first { $0.kind == .launch }?.text ?? "").contains("\"prompt\""),
                    "the launch line leaves the prompt to the recorded turn/start")
        let chat = root.appendingPathComponent("conversation.jsonl")
        var ask = TaskRequest(kind: .codex, prompt: "hello", target: "Codex", projectPath: nil)
        ask.agentConversation = true
        ask.codexPrompt = CodexPromptDraft(original: "hello", text: "hello")
        try await recordScriptedRun(conversationFixture, request: ask, inactivity: 600, to: chat) {
            try require($0.status == .failed, "recorded conversation run ended \($0.status.rawValue): \($0.error ?? "")")
        }
        let chatRun = try await replayTrace(try TraceRecorder.read(chat).events, in: root.appendingPathComponent("conversation"))
        chatRun.differences.forEach { print("     \($0)") }
        try require(chatRun.fake.contains("DONE") && !chatRun.fake.contains("FAIL") && chatRun.differences.isEmpty
                    && chatRun.replayed["status"]?.last == "failed",
                    "a failed Codex conversation replays as a conversation and ends failed (\(chatRun.fake.split(separator: "\n").last ?? ""))")
        print("PASS: a 계획 run replays from its launch line, and not without it")
    }

    static let planFixture = #"""
    #!/usr/bin/python3
    import json,sys
    def emit(v): print(json.dumps(v),flush=True)
    for line in sys.stdin:
        v=json.loads(line); m=v.get('method')
        if m=='initialize': emit({'id':v['id'],'result':{}})
        elif m=='config/read': emit({'id':v['id'],'result':{'config':{'mcp_servers':{'docs':{}}}}})
        elif m=='thread/start':
            assert v['params']['approvalPolicy']=='never' and v['params']['config']['mcp_servers']['docs']['enabled'] is False
            emit({'id':v['id'],'result':{'thread':{'id':'thread'}}})
        elif m=='turn/start':
            emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
            emit({'method':'item/completed','params':{'threadId':'thread','turnId':'turn','item':{'id':'m','type':'agentMessage','text':'계획: 읽고, 고치고, 확인해요.'}}})
            emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':'completed'}}})
    """#

    static func userSideReplayCheck(in root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for mode in ["steer", "ask"] {
            let file = root.appendingPathComponent("\(mode).jsonl")
            try await recordTalkRun(mode, to: file)
            let recorded = try TraceRecorder.read(file).events
            try require(recorded.contains { $0.kind == (mode == "steer" ? .steerClaim : .inputAnswer) }, "the \(mode) run has its line")
            let run = try await replayTrace(recorded, in: root.appendingPathComponent(mode))
            run.differences.forEach { print("     \($0)") }
            try require(run.fake.contains("DONE") && !run.fake.contains("FAIL") && run.differences.isEmpty && run.violations.isEmpty
                        && run.replayed["user"]?.isEmpty == false,
                        "a run with \(mode == "steer" ? "a 한마디" : "an answered question") replays (\(run.fake.split(separator: "\n").last ?? ""))")
        }
        let secret = root.appendingPathComponent("secret.jsonl")
        try await recordCodexRun(mode: "secret", to: secret)
        let secretEvents = try TraceRecorder.read(secret).events
        try require(secretEvents.contains { $0.isReplayStep && ($0.text ?? "").contains("--token") && !($0.text ?? "").contains("abc123SECRETvalue") },
                    "the secret flag's value is cut from the trace")
        let secretRun = try await replayTrace(secretEvents, in: root.appendingPathComponent("secret"))
        secretRun.differences.forEach { print("     \($0)") }
        try require(secretRun.fake.contains("DONE") && !secretRun.fake.contains("FAIL") && secretRun.differences.isEmpty,
                    "an approval whose command lost a secret in the trace still replays (\(secretRun.fake.split(separator: "\n").last ?? ""))")
    }

    static let talkFixture = #"""
    #!/usr/bin/python3
    import json,sys
    def emit(v): print(json.dumps(v),flush=True)
    def done():
        emit({'method':'item/completed','params':{'threadId':'thread','turnId':'turn','item':{'id':'m','type':'agentMessage','text':'반영해서 마쳤어요.'}}})
        emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':'completed'}}})
    for line in sys.stdin:
        v=json.loads(line); m=v.get('method')
        if m=='initialize': emit({'id':v['id'],'result':{}})
        elif m=='thread/start': emit({'id':v['id'],'result':{'thread':{'id':'thread'}}})
        elif m=='turn/start':
            emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
            if v['params']['input'][0]['text']=='ask':
                emit({'id':'ask-1','method':'item/tool/requestUserInput','params':{'threadId':'thread','turnId':'turn','itemId':'q-item','isBlocking':True,
                      'questions':[{'id':'q','header':'범위','question':'어디까지 할까요?','options':[{'label':'전부','description':'모든 파일'}]}]}})
        elif m=='turn/steer':
            emit({'id':v['id'],'result':{'turnId':'turn'}}); done()
        elif m is None and v.get('id')=='ask-1': done()
    """#

    static func recordTalkRun(_ mode: String, to target: URL) async throws {
        try await recordScriptedRun(talkFixture, request: .init(kind: .codex, prompt: mode, target: "Codex", projectPath: ""), inactivity: 600, to: target,
                                    during: { host, store, task in
            if mode == "steer" {
                _ = try await inputRecord(store, id: task) { $0.turnID != nil || $0.status.isTerminal }
                let path = await store.get(task)?.projectPath ?? ""
                _ = try await host.steer(task, text: "\(path)/Package.swift 테스트도 같이 봐 줘", requestID: UUID())
            } else {
                let asked = try await inputRecord(store, id: task) { $0.pendingInput != nil || $0.status.isTerminal }
                guard let question = asked.pendingInput else { throw CheckError.failed("no question: \(asked.error ?? "")") }
                _ = try await host.answer(task, submission: .init(inputID: question.id, answers: ["q": "전부"]))
            }
        }) { try require($0.status == .completed, "recorded \(mode) run ended \($0.status.rawValue): \($0.error ?? "")") }
    }

    static let conversationFixture = #"""
    #!/usr/bin/python3
    import json,sys
    def emit(v): print(json.dumps(v),flush=True)
    for line in sys.stdin:
        v=json.loads(line); m=v.get('method')
        if m=='initialize': emit({'id':v['id'],'result':{}})
        elif m=='config/read': emit({'id':v['id'],'result':{'config':{'mcp_servers':{}}}})
        elif m=='thread/start': emit({'id':v['id'],'result':{'thread':{'id':'thread'},'runtimeWorkspaceRoots':[]}})
        elif m=='mcpServerStatus/list': emit({'id':v['id'],'result':{'data':[]}})
        elif m=='turn/start':
            emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
            emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':'failed','error':{'message':'model error'}}}})
    """#

    static func recordPlanRun(to target: URL) async throws {
        var request = TaskRequest(kind: .codex, prompt: "plan", target: "Codex", projectPath: "")
        request.agentMode = AgentMode.plan.rawValue
        try await recordScriptedRun(planFixture, request: request, inactivity: 600, to: target) {
            try require($0.status == .completed, "recorded plan run ended \($0.status.rawValue): \($0.error ?? "")")
        }
    }

    static func recordInactivityRun(to target: URL) async throws {
        try await recordScriptedRun(quietFixture, request: .init(kind: .codex, prompt: "quiet", target: "Codex", projectPath: ""),
                                    inactivity: 3, grace: 5, stop: false, to: target) { done in
            try require(done.status == .unknown && done.error?.contains("응답이 없어 중단") == true,
                        "recorded inactivity run ended \(done.status.rawValue): \(done.error ?? "")")
        }
    }

    static func recordScriptedRun(_ fixture: String, request: TaskRequest, inactivity: Int, grace: Int = 5, stop: Bool = false, to target: URL,
                                  during: ((HostClient, TaskStore, UUID) async throws -> Void)? = nil,
                                  check: (TaskRecord) throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-record-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root); TraceRecorder.shared.configure(directory: nil, enabled: nil) }
        let script = root.appendingPathComponent("codex-scripted")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(fixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        var warm = ChildProcess.Command(executable: script, arguments: [], environment: [:], input: Data())
        warm.directory = root
        _ = await ChildProcess.executeLocal(warm, timeout: 60)
        TraceRecorder.shared.configure(directory: root.appendingPathComponent("traces"), enabled: true)
        let directory = root.appendingPathComponent("project")
        let store = try TaskStore(directory: directory)
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [directory], approvalDirectory: directory,
                              codexInactivityTimeout: inactivity, codexInterruptGrace: grace)
        var placed = request
        if request.agentConversation != true { placed.projectPath = directory.path }
        let task = try await host.submit(placed)
        if stop {
            _ = try await inputRecord(store, id: task.id) { $0.turnID != nil || $0.status.isTerminal }
            _ = try? await host.cancel(task.id)
        }
        try await during?(host, store, task.id)
        let done = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        try check(done)
        try await awaitEndOfWire(task.id)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: TraceRecorder.shared.file(for: task.id), to: target)
    }

    static func awaitEndOfWire(_ task: UUID) async throws {
        for _ in 0..<250 {
            TraceRecorder.shared.flush()
            if (try? TraceRecorder.read(TraceRecorder.shared.file(for: task)).events.contains { $0.text == "[eof]" }) == true { return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    static var planTraceFixture: URL { replayFixture.deletingLastPathComponent().appendingPathComponent("codex-plan.jsonl") }

    static var inactivityTraceFixture: URL { replayFixture.deletingLastPathComponent().appendingPathComponent("codex-inactivity.jsonl") }

    static func recordCodexRun(mode: String, to target: URL) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-record-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root); TraceRecorder.shared.configure(directory: nil, enabled: nil) }
        let script = root.appendingPathComponent("codex-fixture")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let emit = "def emit(v): print(json.dumps(v),flush=True)\n"
        guard approvalFixture.contains(emit) else { throw CheckError.failed("approval fixture changed: no emit helper") }
        let completing = approvalFixture.replacingOccurrences(of: emit, with: emit + """
        _emit=emit
        def emit(v):
            _emit(v)
            if v.get('method')=='item/agentMessage/delta':
                p=v['params']; _emit({'method':'item/completed','params':{'threadId':p['threadId'],'turnId':p['turnId'],'item':{'id':'message','type':'agentMessage','text':p['delta']}}})

        """)
            .replacingOccurrences(of: "p.update(command='swift test',", with: "p.update(command='swift test --token abc123SECRETvalue' if mode=='secret' else 'swift test',")
        guard completing.contains("mode=='secret'") else { throw CheckError.failed("approval fixture changed: no command line to vary") }
        try Data(completing.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        TraceRecorder.shared.configure(directory: root.appendingPathComponent("traces"), enabled: true)
        let directory = root.appendingPathComponent("project")
        let store = try TaskStore(directory: directory)
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [directory], approvalDirectory: directory)
        if mode == "rule" { try await host.addApprovalRule(kind: .command, command: "swift test", folder: directory) }
        let prompt = ["rule": "command", "rule-midway": "session update second.txt"][mode] ?? mode
        let task = try await host.submit(.init(kind: .codex, prompt: prompt, target: "Codex", projectPath: directory.path))
        if mode != "rule" {
            let waiting = try await inputRecord(store, id: task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
            guard let approval = waiting.pendingApproval else { throw CheckError.failed("no approval: \(waiting.error ?? "")") }
            if mode == "rule-midway" { try await host.addApprovalRule(kind: .fileChange, command: nil, folder: directory) }
            if mode == "cancel" { _ = try await host.cancel(task.id) }
            else { _ = try await host.decideApproval(task.id, submission: .init(approval: approval, decision: .accept)) }
        }
        let done = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        try require(done.status == (mode == "cancel" ? .cancelled : .completed), "recorded \(mode) run ended \(done.status.rawValue)")
        try await awaitEndOfWire(task.id)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: TraceRecorder.shared.file(for: task.id), to: target)
        TraceRecorder.shared.configure(directory: nil, enabled: nil)
    }

    static var replayFixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Tests/TraceFixtures/codex-command.jsonl")
    }

    private static func rewrite(_ events: [TraceEvent], kind: TraceEvent.Kind, _ change: (String) -> String) throws -> [TraceEvent] {
        let changed = events.map { event -> TraceEvent in
            guard event.kind == kind, let text = event.text else { return event }
            var copy = event; copy.text = change(text); return copy
        }
        guard changed != events else { throw CheckError.failed("fixture has nothing to change for \(kind.rawValue)") }
        return changed
    }
}
