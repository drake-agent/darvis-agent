import Foundation
import DarvisCore
import DarvisHost

public enum TraceTools {
    public struct TraceReplay {
        public var recorded: [String: [String]]
        public var replayed: [String: [String]]
        public var violations: [TraceCheck.Violation]
        public var fake: String
        public var skippedPartials: Int
        public var replayedEvents: [TraceEvent] = []
        public var differences: [String] {
            Self.lanes.compactMap { lane -> String? in
                if lane == "launch", recorded[lane] == nil { return nil }
                let old = recorded[lane] ?? [], new = replayed[lane] ?? []
                guard old != new else { return nil }
                let at = Array(zip(old, new)).firstIndex { $0 != $1 } ?? min(old.count, new.count)
                return "\(lane) differs at step \(at + 1): recorded \(old.dropFirst(at).first ?? "(end)"), replay \(new.dropFirst(at).first ?? "(end)")"
            }
        }
        public static let lanes = ["status", "approval", "step", "timer", "launch", "user"]
    }

    public enum ReplayError: Error, CustomStringConvertible {
        case unsupported(String), approvalDiffers(String), stuck(String)
        public var description: String {
            switch self {
            case .unsupported(let why): "cannot replay: \(why)"
            case .approvalDiffers(let why): "approval differs from the recording: \(why)"
            case .stuck(let why): "replay stuck: \(why)"
            }
        }
    }

    public struct ReplayBranch {
        public enum Change { case decline, lines([[String: Any]]) }
        public var at: Int
        public var change: Change
        public init(at: Int, change: Change) { self.at = at; self.change = change }
    }

    public static func replayTrace(_ recorded: [TraceEvent], in root: URL, faultSeed: UInt64? = nil,
                            branch: ReplayBranch? = nil, expiryEdge: Bool = false) async throws -> TraceReplay {
        guard let start = recorded.first(where: { $0.kind == .acceptPersisted }) else { throw ReplayError.unsupported("no accept line") }
        guard start.name == TaskKind.codex.rawValue else { throw ReplayError.unsupported("task kind \(start.name ?? "?"); only codex tasks replay") }
        if let cut = recorded.firstIndex(where: { $0.kind == .truncated }) { throw ReplayError.unsupported("line \(cut + 1): wire lines were dropped") }
        var launch: CodexLaunch?
        if let line = recorded.first(where: { $0.kind == .launch && $0.source == "codex" }) {
            guard let decoded = line.text.flatMap(CodexLaunch.init(traceText:)) else { throw ReplayError.unsupported("the launch line does not decode") }
            guard decoded.instruction != .other else { throw ReplayError.unsupported("the session carried an instruction a replay cannot rebuild") }
            launch = decoded
        }
        guard let prompt = start.text, let original = start.project ?? launch?.cwd else { throw ReplayError.unsupported("accept line without prompt or project") }
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

        var folders = TraceRecorder.pathForms(original)
        var sessionFolder = project
        if let cwd = launch?.cwd, !folders.contains(cwd) {
            if let base = folders.first(where: { cwd.hasPrefix($0 + "/") }) {
                sessionFolder = project.appendingPathComponent(String(cwd.dropFirst(base.count + 1)), isDirectory: true)
                try FileManager.default.createDirectory(at: sessionFolder, withIntermediateDirectories: true)
            } else {
                folders = (folders + TraceRecorder.pathForms(cwd)).sorted { $0.count > $1.count }
            }
        }
        func mapped(_ value: Any) -> Any {
            switch value {
            case let text as String:
                return folders.reduce(text) { $0.replacingOccurrences(of: $1, with: project.path) }
            case let list as [Any]: return list.map(mapped)
            case let object as [String: Any]: return object.mapValues(mapped)
            default: return value
            }
        }
        var steps: [[String: Any]] = []
        var partials = 0, pauses = 0, wire = 0
        var wireBefore: [Int] = []
        for (index, event) in recorded.enumerated() {
            wireBefore.append(wire)
            if let branch, wire >= branch.at { continue }
            if event.isUserCancel || (event.kind == .timerFired && event.name != Self.approvalExpiry) || event.kind == .steerClaim {
                steps.append(["pause": pauses]); pauses += 1; continue
            }
            guard event.isWireLine, event.source == "codex" else { continue }
            let text = event.text ?? ""
            if text.hasPrefix("[partial ") { partials += 1; continue }
            wire += 1
            if text == "[eof]" { steps.append(["eof": event.name == "self" ? "self" : "peer"]); continue }
            guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else {
                throw ReplayError.unsupported("line \(index + 1) is not a whole JSON line (clipped or cut)")
            }
            steps.append([event.kind == .wireOut ? "out" : "in": mapped(event.kind == .wireOut ? CodexReadGuard.migrated(object) : object)])
        }
        guard !steps.isEmpty else { throw ReplayError.unsupported("no codex wire lines") }
        if let branch {
            guard branch.at > 0, branch.at <= wire else { throw ReplayError.unsupported("branch step \(branch.at) is outside 1…\(wire)") }
            switch branch.change {
            case .lines(let lines): steps += lines
            case .decline:
                let requests = steps.compactMap { $0["in"] as? [String: Any] }.filter { ($0["method"] as? String)?.hasSuffix("requestApproval") == true }
                let replied = Set(steps.compactMap { $0["out"] as? [String: Any] }.filter { $0["method"] == nil }.compactMap { $0["id"].map { "\($0)" } })
                guard let request = requests.last, let id = request["id"], !replied.contains("\(id)"),
                      let params = request["params"] as? [String: Any],
                      let thread = params["threadId"] as? String, let turn = params["turnId"] as? String else {
                    throw ReplayError.unsupported("no approval is waiting after line \(branch.at) to decline")
                }
                let method = request["method"] as? String ?? ""
                if CodexApprovalParser.wireDecision(.decline, method: method, params: params) == "cancel" {
                    steps += [["reply": true],
                              ["in": ["method": "turn/completed", "params": ["threadId": thread, "turn": ["id": turn, "status": "interrupted"]]]]]
                    let wentOn = steps.contains { step in
                        guard let out = step["out"] as? [String: Any], out["method"] as? String == "turn/start",
                              let input = (out["params"] as? [String: Any])?["input"] as? [[String: Any]] else { return false }
                        return input.contains { $0["text"] as? String == AgentOutcome.declineNote }
                    }
                    if (launch?.mode ?? .build) == .build, launch?.conversation != true, !wentOn {
                        let next = turn + "-after-decline"
                        steps += [["out": ["method": "turn/start", "id": "branch-decline-turn",
                                           "params": ["threadId": thread, "input": [["type": "text", "text": AgentOutcome.declineNote]]]]],
                                  ["in": ["id": "branch-decline-turn", "result": ["turn": ["id": next]]]],
                                  ["in": ["method": "item/completed", "params": ["threadId": thread, "turnId": next,
                                          "item": ["id": "branch-message", "type": "agentMessage", "text": "거절한 단계 빼고 이어서 했어요."]]]],
                                  ["in": ["method": "turn/completed", "params": ["threadId": thread, "turn": ["id": next, "status": "completed"]]]]]
                    }
                } else {
                    steps += [["reply": true],
                              ["in": ["method": "item/completed", "params": ["threadId": thread, "turnId": turn,
                                      "item": ["id": "branch-message", "type": "agentMessage", "text": "거절한 동작은 실행하지 않았어요."]]]],
                              ["in": ["method": "turn/completed", "params": ["threadId": thread, "turn": ["id": turn, "status": "completed"]]]]]
                }
            }
        }

        let stepsFile = root.appendingPathComponent("steps.json"), log = root.appendingPathComponent("fake.log")
        try JSONSerialization.data(withJSONObject: steps).write(to: stepsFile)
        let script = root.appendingPathComponent("replay-app-server")
        try Data(Self.replayServer(steps: stepsFile, log: log, gate: root, faultSeed: faultSeed).utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

        enum Action {
            case decide(CodexApprovalDecision, digest: String?, expired: Bool), cancel(pause: Int, during: String?), branchDecline(digest: String)
            case timer(String, pause: Int, wire: Int)
            case steer(String, pause: Int, during: String?)
            case answer([String: String])
        }
        var actions: [Action] = []
        var seeds: [Int: [CodexApprovalRequest]] = [:]
        var decisions = 0
        func ruleRequest(before index: Int) throws -> CodexApprovalRequest {
            guard let asked = recorded[..<index].last(where: { $0.kind == .wireIn && $0.source == "codex" && $0.text?.contains("requestApproval") == true }),
                  let object = asked.text.flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) as? [String: Any],
                  let method = object["method"] as? String, let params = mapped(object["params"] ?? [:]) as? [String: Any] else {
                throw ReplayError.unsupported("line \(index + 1): the request the rule allowed is not in the wire lines")
            }
            return method.hasPrefix("item/fileChange")
                ? CodexApprovalRequest(kind: .fileChange, files: [])
                : try CodexApprovalParser.parse(method: method, params: params, project: project, fileItem: nil)
        }
        var cancels = 0
        var status: String?
        var shown: String?
        var declining = false
        if case .decline = branch?.change { declining = true }
        for (index, event) in recorded.enumerated() {
            let afterBranch = branch.map { wireBefore[index] >= $0.at } ?? false
            if afterBranch, declining {
                if !actions.contains(where: { if case .branchDecline = $0 { return true }; return false }) {
                    if event.kind == .approvalAwait, shown == nil { shown = event.digest }
                    guard let digest = shown else { continue }
                    actions.append(.branchDecline(digest: digest))
                }
                continue
            }
            switch event.kind {
            case .approvalAwait: shown = event.digest
            case .approvalCleared: shown = nil
            case .approvalClaim:
                shown = nil
                guard let decision = event.text.flatMap(CodexApprovalDecision.init(rawValue:)) else { throw ReplayError.unsupported("claim without a decision") }
                actions.append(.decide(decision, digest: event.digest, expired: false)); decisions += 1
            case .approvalAuto where event.basis == AutomaticBasis.rule.rawValue:
                seeds[decisions - 1, default: []].append(try ruleRequest(before: index))
            case .cancel where event.isUserCancel:
                if afterBranch { continue }
                actions.append(.cancel(pause: cancels, during: status)); cancels += 1
            case .timerFired where event.name == Self.approvalExpiry:
                if case .decide(let decision, let digest, _)? = actions.last { actions[actions.count - 1] = .decide(decision, digest: digest, expired: true) }
            case .timerFired:
                if afterBranch { continue }
                actions.append(.timer(event.name ?? "", pause: cancels, wire: wireBefore[index])); cancels += 1
            case .steerClaim:
                if afterBranch { continue }
                actions.append(.steer(event.text ?? "", pause: cancels, during: status)); cancels += 1
            case .inputAnswer:
                guard let answers = event.text.flatMap({ try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }) else {
                    throw ReplayError.unsupported("line \(index + 1): an answer line without its answers")
                }
                actions.append(.answer(answers))
            case .acceptPersisted, .status: status = event.status ?? status
            default: break
            }
        }

        if declining, !actions.contains(where: { if case .branchDecline = $0 { return true }; return false }) {
            guard let digest = shown else { throw ReplayError.unsupported("no approval is waiting after line \(branch!.at) to decline") }
            actions.append(.branchDecline(digest: digest))
        }

        let traces = root.appendingPathComponent("traces")
        TraceRecorder.shared.configure(directory: traces, enabled: true)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let clock = SessionClock(manual: true)
        defer { clock.stopAll() }
        let replayLaunch = launch.map { started -> CodexLaunch in
            var copy = started
            copy.cwd = sessionFolder.path
            let sent = recorded.lazy.filter { $0.kind == .wireOut && $0.source == "codex" && $0.name == "turn/start" }.compactMap { line -> String? in
                guard let object = line.text.flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) as? [String: Any],
                      let input = (object["params"] as? [String: Any])?["input"] as? [[String: Any]] else { return nil }
                return input.first { $0["type"] as? String == "text" }?["text"] as? String
            }.first
            copy.prompt = mapped(sent ?? prompt) as? String ?? prompt
            copy.images = started.images.map { mapped($0) as? String ?? $0 }
            return copy
        }
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: root.appendingPathComponent("store"),
                              sessionClock: clock, codexLaunchOverride: replayLaunch)
        func seed(_ key: Int) async throws {
            for request in seeds[key] ?? [] { try await host.seedApprovalRule(request, project: project.path) }
        }
        try await seed(-1)
        var decided = 0
        var request = TaskRequest(kind: .codex, prompt: mapped(prompt) as? String ?? prompt, target: "Codex",
                                  projectPath: launch?.conversation == true ? nil : project.path)
        if launch?.conversation == true {
            request.agentConversation = true
            request.codexPrompt = CodexPromptDraft(original: request.prompt, text: request.prompt)
        }
        let task = try await host.submit(request)
        func fakeLog() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
        var cancelling: [Task<TaskRecord, Error>] = []
        var steers: [Task<TaskRecord, Error>] = []
        for action in actions {
            switch action {
            case .branchDecline(let digest):
                let waiting = try await replayWait(store, task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
                guard let approval = waiting.pendingApproval, TraceRecorder.digest(approval, project: project.path) == digest else {
                    _ = try? await host.cancel(task.id)
                    throw ReplayError.approvalDiffers("the approval waiting at the branch point is not the recorded one")
                }
                _ = try await host.decideApproval(task.id, submission: .init(approval: approval, decision: .decline))
            case .decide(let decision, let digest, let expired):
                let waiting = try await replayWait(store, task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
                guard let approval = waiting.pendingApproval else { break }
                guard let digest, TraceRecorder.digest(approval, project: project.path) == digest else {
                    _ = try? await host.cancel(task.id)
                    throw ReplayError.approvalDiffers("\(approval.kind.rawValue) \(approval.command ?? approval.files.map(\.path).joined(separator: ", "))")
                }
                try await seed(decided); decided += 1
                let submission = CodexApprovalSubmission(approval: approval, decision: decision)
                if expired {
                    clock.shift(to: approval.expiresAt.addingTimeInterval(ApprovalDecide.claimGrace + 1))
                    _ = try? await host.decideApproval(task.id, submission: submission)
                    break
                }
                guard let faultSeed else { _ = try await host.decideApproval(task.id, submission: submission); break }
                let draw = TimingFaults.mix(faultSeed ^ 0x4455_5045 ^ UInt64(decided))
                if expiryEdge {
                    let offset = Double(Int64(draw % 80_001) - 40_000) / 1_000_000
                    clock.shift(to: approval.expiresAt.addingTimeInterval(ApprovalDecide.claimGrace + offset))
                    _ = try? await host.decideApproval(task.id, submission: submission)
                    break
                }
                switch draw % 3 {
                case 1:
                    async let first: TaskRecord? = try? host.decideApproval(task.id, submission: submission)
                    async let again: TaskRecord? = try? host.decideApproval(task.id, submission: submission)
                    _ = await (first, again)
                case 2:
                    async let mac: TaskRecord? = try? host.decideApproval(task.id, submission: submission)
                    async let phone: TaskRecord? = try? host.decideApproval(task.id, submission: .init(approval: approval, decision: decision))
                    _ = await (mac, phone)
                default:
                    _ = try await host.decideApproval(task.id, submission: submission)
                }
            case .cancel(let pause, let during):
                for _ in 0..<1000 where !fakeLog().contains("PAUSE \(pause)\n") {
                    if fakeLog().contains("FAIL") || fakeLog().contains("DONE") { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                if let during {
                    _ = try? await replayWait(store, task.id) { $0.status.rawValue == during || $0.status.isTerminal }
                }
                let cancel = Task { try await host.cancel(task.id) }
                cancelling.append(cancel)
                _ = try await replayWait(store, task.id) { $0.status == .cancelling || $0.status.isTerminal }
                try Data().write(to: root.appendingPathComponent("go-\(pause)"))
            case .steer(let text, let pause, let during):
                for _ in 0..<1000 where !fakeLog().contains("PAUSE \(pause)\n") {
                    if fakeLog().contains("FAIL") || fakeLog().contains("DONE") { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                if let during { _ = try? await replayWait(store, task.id) { $0.status.rawValue == during || $0.status.isTerminal } }
                let words = mapped(text) as? String ?? text
                let steering = Task { try await host.steer(task.id, text: words, requestID: UUID()) }
                _ = try await replayWait(store, task.id) { record in record.steerNotes?.contains { $0.text == words } == true || record.status.isTerminal }
                try Data().write(to: root.appendingPathComponent("go-\(pause)"))
                steers.append(steering)
            case .answer(let answers):
                let waiting = try await replayWait(store, task.id) { $0.pendingInput != nil || $0.status.isTerminal }
                guard let question = waiting.pendingInput else { break }
                _ = try await host.answer(task.id, submission: .init(inputID: question.id, answers: answers.mapValues { mapped($0) as? String ?? $0 }))
            case .timer(let name, let pause, let wire):
                var ready = false
                for _ in 0..<1000 {
                    let log = fakeLog()
                    if log.contains("FAIL") || log.contains("DONE") { break }
                    if log.contains("PAUSE \(pause)\n"), clock.armedNames().contains(name) {
                        TraceRecorder.shared.flush()
                        let seen = (try? TraceRecorder.read(TraceRecorder.shared.file(for: task.id)).events.filter(\.isReplayStep).count) ?? 0
                        if seen >= wire { ready = true; break }
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard ready else {
                    let seen = (try? TraceRecorder.read(TraceRecorder.shared.file(for: task.id)).events.filter(\.isReplayStep).count) ?? 0
                    _ = try? await host.cancel(task.id)
                    throw ReplayError.stuck("timer \(name) was never armed at the recorded point (armed: \(clock.armedNames().sorted()), "
                                            + "wire lines \(seen) of \(wire), fake: \(fakeLog().split(separator: "\n").last ?? ""))")
                }
                try Data().write(to: root.appendingPathComponent("go-\(pause)"))
                clock.fire(name)
            }
        }
        for cancel in cancelling { _ = try await cancel.value }
        for steer in steers { _ = try? await steer.value }
        _ = try await replayWait(store, task.id) { $0.status.isTerminal }
        TraceRecorder.shared.flush()
        let replayed = try TraceRecorder.read(TraceRecorder.shared.file(for: task.id)).events
        TraceRecorder.shared.configure(directory: nil, enabled: nil)
        let fake = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return TraceReplay(recorded: Self.replayLanes(recorded), replayed: Self.replayLanes(replayed),
                           violations: TraceCheck.check(replayed), fake: fake, skippedPartials: partials, replayedEvents: replayed)
    }

    public static func replayLanes(_ events: [TraceEvent]) -> [String: [String]] {
        var lanes: [String: [String]] = [:]
        let folder = events.first { $0.kind == .acceptPersisted }?.project ?? events.first { $0.kind == .launch }?.project
        for event in events {
            switch event.kind {
            case .acceptPersisted, .status:
                guard var status = event.status else { break }
                if event.kind == .status, let result = event.digest { status += " result \(result)" }
                if lanes["status"]?.last != status { lanes["status", default: []].append(status) }
            case .approvalAwait, .approvalAuto, .approvalClaim:
                lanes["approval", default: []].append("\(event.kind.rawValue) \(event.digest ?? "-") \(event.text ?? "")")
            case .approvalDispatch, .approvalSent:
                lanes["approval", default: []].append("\(event.kind.rawValue) \(event.text ?? "")")
            case .approvalCleared:
                lanes["approval", default: []].append(event.kind.rawValue)
            case .cancel where event.isUserCancel:
                lanes["approval", default: []].append(event.kind.rawValue)
            case .timerFired:
                lanes["timer", default: []].append(event.name ?? "?")
            case .steerClaim, .inputAnswer:
                lanes["user", default: []].append("\(event.kind.rawValue) \(TraceRecorder.contentDigest(event.text ?? "", project: folder))")
            case .launch:
                lanes["launch", default: []].append(event.text.flatMap(CodexLaunch.init(traceText:))?.summary ?? "unreadable")
            case .agentStep, .toolCall:
                lanes["step", default: []].append("\(event.name ?? "?") \(event.text?.split(separator: " ").first ?? "")")
            default: break
            }
        }
        return lanes
    }

    private static func replayWait(_ store: TaskStore, _ id: UUID, until done: (TaskRecord) -> Bool) async throws -> TaskRecord {
        for _ in 0..<1000 {
            if let record = await store.get(id), done(record) { return record }
            try await Task.sleep(for: .milliseconds(20))
        }
        let latest = await store.get(id)
        throw ReplayError.stuck("status \(latest?.status.rawValue ?? "missing") \(latest?.error ?? "")")
    }

    public static func replayServer(steps: URL, log: URL, gate: URL, faultSeed: UInt64? = nil) -> String {
        """
        #!/usr/bin/python3
        import json,sys,os,time,random,signal
        rng=\(faultSeed.map { "random.Random(\($0))" } ?? "None")
        steps=json.load(open(\(Self.pythonString(steps.path))))
        log=open(\(Self.pythonString(log.path)),'a')
        ids={}
        at=[0]; sending=[-1]
        def note(msg): log.write(msg[:600]+'\\n'); log.flush()
        def fail(msg):
            note('FAIL '+msg); print(msg[:600],file=sys.stderr,flush=True); sys.exit(3)
        def closed_by_darvis():
            note('DONE %d steps, Darvis ended the session as recorded'%len(steps)); os._exit(0)
        def released(i): return 'pause' in steps[i] and os.path.exists(os.path.join(\(Self.pythonString(gate.path)),'go-%d'%steps[i]['pause']))
        def stopped(*_):
            # Darvis stops the group after closing the input: fine where the recording's output ended (a line being
            # written as the stop came counts as written: Darvis may end on it before this loop moves on; pauses
            # already let go count as passed: the replay fires a timer just after letting its pause go), or once
            # every recorded step was used (a recording copied before its end line).
            i=at[0]
            if i<len(steps) and 'in' in steps[i] and sending[0]==i: i+=1
            while i<len(steps) and released(i): i+=1
            if i>=len(steps) or 'eof' in steps[i]: closed_by_darvis()
            note('FAIL step %d: Darvis stopped the app-server here'%at[0]); os._exit(3)
        signal.signal(signal.SIGTERM,stopped)
        for n,step in enumerate(steps):
            at[0]=n
            if 'pause' in step:
                note('PAUSE %d'%step['pause']); go=os.path.join(\(Self.pythonString(gate.path)),'go-%d'%step['pause'])
                for _ in range(1000):
                    if os.path.exists(go): break
                    time.sleep(0.02)
                else: fail('step %d: the recorded cancel never came'%n)
                continue
            if 'eof' in step:
                if step['eof']=='self':
                    for line in sys.stdin: fail('step %d: Darvis ended the session in the recording, here it sent %s'%(n,line.strip()))
                    closed_by_darvis()
                note('DONE %d steps, output closed as recorded'%len(steps)); sys.stdout.close(); sys.exit(0)
            if 'in' in step:
                v=step['in']
                if 'method' not in v and v.get('id') in ids: v=dict(v,id=ids[v['id']])
                if rng and rng.random()<0.5: time.sleep(rng.random()*0.025)
                sending[0]=n; print(json.dumps(v),flush=True); at[0]=n+1; continue
            if 'reply' in step:
                line=sys.stdin.readline()
                if not line: fail('step %d: Darvis closed the pipe before its reply'%n)
                got=json.loads(line)
                if 'method' in got: fail('step %d: expected a reply, Darvis sent %s'%(n,line.strip()))
                note('OUT %d reply %s'%(n,json.dumps(got.get('result')))); at[0]=n+1; continue
            want=step['out']; line=sys.stdin.readline()
            if not line: fail('step %d: Darvis closed the pipe before sending %s'%(n,want.get('method','a reply')))
            got=json.loads(line)
            if got.get('method')!=want.get('method'):
                fail('step %d: expected %s, Darvis sent %s'%(n,want.get('method','a reply'),line.strip()))
            if 'method' in want:
                if got.get('params')!=want.get('params'):
                    fail('step %d: %s params differ: expected %s, Darvis sent %s'%(n,want['method'],json.dumps(want.get('params')),json.dumps(got.get('params'))))
                if ('id' in want)!=('id' in got): fail('step %d: %s request/notification differs'%(n,want['method']))
                if 'id' in want: ids[want['id']]=got['id']
            elif got!=want:
                fail('step %d: reply differs: expected %s, Darvis sent %s'%(n,json.dumps(want),line.strip()))
            note('OUT %d'%n); at[0]=n+1
        note('DONE %d steps'%len(steps))
        for line in sys.stdin:
            fail('after the recording ended, Darvis sent '+line.strip())
        """
    }

    private static func pythonString(_ text: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [text], options: .withoutEscapingSlashes)
        return String(decoding: data.dropFirst().dropLast(), as: UTF8.self)
    }

    public static func branchTrace(_ recorded: [TraceEvent], at: Int, change: ReplayBranch.Change, writingTo target: URL) async throws -> TraceReplay {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-branch-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root); TraceRecorder.shared.configure(directory: nil, enabled: nil) }
        let run = try await replayTrace(recorded, in: root, branch: .init(at: at, change: change))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = Data()
        for event in run.replayedEvents { data.append(try encoder.encode(event)); data.append(0x0a) }
        try data.write(to: target, options: .atomic)
        return run
    }

    public static func wireSummary(_ event: TraceEvent) -> String {
        let text = event.text ?? ""
        if text == "[eof]" { return "(app-server closed its output)" }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return String(text.prefix(80)) }
        if let method = object["method"] as? String { return method + (object["id"].map { " #\($0)" } ?? "") }
        if let type = object["type"] as? String { return type + ((object["subtype"] as? String).map { " (\($0))" } ?? "") }
        let result = object["result"].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) }
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        return "reply #\(object["id"].map { "\($0)" } ?? "?") " + String(result.prefix(60))
    }

    public static func stepLines(_ file: URL) throws -> [[String: Any]] {
        try Data(contentsOf: file).split(separator: 0x0a).filter { !$0.isEmpty }.enumerated().map { index, line in
            guard let step = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  step.keys.count == 1, let key = step.keys.first, ["in", "out", "reply", "eof"].contains(key) else {
                throw ReplayError.unsupported("\(file.lastPathComponent) line \(index + 1): expected one of in/out/reply/eof")
            }
            return step
        }
    }

    public static func fuzz(_ recorded: [TraceEvent], seeds: [UInt64]) async throws -> [(seed: UInt64, problems: [String])] {
        var failures: [(seed: UInt64, problems: [String])] = []
        for seed in seeds {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-trace-fuzz-\(UUID())", isDirectory: true)
            TimingFaults.shared.configure(seed: seed)
            do {
                let run = try await replayTrace(recorded, in: root, faultSeed: seed)
                let problems = run.differences + run.violations.map(\.description)
                    + (run.fake.contains("FAIL") || !run.fake.contains("DONE") ? ["fake: \(run.fake.split(separator: "\n").last ?? "")"] : [])
                if !problems.isEmpty { failures.append((seed, problems)) }
            } catch ReplayError.unsupported(let why) {
                TimingFaults.shared.configure(seed: nil)
                try? FileManager.default.removeItem(at: root)
                throw ReplayError.unsupported(why)
            } catch { failures.append((seed, ["\(error)"])) }
            TimingFaults.shared.configure(seed: nil)
            try? FileManager.default.removeItem(at: root)
        }
        return failures
    }
}

extension TraceTools {
    static let approvalExpiry = "approval-expiry"
}

extension TraceEvent {
    public var isWireLine: Bool { kind == .wireIn || kind == .wireOut }
    public var isUserCancel: Bool { kind == .cancel && source != "codex" }
    public var isReplayStep: Bool { isWireLine && source == "codex" && !(text ?? "").hasPrefix("[partial ") }
}
