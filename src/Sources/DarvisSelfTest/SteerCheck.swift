import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func steerCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-steer-\(UUID().uuidString)")
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("steer-fixture")
        try Data(steerFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: project)
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [project], approvalDirectory: root)
        try require(await host.connectionInfo().supportsSteer == true, "the Mac says it takes a 한마디")

        let task = try await host.submit(.init(kind: .codex, prompt: "steer", projectPath: project.path))
        let running = try await inputRecord(store, id: task.id) { ($0.status == .running && $0.turnID != nil) || $0.status.isTerminal }
        try require(running.canSteer, "a running Codex task can take a 한마디")
        try await expectInputRejection { _ = try await host.steer(task.id, text: "   ", requestID: UUID()) }

        let requestID = UUID()
        let steered = try await host.steer(task.id, text: " 에러 문구는 영어로 해 줘 ", requestID: requestID)
        let note = steered.steerNotes?.first
        try require(note?.text == "에러 문구는 영어로 해 줘" && note?.sentAt != nil && note?.failure == nil, "the 한마디 is trimmed, stored and marked sent")
        let again = try await host.steer(task.id, text: "에러 문구는 영어로 해 줘", requestID: requestID)
        try require(again.steerNotes?.count == 1, "the same request id is not sent twice")
        var conflicted = false
        do { _ = try await host.steer(task.id, text: "다른 말", requestID: requestID) }
        catch DarvisError.replayConflict { conflicted = true }
        try require(conflicted, "another text under the same request id is a conflict")

        let sent = try String(contentsOf: project.appendingPathComponent("steer.jsonl"), encoding: .utf8)
            .split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        try require(sent.count == 1, "Codex got exactly one turn/steer")
        let params = sent.first?["params"] as? [String: Any]
        let input = (params?["input"] as? [[String: Any]])?.first
        try require(params?["threadId"] as? String == "thread" && params?["expectedTurnId"] as? String == "turn"
                    && input?["text"] as? String == "에러 문구는 영어로 해 줘", "turn/steer names the running turn and carries the text")

        let finished = try await inputRecord(store, id: task.id) { $0.status.isTerminal }
        try require(finished.status == .completed && !finished.canSteer, "the task finishes after the 한마디")
        try await expectInputRejection { _ = try await host.steer(task.id, text: "늦은 말", requestID: UUID()) }
        print("DARVIS_STEER_OK")
    }

    static var steerFixture: String { #"""
#!/usr/bin/python3
import json,sys,pathlib
def emit(v): print(json.dumps(v),flush=True)
for line in sys.stdin:
    v=json.loads(line); method=v.get('method')
    if method=='initialized': continue
    if method=='initialize': emit({'id':v['id'],'result':{}})
    elif method=='thread/start': emit({'id':v['id'],'result':{'thread':{'id':'thread'}}})
    elif method=='turn/start': emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
    elif method=='turn/steer':
        with open('steer.jsonl','a') as f: f.write(json.dumps(v)+'\n')
        emit({'id':v['id'],'result':{'turnId':'turn'}})
        emit({'method':'item/agentMessage/delta','params':{'threadId':'thread','turnId':'turn','delta':'영어 문구로 바꿨어요.'}})
        emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':'completed'}}})
    elif method=='turn/interrupt':
        emit({'id':v['id'],'result':{}})
        emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':'interrupted'}}})
        break
"""# }
}
