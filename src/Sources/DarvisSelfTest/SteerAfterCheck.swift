import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func steerAfterCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-steer-after-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("steer-after-fixture")
        try Data(steerAfterFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let storeDirectory = root.appendingPathComponent("store")
        let store = try TaskStore(directory: storeDirectory)
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: root)
        try require(await host.connectionInfo().supportsSteerAfterDone == true, "the Mac reports 끝나고 하기")
        try require(HostInfo(name: "old Mac", projectPath: nil).supportsSteerAfterDone == nil, "an old Mac reports nothing, so the phone hides it")

        let task = try await host.submit(.init(kind: .codex, prompt: "HOLD-UNTIL-RELEASE", projectPath: project.path))
        _ = try await inputRecord(store, id: task.id) { ($0.status == .running && $0.turnID != nil) || $0.status.isTerminal }
        try await expectInputRejection { _ = try await host.steerAfterDone(task.id, text: "  ", requestID: UUID()) }
        let noteID = UUID()
        let held = try await host.steerAfterDone(task.id, text: " 끝나면 테스트도 돌려 줘 ", requestID: noteID)
        let note = held.steerNotes?.first
        try require(note?.text == "끝나면 테스트도 돌려 줘" && note?.isWaiting == true && note?.sentAt == nil, "A1 the waiting note is stored")
        try require(try steerAfterCalls(project, "turn/steer").isEmpty, "A1 no turn/steer while it waits")
        let onDisk = try JSONDecoder().decode([TaskRecord].self, from: Data(contentsOf: storeDirectory.appendingPathComponent("tasks.json")))
        try require(onDisk.first(where: { $0.id == task.id })?.steerNotes?.first?.afterDone == true, "A1 the waiting note is in tasks.json")

        let again = try await host.steerAfterDone(task.id, text: "끝나면 테스트도 돌려 줘", requestID: noteID)
        try require(again.steerNotes?.count == 1, "A3 the same request id makes no second note")
        try await expectConflict { _ = try await host.steerAfterDone(task.id, text: "다른 말", requestID: noteID) }
        try await expectConflict { _ = try await host.steer(task.id, text: "끝나면 테스트도 돌려 줘", requestID: noteID) }

        try await expectInputRejection { _ = try await host.steerAfterDone(task.id, text: "두 번째 말", requestID: UUID()) }
        try require(await store.get(task.id)?.steerNotes?.filter { $0.afterDone == true }.count == 1, "A6 a second waiting note is refused")

        let now = try await host.steer(task.id, text: "지금 바로 받을 말", requestID: UUID())
        try require(now.steerNotes?.last?.sentAt != nil && now.steerNotes?.last?.afterDone == nil, "지금 끼어들기 stays the default")
        let steers = try steerAfterCalls(project, "turn/steer")
        try require(steers.count == 1 && steers[0].contains("지금 바로 받을 말") && !steers[0].contains("테스트도"), "only 지금 끼어들기 reached the turn")

        try Data().write(to: project.appendingPathComponent("release"))
        let settled = try await inputRecord(store, id: task.id) { $0.status.isTerminal && $0.steerNotes?.contains(where: \.isWaiting) == false }
        let delivered = settled.steerNotes?.first(where: { $0.id == noteID })
        try require(settled.status == .completed && delivered?.sentAt != nil && delivered?.deliveryStartedAt != nil
                    && delivered?.failure == nil && delivered?.followUpTaskID != nil, "A2 the note is marked delivered")
        let child = try await inputRecord(store, id: delivered!.followUpTaskID!) { $0.status.isTerminal }
        try require(child.parentTaskID == task.id && child.requestID == noteID && child.prompt == "끝나면 테스트도 돌려 줘", "A2 the child follow-up")
        await host.deliverSteerAfter()
        try require(await store.all().filter { $0.parentTaskID == task.id }.count == 1, "A2 a repeat makes no second child")
        let starts = try steerAfterCalls(project, "turn/start")
        try require(starts.count == 2 && starts[1].contains("끝나면 테스트도 돌려 줘") && steerAfterCalls(project, "turn/steer").count == 1,
                    "A2 one new turn, never a turn/steer")
        let resumes = try steerAfterCalls(project, "thread/resume")
        try require(resumes.count == 1, "A2 the follow-up runs on the same thread")
        try await expectInputRejection { _ = try await host.steerAfterDone(task.id, text: "늦은 말", requestID: UUID()) }

        let failing = try await store.submit(.init(kind: .codex, prompt: "실패로 끝날 작업", projectPath: project.path))
        _ = try await host.steerAfterDone(failing.id, text: "끝나면 정리해 줘", requestID: UUID())
        _ = try await store.update(failing.id, generation: failing.generation, status: .failed, progress: "실패")
        await host.deliverSteerAfter()
        let failedNote = await store.get(failing.id)?.steerNotes?.first
        try require(await store.get(failing.id)?.status == .failed && failedNote?.failure == SteerNote.afterDoneDropped
                    && failedNote?.sentAt == nil && failedNote?.text == "끝나면 정리해 줘", "A4 failed keeps the note unsent")
        try require(await store.all().filter { $0.parentTaskID == failing.id }.isEmpty, "A4 failed sends nothing")
        for (prompt, status) in [("HOLD-UNTIL-STOP", TaskStatus.cancelled), ("HOLD-UNTIL-FAIL", .unknown)] {
            let ending = try await host.submit(.init(kind: .codex, prompt: prompt, projectPath: project.path))
            _ = try await inputRecord(store, id: ending.id) { ($0.status == .running && $0.turnID != nil) || $0.status.isTerminal }
            _ = try await host.steerAfterDone(ending.id, text: "끝나면 정리해 줘", requestID: UUID())
            if status == .cancelled { _ = try await host.cancel(ending.id) }
            else { try Data().write(to: project.appendingPathComponent("fail")) }
            let dropped = try await inputRecord(store, id: ending.id) { $0.status.isTerminal && $0.steerNotes?.contains(where: \.isWaiting) == false }
            let kept = dropped.steerNotes?.first
            try require(dropped.status == status && kept?.failure == SteerNote.afterDoneDropped && kept?.sentAt == nil
                        && kept?.text == "끝나면 정리해 줘", "A4 \(status.rawValue) keeps the note unsent: \(dropped.status.rawValue) \(String(describing: kept))")
            try await Task.sleep(for: .milliseconds(200))
            try require(await store.all().filter { $0.parentTaskID == ending.id }.isEmpty, "A4 \(status.rawValue) sends nothing")
        }
        try require(try steerAfterCalls(project, "turn/start").count == 4, "A4 no turn ran after the ends")

        let waiting = try await host.submit(.init(kind: .codex, prompt: "HOLD-UNTIL-STOP", projectPath: project.path))
        _ = try await inputRecord(store, id: waiting.id) { ($0.status == .running && $0.turnID != nil) || $0.status.isTerminal }
        let pendingID = UUID()
        _ = try await host.steerAfterDone(waiting.id, text: "다시 켜면 안 보낼 말", requestID: pendingID)
        let saved = try Data(contentsOf: storeDirectory.appendingPathComponent("tasks.json"))
        let plain = root.appendingPathComponent("restart-plain"), started = root.appendingPathComponent("restart-started")
        for directory in [plain, started] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try saved.write(to: plain.appendingPathComponent("tasks.json"))
        var records = try JSONDecoder().decode([TaskRecord].self, from: saved)
        let index = records.firstIndex(where: { $0.id == waiting.id })!
        records[index].status = .completed
        records[index].steerNotes?[0].deliveryStartedAt = Date()
        try JSONEncoder().encode(records).write(to: started.appendingPathComponent("tasks.json"))
        let reopened = try TaskStore(directory: plain)
        let restartNote = await reopened.get(waiting.id)?.steerNotes?.first
        try require(restartNote?.failure == SteerNote.afterDoneRestart && restartNote?.sentAt == nil, "A5 a restart leaves the note unsent")
        let startedStore = try TaskStore(directory: started)
        let startedNote = await startedStore.get(waiting.id)?.steerNotes?.first
        try require(startedNote?.failure == SteerNote.unconfirmed && startedNote?.sentAt == nil, "A5 a started hand-over becomes unconfirmed")
        let restartedHost = HostClient(store: startedStore, codexExecutable: script, allowedProjects: [project], approvalDirectory: root)
        await restartedHost.deliverSteerAfter()
        try require(await startedStore.all().filter { $0.parentTaskID == waiting.id }.isEmpty, "A5 an unconfirmed note is never resent")
        _ = try await host.cancel(waiting.id)
        _ = try await inputRecord(store, id: waiting.id) { $0.status.isTerminal }

        let queued = try await store.submit(.init(kind: .codex, prompt: "아직 시작 안 함", projectPath: project.path))
        try require(queued.status == .queued && queued.canSteerAfter && !queued.canSteer, "a queued Codex task takes a waiting note")
        try require(try await store.claimSteerAfter(queued.id, note: SteerNote(id: UUID(), text: "시작하면 끝나고 할 말")), "the queued note is stored")
        let asking = try await host.submit(.init(kind: .codex, prompt: "HOLD-UNTIL-STOP", projectPath: project.path))
        let askingRunning = try await inputRecord(store, id: asking.id) { ($0.status == .running && $0.turnID != nil) || $0.status.isTerminal }
        try await store.awaitApproval(asking.id, generation: askingRunning.generation,
                                      approval: CodexApprovalRequest(kind: .command, command: "ls", cwd: project.path))
        let awaiting = await store.get(asking.id)!
        try require(awaiting.status == .awaitingApproval && awaiting.canSteerAfter && !awaiting.canSteer,
                    "a task waiting on an approval offers 끝나고 하기, not 지금 끼어들기")
        let approvalNote = try await host.steerAfterDone(asking.id, text: "승인 뒤 끝나면 할 말", requestID: UUID())
        try require(approvalNote.steerNotes?.first?.isWaiting == true, "the host takes a waiting note while an approval waits")
        var question = awaiting
        question.status = .awaitingInput
        try require(question.canSteerAfter && !question.canSteer, "a task waiting on a question offers 끝나고 하기")
        _ = try await host.cancel(asking.id)
        _ = try await inputRecord(store, id: asking.id) { $0.status.isTerminal }
        var conversation = awaiting
        conversation.agentConversation = true
        try require(!conversation.canSteerAfter, "an agent conversation never takes one")

        let legacyDirectory = root.appendingPathComponent("legacy")
        try FileManager.default.createDirectory(at: legacyDirectory, withIntermediateDirectories: true)
        var legacy = TaskRecord(kind: .codex, title: "옛 작업", prompt: "옛 작업", target: "Codex", status: .completed, threadID: "thread", turnID: "turn")
        legacy.steerNotes = [SteerNote(id: UUID(), text: "옛 한마디", sentAt: Date())]
        let other = TaskRecord(kind: .codex, title: "다른 작업", prompt: "다른 작업", target: "Codex", status: .completed)
        let legacyFile = legacyDirectory.appendingPathComponent("tasks.json")
        try JSONEncoder().encode([legacy, other]).write(to: legacyFile)
        let before = try JSONSerialization.jsonObject(with: Data(contentsOf: legacyFile)) as! [[String: Any]]
        let legacyNote = (before[0]["steerNotes"] as? [[String: Any]])?.first ?? [:]
        try require(["afterDone", "deliveryStartedAt", "followUpTaskID"].allSatisfy { legacyNote[$0] == nil }, "A7 the old file has no new field")
        let legacyStore = try TaskStore(directory: legacyDirectory)
        try require(await legacyStore.get(legacy.id)?.steerNotes == legacy.steerNotes, "A7 the old file loads")
        _ = try await legacyStore.submit(.init(kind: .codex, prompt: "저장을 일으키는 새 작업", projectPath: project.path))
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: legacyFile)) as! [[String: Any]]
        try require((after[0] as NSDictionary).isEqual(to: before[0]), "A7 the old record saves back unchanged")
        print("DARVIS_STEER_AFTER_OK")
    }

    private static func expectConflict(_ action: () async throws -> Void) async throws {
        do { try await action() } catch DarvisError.replayConflict { return }
        throw CheckError.failed("A3 a reused request id was not a replayConflict")
    }

    private static func steerAfterCalls(_ project: URL, _ method: String) throws -> [String] {
        let file = project.appendingPathComponent("calls.jsonl")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] } // pattern-ok:
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
            .filter { ($0.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })?["method"] as? String == method }
    }

    static var steerAfterFixture: String { #"""
#!/usr/bin/python3
import json,sys,os,time,threading
lock=threading.Lock()
def emit(v):
    with lock: print(json.dumps(v),flush=True)
def log(v):
    with open('calls.jsonl','a') as f: f.write(json.dumps(v,ensure_ascii=False)+'\n')
turn='turn-%d'%os.getpid()
def complete():
    emit({'method':'item/agentMessage/delta','params':{'threadId':'thread','turnId':turn,'delta':'끝냈어요.'}})
    emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':turn,'status':'completed'}}})
def wait_for(name, then):
    while not os.path.exists(name): time.sleep(0.02)
    os.remove(name)
    then()
def fail():
    emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':turn,'status':'failed','error':{'message':'fixture failure'}}}})
for line in sys.stdin:
    v=json.loads(line); method=v.get('method')
    if method=='initialized': continue
    log(v)
    if method=='initialize': emit({'id':v['id'],'result':{}})
    elif method in ('thread/start','thread/resume'): emit({'id':v['id'],'result':{'thread':{'id':'thread'}}})
    elif method=='turn/start':
        emit({'id':v['id'],'result':{'turn':{'id':turn}}})
        text=json.dumps(v.get('params'),ensure_ascii=False)
        if 'HOLD-UNTIL-RELEASE' in text: threading.Thread(target=wait_for,args=('release',complete),daemon=True).start()
        elif 'HOLD-UNTIL-FAIL' in text: threading.Thread(target=wait_for,args=('fail',fail),daemon=True).start()
        elif 'HOLD-UNTIL-STOP' not in text: complete()
    elif method=='turn/steer': emit({'id':v['id'],'result':{'turnId':turn}})
    elif method=='turn/interrupt':
        emit({'id':v['id'],'result':{}})
        emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':turn,'status':'interrupted'}}})
        break
"""# }
}
