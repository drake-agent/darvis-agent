import Foundation
import Darwin
import DarvisCore
import DarvisHost
import DarvisUI

private actor DrainReply {
    private var continuation: CheckedContinuation<String, Never>?
    var started: Bool { continuation != nil }
    func run() async -> String { await withCheckedContinuation { continuation = $0 } }
    func finish() { continuation?.resume(returning: "저장할 마지막 합성 결과"); continuation = nil }
}

extension SelfTest {
    @MainActor static func drainBoth(_ host: HostClient, _ jobs: CallJobRegistry,
                                     timeout: Duration = .seconds(30)) async throws -> TaskMigrationArchive {
        try await jobs.withMigrationDrain { swarm in
            try await host.withMigrationDrain(timeout: timeout, ready: { await jobs.migrationIdle }) { tasks in
                try await freezeBoth(tasks: tasks, swarm: swarm)
            }
        }
    }

    @MainActor static func migrationDrainCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-drain-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let swarm = try SwarmStore(directory: root)
        let jobs = CallJobRegistry()
        try jobs.attach(swarm)
        let reply = DrainReply()
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [],
                              conversation: .init(responder: { _, _, _, _ in await reply.run() }), approvalDirectory: root)
        let job = jobs.add(text: "합성 자료를 비교해 줘", destination: .research)
        do {
            _ = try await drainBoth(host, jobs)
            throw CheckError.failed("unbound call admitted to drain")
        } catch MigrationPreparationFailure.busy { print("PASS: a call still being dispatched refuses drain without changing admission") }
        let request = TaskRequest(kind: .conversation, prompt: "두 합성 항목의 차이를 자세히 설명해 줘", target: "Darvis")
        let record = try await host.submit(request)
        jobs.bind(id: job.id, taskID: record.id, requestID: record.requestID)
        try await drainWait { await reply.started }
        let drain = Task { try await drainBoth(host, jobs, timeout: .seconds(5)) }
        try await drainWait { await host.migrationDraining }
        let rpc = try await HostRPC.handle(JSONEncoder().encode(HostCall.submit(request)), client: host)
        guard case .failure = try JSONDecoder().decode(HostReply.self, from: rpc) else { throw CheckError.failed("phone replay admitted") }
        try require(try await host.listTasks().count == 1, "phone RPC rejects new/replayed admission while task reads remain available")
        do { _ = try await host.followUp(record.id, text: "추가 지시", requestID: UUID()); throw CheckError.failed("follow-up admitted") }
        catch is CheckError { throw CheckError.failed("follow-up admitted") }
        catch { print("PASS: direct Mac follow-up refused during drain") }
        let count = jobs.jobs.count
        let refused = jobs.add(text: "새 통화 작업", destination: .research)
        try require(refused.state == .failed && jobs.jobs.count == count && jobs.persistenceError == nil,
                    "call admission is rejected without persisting a failed job or poisoning its registry")
        try require(jobs.reopen(job.id) == nil && !jobs.prepareLiveSteer(id: job.id, openingID: job.openingID),
                    "call reopen and live steering are closed during drain")
        await reply.finish()
        try await drainWait { await store.get(record.id)?.status == .completed }
        let completed = await store.get(record.id)!
        try require(jobs.apply(completed), "last host response is persisted into the call job during drain")
        try require(jobs.markDelivered(job.id), "an answer heard during the drain saves its delivery mark")
        let snapshot = try await drain.value
        try require(snapshot.records.count == 1 && snapshot.records.first?.result == completed.result,
                    "the drain snapshots the final response, not an earlier running one")
        let open = await host.migrationDraining
        try require(!open && !jobs.migrationDraining, "both admission gates reopen after preparation")
        try require(try await drainBoth(host, jobs).sourceData == snapshot.sourceData,
                    "a second drain freezes the owners and sees the same snapshot")

        let pending = try await host.submit(.init(kind: .conversation, prompt: "다른 합성 항목도 비교해 줘", target: "Darvis"))
        try await drainWait { await reply.started }
        do {
            _ = try await host.withMigrationDrain(timeout: .milliseconds(100)) { _ in true }
            throw CheckError.failed("drain ignored unfinished runtime")
        } catch MigrationPreparationFailure.busy { print("PASS: timeout returns control without cancelling existing execution") }
        let timedOut = await host.migrationDraining
        let pendingStatus = await store.get(pending.id)?.status
        try require(!timedOut && pendingStatus == .running, "timeout keeps running record and reopens admission")
        let cancelledDrain = Task { try await host.withMigrationDrain { _ in true } }
        try await drainWait { await host.migrationDraining }
        cancelledDrain.cancel()
        do { _ = try await cancelledDrain.value; throw CheckError.failed("cancelled drain succeeded") }
        catch is CancellationError { print("PASS: cancelling preparation releases admission without cancelling the worker") }
        let waitForCancellation = Task { try await host.withMigrationDrain(timeout: .seconds(5)) { _ in true } }
        try await drainWait { await host.migrationDraining }
        let cancellation = Task { try await host.cancel(pending.id) }
        try await drainWait { await store.get(pending.id)?.status == .cancelling }
        try require(await store.get(pending.id)?.status == .cancelling, "user cancellation remains pending while the executor is alive")
        await reply.finish()
        _ = try await cancellation.value
        try require(try await waitForCancellation.value, "drain waits for cancelled execution and its final store update")
        let after = try await host.submit(.init(kind: .calculate, prompt: "2+3 계산해 줘", target: "Darvis 계산"))
        try await drainWait { await store.get(after.id)?.status.isTerminal == true }
        try require(await store.get(after.id)?.status == .completed, "new work executes after drain is released")
        try await migrationProcessDrainCheck(root: root.appendingPathComponent("process"))
        try await approvalRaceCheck(duringDrain: true)
        var failures: [String] = []
        let repros: [(String, () async throws -> Void)] = [
            ("R4", { try await migrationSteerAfterHandoverCheck(root: root.appendingPathComponent("steer-after")) }),
            ("R5", { try await migrationCallResultCheck(root: root.appendingPathComponent("call-result")) }),
            ("R4-cleanup", { try await deliveryMarkCleanupCheck(root: root.appendingPathComponent("mark-cleanup")) })]
        for (name, check) in repros {
            do { try await check(); print("PASS: \(name)") } catch { print("FAIL: \(name) \(error)"); failures.append(name) }
        }
        guard failures.isEmpty else { throw CheckError.failed("migration drain repro checks failed: \(failures.joined(separator: ", "))") }
        print("MIGRATION_DRAIN_OK")
    }

    static func drainWait(_ predicate: () async throws -> Bool) async throws {
        for _ in 0..<500 {
            if try await predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CheckError.failed("drain fixture timeout")
    }

    static func migrationSteerAfterHandoverCheck(root: URL) async throws {
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("steer-after-fixture")
        try Data(steerAfterFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: root)
        let task = try await host.submit(.init(kind: .codex, prompt: "HOLD-UNTIL-RELEASE", projectPath: project.path))
        try await drainWait { await store.get(task.id).map { $0.status == .running && $0.turnID != nil } == true }
        let noteID = UUID(), text = "끝나면 테스트도 돌려 줘"
        _ = try await host.steerAfterDone(task.id, text: text, requestID: noteID)
        let first = Task {
            try await host.withMigrationDrain(timeout: .seconds(5)) { tasks -> Bool in
                let saved = await tasks.get(task.id)?.steerNotes?.first { $0.id == noteID }
                guard let child = saved?.followUpTaskID, saved?.sentAt != nil, saved?.failure == nil else { return false }
                return await tasks.get(child)?.status.isTerminal == true
            }
        }
        try await drainWait { await host.migrationDraining }
        try Data().write(to: project.appendingPathComponent("release"))
        do {
            _ = try await host.withMigrationDrain(timeout: .milliseconds(100)) { _ in true }
            throw CheckError.failed("R4 a second drain started during the first")
        } catch MigrationPreparationFailure.frozen {}
        let snapshotHeldHandover = (try? await first.value) == true
        let after = (try? await host.withMigrationDrain(timeout: .seconds(5)) { _ in true }) == true
        try? await drainWait { await store.get(task.id)?.steerNotes?.first { $0.id == noteID }.map { !$0.isWaiting } == true }
        let note = await store.get(task.id)?.steerNotes?.first { $0.id == noteID }
        let children = await store.all().filter { $0.parentTaskID == task.id }
        let thread = await store.get(task.id)?.threadID
        try require(children.count == 1 && children[0].requestID == noteID && children[0].prompt == text
                    && children[0].threadID == thread,
                    "R4 exactly one follow-up on the same thread (\(children.count) follow-ups)")
        try require(note?.failure == nil && note?.sentAt != nil, "R4 the accepted note is sent, not failed (\(note?.failure ?? (note?.sentAt == nil ? "not sent" : "sent")))")
        try await drainWait { await store.get(children[0].id)?.status.isTerminal == true }
        let faults = try await host.listTasks().filter { $0.status == .unknown }
        try require(faults.isEmpty, "R4 no persistence fault (\(faults.compactMap(\.error)))")
        try require(snapshotHeldHandover, "R4 the first drain waits for the hand-over: its snapshot holds the sent note and the finished follow-up")
        try require(after, "R4 a drain after the hand-over succeeds")
    }

    @MainActor static func migrationCallResultCheck(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = DarvisViewModel(speech: DrainSpeechInput(), speechOutput: DrainSpeechOutput())
        try model.callJobs.attach(try SwarmStore(directory: root))
        let tasks = try TaskStore(directory: root)
        let host = HostClient(store: tasks, codexExecutable: nil, allowedProjects: [],
                              conversation: .init(responder: { _, _, _, _ in "합성 결과" }), approvalDirectory: root)
        func finishedUnapplied(_ text: String) async throws -> (job: CallJob, record: TaskRecord) {
            let job = model.callJobs.add(text: text, destination: .research)
            let record = try await host.submit(.init(kind: .conversation, prompt: text, target: "Darvis"))
            model.callJobs.bind(id: job.id, taskID: record.id, requestID: record.requestID)
            try await drainWait { await tasks.get(record.id)?.status == .completed }
            guard let done = await tasks.get(record.id) else { throw CheckError.failed("R5 fixture: no host record") }
            return (job, done)
        }
        func finished(_ text: String) async throws -> CallJob {
            let job = model.callJobs.add(text: text, destination: .research)
            let record = try await host.submit(.init(kind: .conversation, prompt: text, target: "Darvis"))
            model.callJobs.bind(id: job.id, taskID: record.id, requestID: record.requestID)
            try await drainWait { await tasks.get(record.id)?.status == .completed }
            if let done = await tasks.get(record.id) { _ = model.callJobs.apply(done) }
            return model.callJobs.job(job.id) ?? job
        }
        let job = try await finished("합성 자료를 요약해 줘")
        try require(job.state == .done && CallJobWrap.pending(model.callJobs.jobs).map(\.id) == [job.id],
                    "R5 fixture: a finished call job not heard yet")
        model.beginCall()
        var shown = false, quitPending: [String] = []
        do {
            _ = try await model.callJobs.withMigrationDrain { held in
                try await held.withMigrationArchive { _ in
                    model.endCall()
                    shown = model.callNotice != nil
                    quitPending = try simulatedQuitPending(root)
                    return true
                }
            }
        } catch MigrationPreparationFailure.busy {
            model.endCall()
            shown = model.callNotice != nil
            quitPending = try simulatedQuitPending(root)
        }
        try require(!(shown && quitPending.contains(job.id)), "R5 no result is shown before its delivery mark is saved")
        try require(model.callJobs.persistenceError == nil, "R5 no persistence error after thaw (\(model.callJobs.persistenceError ?? ""))")
        if !shown { model.beginCall(); model.endCall() }
        try require(model.callNotice != nil && model.callJobs.job(job.id)?.resultDelivered == true
                    && !(try simulatedQuitPending(root)).contains(job.id), "R5 the answer is shown once its mark is saved")
        var handed: [String] = []
        model.callResultToRealtime = { job, _ in handed.append(job.id); return true }
        let late = try await finishedUnapplied("세 번째 합성 자료를 요약해 줘")
        _ = model.callJobs.apply(late.record)
        try require(CallJobWrap.pending(model.callJobs.jobs).map(\.id) == [late.job.id], "R5 fixture: a finished answer the call has not had")
        var handedUnsaved = false
        _ = try? await model.callJobs.withMigrationDrain { held in
            try await held.withMigrationArchive { _ in
                model.tasks.append(late.record)
                handedUnsaved = try handed.contains(late.job.id) && simulatedQuitPending(root).contains(late.job.id)
                return true
            }
        }
        model.callResultToRealtime = nil
        try require(!handedUnsaved && model.callJobs.persistenceError == nil,
                    "R5 no result goes to a live call before its delivery mark is saved (handed \(handed))")
        model.beginCall()
        model.endCall()
        try require(CallJobWrap.pending(model.callJobs.jobs).isEmpty && (try simulatedQuitPending(root)).isEmpty,
                    "R5 after thaw the hang-up wraps it up and saves its mark")

        let second = try await finished("다른 합성 자료도 요약해 줘")
        do {
            _ = try await drainBoth(host, model.callJobs, timeout: .milliseconds(300))
            throw CheckError.failed("R5 drain snapshotted an answer nobody heard")
        } catch MigrationPreparationFailure.busy {}
        try require(CallJobWrap.pending(model.callJobs.jobs).map(\.id) == [second.id] && model.callJobs.persistenceError == nil
                    && !model.callJobs.migrationDraining, "R5 a drain that times out changes nothing")
        let drain = Task { try await drainBoth(host, model.callJobs, timeout: .seconds(5)) }
        try await drainWait { model.callJobs.migrationDraining }
        model.beginCall()
        model.endCall()
        _ = try await drain.value
        try require(model.callJobs.persistenceError == nil && model.callJobs.job(second.id)?.resultDelivered == true
                    && (try simulatedQuitPending(root)).isEmpty, "R5 a hang-up during the drain saves the mark, then the drain ends")
    }

    @MainActor static func deliveryMarkCleanupCheck(root: URL) async throws {
        struct CleanupFault: Error {}
        func fixture(_ name: String, texts: [String]) async throws -> (DarvisViewModel, SwarmStore, URL, [(CallJob, TaskRecord)]) {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let model = DarvisViewModel(speech: DrainSpeechInput(), speechOutput: DrainSpeechOutput())
            let swarm = try SwarmStore(directory: dir)
            try model.callJobs.attach(swarm)
            let tasks = try TaskStore(directory: dir)
            let host = HostClient(store: tasks, codexExecutable: nil, allowedProjects: [],
                                  conversation: .init(responder: { _, _, _, _ in "합성 결과" }), approvalDirectory: dir)
            var made: [(CallJob, TaskRecord)] = []
            for text in texts {
                let job = model.callJobs.add(text: text, destination: .research)
                let record = try await host.submit(.init(kind: .conversation, prompt: text, target: "Darvis"))
                model.callJobs.bind(id: job.id, taskID: record.id, requestID: record.requestID)
                try await drainWait { await tasks.get(record.id)?.status == .completed }
                guard let done = await tasks.get(record.id) else { throw CheckError.failed("R4-cleanup fixture: no host record") }
                _ = model.callJobs.apply(done)
                made.append((model.callJobs.job(job.id) ?? job, done))
            }
            try require(CallJobWrap.pending(model.callJobs.jobs).count == texts.count && model.callJobs.persistenceError == nil
                        && Set(try simulatedQuitPending(dir)) == Set(made.map { $0.0.id }),
                        "R4-cleanup fixture: finished answers saved, not heard yet")
            return (model, swarm, dir, made)
        }
        func failCleanup(_ swarm: SwarmStore, fired: @escaping () -> Void) {
            swarm.beforeWrite = { point in
                guard point == .cleanup else { return }
                fired()
                throw CleanupFault()
            }
        }

        let (drainModel, drainStore, drainRoot, drainJobs) = try await fixture("drain", texts: ["합성 자료를 요약해 줘"])
        let (drainJob, drainRecord) = drainJobs[0]
        var drainFired = false
        failCleanup(drainStore) { drainFired = true }
        var handed: [String] = []
        drainModel.callResultToRealtime = { job, _ in handed.append(job.id); return true }
        _ = try await drainModel.callJobs.withMigrationDrain { _ in
            drainModel.tasks.append(drainRecord)
            return true
        }
        drainModel.callResultToRealtime = nil
        try require(drainFired, "R4-cleanup (a) the cleanup hook fired on the delivery-mark write")
        try require(!(try simulatedQuitPending(drainRoot)).contains(drainJob.id), "R4-cleanup (a) the reopened store has the mark saved")
        try require(handed.contains(drainJob.id), "R4-cleanup (a) a saved mark hands the answer to the live call (handed \(handed))")

        let (callModel, callStore, callRoot, callJobs) = try await fixture("hangup", texts: ["첫 합성 자료를 요약해 줘", "둘째 합성 자료를 요약해 줘"])
        let order = CallJobWrap.pending(callModel.callJobs.jobs)
        let first = order[0], second = order[1]
        let line = CallJobWrap.lines(from: [first])[0]
        let answer = callJobs.first { $0.0.id == first.id }?.1.result
        var callFired = false
        failCleanup(callStore) { callFired = true }
        callModel.beginCall()
        callModel.endCall()
        let pendingAfter = try simulatedQuitPending(callRoot)
        try require(callFired, "R4-cleanup (b) the cleanup hook fired on the delivery-mark write")
        try require(!pendingAfter.contains(first.id), "R4-cleanup (b) the reopened store has the first mark saved")
        try require(pendingAfter.contains(second.id) && callModel.callJobs.job(second.id)?.resultDelivered == false,
                    "R4-cleanup (b) an answer whose mark was not saved stays pending")
        try require(callModel.callNotice?.contains(line) == true,
                    "R4-cleanup (b) the call notice carries the saved answer (notice \(callModel.callNotice ?? "none"))")
        try require(callModel.tasks.contains { $0.title == "\(first.id)번" && $0.result == answer },
                    "R4-cleanup (b) the saved answer has its chat row")
    }

    @MainActor static func simulatedQuitPending(_ root: URL) throws -> [String] {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-drain-quit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: copy) }
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appendingPathComponent("swarm-v2"), to: copy.appendingPathComponent("swarm-v2"))
        let reopened = try SwarmStore(directory: copy)
        defer { reopened.release() }
        return CallJobWrap.pending(try reopened.recover()).map(\.id)
    }

    static func migrationProcessDrainCheck(root: URL) async throws {
        let store = try TaskStore(directory: root)
        let script = root.appendingPathComponent("synthetic-agent")
        let code = #"""
#!/usr/bin/env python3
import json,sys,os,time
def emit(v): print(json.dumps(v),flush=True)
args=sys.argv[1:]; session=args[args.index('--session-id')+1]
init=json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':init['request_id']}})
sys.stdin.readline()
emit({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'tools':['WebSearch','WebFetch'],'mcp_servers':[],'permissionMode':'default'})
emit({'type':'result','subtype':'success','session_id':session,'is_error':False,'result':'synthetic final process result'})
with open(os.path.join(os.path.dirname(__file__),'pid'),'w') as f: f.write(str(os.getpid()))
time.sleep(0.4)
"""#
        try Data(code.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], claudeExecutable: script, approvalDirectory: root)
        var request = TaskRequest(kind: .claude, prompt: "고마워", target: "Claude Code")
        request.agentConversation = true
        request.codexPrompt = .init(original: "고마워", text: "고마워")
        let record = try await host.submit(request)
        let pidFile = root.appendingPathComponent("pid")
        func readPID() -> Int32? { (try? String(contentsOf: pidFile, encoding: .utf8)).flatMap { Int32($0) } }
        try await drainWait { readPID() != nil }
        guard let pid = readPID() else { throw CheckError.failed("no synthetic process id") }
        try require(kill(pid, 0) == 0, "synthetic process remains alive after emitting its result")
        let result = try await host.withMigrationDrain(timeout: .seconds(5)) { tasks in await tasks.get(record.id) }
        try require(result?.status == .completed && result?.result == "synthetic final process result" && kill(pid, 0) != 0,
                    "drain returns only after process exit, output EOF and final result persistence")
    }
}

@MainActor private final class DrainSpeechInput: SpeechInput {
    var onText: ((String) -> Void)?
    var onFinish: ((String, String?) -> Void)?
    var isCapturing = false
    func start() async throws { isCapturing = true }
    func stop() { isCapturing = false }
    func cancel() { isCapturing = false }
}

@MainActor private final class DrainSpeechOutput: SpeechOutput {
    var onSpeakingChange: ((Bool) -> Void)?
    func speak(_ text: String) -> Bool { true }
    func enqueue(_ text: String) -> Bool { true }
    func stop() { onSpeakingChange?(false) }
}
