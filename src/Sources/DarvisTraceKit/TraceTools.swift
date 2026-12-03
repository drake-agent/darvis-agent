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
                let old = recorded[lane] ?? [], new = replayed[lane] ?? []
                guard old != new else { return nil }
                let at = Array(zip(old, new)).firstIndex { $0 != $1 } ?? min(old.count, new.count)
                return "\(lane) differs at step \(at + 1): recorded \(old.dropFirst(at).first ?? "(end)"), replay \(new.dropFirst(at).first ?? "(end)")"
            }
        }
        public static let lanes = ["status", "approval", "step"]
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
                            branch: ReplayBranch? = nil) async throws -> TraceReplay {
        guard let start = recorded.first(where: { $0.kind == .acceptPersisted }) else { throw ReplayError.unsupported("no accept line") }
        guard start.name == TaskKind.codex.rawValue else { throw ReplayError.unsupported("task kind \(start.name ?? "?"); only codex tasks replay") }
        guard let prompt = start.text, let original = start.project else { throw ReplayError.unsupported("accept line without prompt or project") }
        if let cut = recorded.firstIndex(where: { $0.kind == .truncated }) { throw ReplayError.unsupported("line \(cut + 1): wire lines were dropped") }
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

        func mapped(_ value: Any) -> Any {
            switch value {
            case let text as String:
                return TraceRecorder.pathForms(original).reduce(text) { $0.replacingOccurrences(of: $1, with: project.path) }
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
            if event.kind == .cancel { steps.append(["pause": pauses]); pauses += 1; continue }
            guard event.isWireLine, event.source == "codex" else { continue }
            let text = event.text ?? ""
            if text.hasPrefix("[partial ") { partials += 1; continue }
            wire += 1
            if text == "[eof]" { steps.append(["eof": true]); continue }
            guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else {
                throw ReplayError.unsupported("line \(index + 1) is not a whole JSON line (clipped or cut)")
            }
            steps.append([event.kind == .wireOut ? "out" : "in": mapped(object)])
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
                steps += [["reply": true],
                          ["in": ["method": "item/completed", "params": ["threadId": thread, "turnId": turn,
                                  "item": ["id": "branch-message", "type": "agentMessage", "text": "거절한 동작은 실행하지 않았어요."]]]],
                          ["in": ["method": "turn/completed", "params": ["threadId": thread, "turn": ["id": turn, "status": "completed"]]]]]
            }
        }

        let stepsFile = root.appendingPathComponent("steps.json"), log = root.appendingPathComponent("fake.log")
        try JSONSerialization.data(withJSONObject: steps).write(to: stepsFile)
        let script = root.appendingPathComponent("replay-app-server")
        try Data(Self.replayServer(steps: stepsFile, log: log, gate: root, faultSeed: faultSeed).utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

        enum Action { case decide(CodexApprovalDecision, digest: String?), cancel(pause: Int, during: String?), branchDecline(digest: String) }
        var actions: [Action] = []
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
                actions.append(.decide(decision, digest: event.digest))
            case .cancel:
                if afterBranch { continue }
                actions.append(.cancel(pause: cancels, during: status)); cancels += 1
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
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: root.appendingPathComponent("store"))
        let task = try await host.submit(.init(kind: .codex, prompt: mapped(prompt) as? String ?? prompt, target: "Codex", projectPath: project.path))
        func fakeLog() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
        for action in actions {
            switch action {
            case .branchDecline(let digest):
                let waiting = try await replayWait(store, task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
                guard let approval = waiting.pendingApproval, TraceRecorder.digest(approval, project: project.path) == digest else {
                    _ = try? await host.cancel(task.id)
                    throw ReplayError.approvalDiffers("the approval waiting at the branch point is not the recorded one")
                }
                _ = try await host.decideApproval(task.id, submission: .init(approval: approval, decision: .decline))
            case .decide(let decision, let digest):
                let waiting = try await replayWait(store, task.id) { $0.pendingApproval != nil || $0.status.isTerminal }
                guard let approval = waiting.pendingApproval else { break }
                guard let digest, TraceRecorder.digest(approval, project: project.path) == digest else {
                    _ = try? await host.cancel(task.id)
                    throw ReplayError.approvalDiffers("\(approval.kind.rawValue) \(approval.command ?? approval.files.map(\.path).joined(separator: ", "))")
                }
                _ = try await host.decideApproval(task.id, submission: .init(approval: approval, decision: decision))
            case .cancel(let pause, let during):
                for _ in 0..<1000 where !fakeLog().contains("PAUSE \(pause)\n") {
                    if fakeLog().contains("FAIL") || fakeLog().contains("DONE") { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                if let during {
                    _ = try? await replayWait(store, task.id) { $0.status.rawValue == during || $0.status.isTerminal }
                }
                let cancelling = Task { try await host.cancel(task.id) }
                _ = try await replayWait(store, task.id) { $0.status == .cancelling || $0.status.isTerminal }
                try Data().write(to: root.appendingPathComponent("go-\(pause)"))
                _ = try await cancelling.value
            }
        }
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
            case .approvalCleared, .cancel:
                lanes["approval", default: []].append(event.kind.rawValue)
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
        import json,sys,os,time,random
        rng=\(faultSeed.map { "random.Random(\($0))" } ?? "None")
        steps=json.load(open(\(Self.pythonString(steps.path))))
        log=open(\(Self.pythonString(log.path)),'a')
        ids={}
        def note(msg): log.write(msg[:600]+'\\n'); log.flush()
        def fail(msg):
            note('FAIL '+msg); print(msg[:600],file=sys.stderr,flush=True); sys.exit(3)
        for n,step in enumerate(steps):
            if 'pause' in step:
                note('PAUSE %d'%step['pause']); go=os.path.join(\(Self.pythonString(gate.path)),'go-%d'%step['pause'])
                for _ in range(1000):
                    if os.path.exists(go): break
                    time.sleep(0.02)
                else: fail('step %d: the recorded cancel never came'%n)
                continue
            if 'eof' in step:
                note('DONE %d steps, output closed as recorded'%len(steps)); sys.stdout.close(); sys.exit(0)
            if 'in' in step:
                v=step['in']
                if 'method' not in v and v.get('id') in ids: v=dict(v,id=ids[v['id']])
                if rng and rng.random()<0.5: time.sleep(rng.random()*0.025)
                print(json.dumps(v),flush=True); continue
            if 'reply' in step:
                line=sys.stdin.readline()
                if not line: fail('step %d: Darvis closed the pipe before its reply'%n)
                got=json.loads(line)
                if 'method' in got: fail('step %d: expected a reply, Darvis sent %s'%(n,line.strip()))
                note('OUT %d reply %s'%(n,json.dumps(got.get('result')))); continue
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
            note('OUT %d'%n)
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

extension TraceEvent {
    public var isWireLine: Bool { kind == .wireIn || kind == .wireOut }
    public var isReplayStep: Bool { isWireLine && source == "codex" && !(text ?? "").hasPrefix("[partial ") }
}
