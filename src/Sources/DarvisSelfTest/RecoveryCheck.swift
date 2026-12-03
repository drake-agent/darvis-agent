import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func recoveryCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("codex-recovery-fixture")
        try Data(recoveryFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        for mode in ["completed", "reviewer-missing", "interrupted", "failed", "inProgress", "wrong-thread", "wrong-cwd", "missing", "partial", "malformed", "oversize", "server-request", "cursor-loop", "timeout"] {
            let directory = root.appendingPathComponent(mode)
            let initial = try TaskStore(directory: directory)
            let task = try await initial.submit(.init(kind: .codex, prompt: "ORIGINAL_MUST_NOT_REPLAY", projectPath: directory.path))
            _ = try await initial.update(task.id, generation: 0, status: .running, result: "Partial text", threadID: recoveryThread, turnID: "saved-turn")
            let store = try TaskStore(directory: directory)
            let host = HostClient(store: store, codexExecutable: script, allowedProjects: [directory], approvalDirectory: directory)
            try await expectInputRejection { _ = try await host.followUp(task.id, text: "new", requestID: UUID()) }
            let recovered: TaskRecord
            var onMac: TaskRecord? = nil
            if mode == "completed" || mode == "reviewer-missing" {
                let listener = PairedListener()
                let endpoint = try await startOnFreePort(listener, name: "Recovery check") { try await HostRPC.handle($0, client: host) }
                do {
                    let remote = RemoteClient(endpoint: endpoint)
                    let opening = mode == "reviewer-missing" ? try await remote.recover(task.id) : nil
                    if let opening { try require(opening.crossReview?.state == .notRun, "reviewer-missing: the first recover already returns the saved cross-review state") }
                    async let first = remote.recover(task.id)
                    async let second = remote.recover(task.id)
                    let pair = try await (first, second)
                    recovered = pair.0
                    try require(pair.0 == pair.1 && (opening == nil || opening == recovered), "concurrent TLS recovery shares one result, equal to the first")
                    let again = try await remote.recover(task.id)
                    try require(again == recovered, "repeated terminal recovery is idempotent")
                    let full = try await host.recover(task.id)
                    try require(PhoneTaskFilter.record(full) == recovered, "TLS recovery returns the Mac's record as the phone filter shows it")
                    try require(full.workReceipt != nil, "a run confirmed finished only by recovery gets its work receipt")
                    if mode == "reviewer-missing" {
                        try require(full.crossReview?.state == .notRun && full.crossReview?.reason == CrossReview.Reason.agentMissing(.claude),
                                    "reviewer-missing: the Mac's record says why the review did not run")
                    } else { try require(full.crossReview == nil, "completed: no succeeded outcome, no cross review") }
                    onMac = full
                    await listener.stop()
                } catch { await listener.stop(); throw error }
            } else { recovered = try await host.recover(task.id) }
            let expected: TaskStatus = mode == "completed" || mode == "reviewer-missing" ? .completed : mode == "interrupted" ? .cancelled : mode == "failed" ? .failed : .unknown
            try require(recovered.status == expected && recovered.recoveryCheckedAt != nil, "\(mode): history reconciles only supported terminal evidence")
            if mode == "completed" || mode == "reviewer-missing" {
                try require(recovered.result == "Recovered final answer" && recovered.messages.filter { $0.role == .assistant }.count == 1,
                            "exact saved turn on second page restores final answer, excluding commentary, async and newer turns")
            } else if expected == .unknown {
                try require(recovered.result == "Partial text" && !recovered.canFollowUp, "\(mode): unresolved history preserves partial text and blocks follow-up")
            }
            let restarted = try TaskStore(directory: directory)
            try require(await restarted.get(task.id) == (onMac ?? recovered), "\(mode): reconciled state survives another restart")
            let log = try String(contentsOf: directory.appendingPathComponent("requests.jsonl"), encoding: .utf8)
            let requests = try log.split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
            let methods = requests.compactMap { $0["method"] as? String }
            try require(Set(methods).isSubset(of: ["initialize", "initialized", "thread/read", "thread/turns/list"]) && methods.filter { $0 == "initialize" }.count == 1 && !log.contains("ORIGINAL_MUST_NOT_REPLAY"),
                        "\(mode): one read-only child; no original prompt, resume, start or approval")
            let pid = Int32(try String(contentsOf: directory.appendingPathComponent("fixture.pid"), encoding: .utf8))!
            try require(Darwin.kill(pid, 0) == -1 && errno == ESRCH, "\(mode): inspection process reaped")
            if mode == "interrupted" || mode == "failed" {
                try Data().write(to: directory.appendingPathComponent("live"))
                let requestID = UUID()
                let next = try await host.followUp(task.id, text: "EXPLICIT_NEW_INSTRUCTION", requestID: requestID)
                let final = try await inputRecord(store, id: next.id) { $0.status.isTerminal }
                let again = try await host.followUp(task.id, text: "EXPLICIT_NEW_INSTRUCTION", requestID: requestID)
                try require(final.status == .completed && again.id == next.id && next.parentTaskID == task.id,
                            "\(mode): explicit new instruction resumes once with durable request identity")
                let updatedLog = try String(contentsOf: directory.appendingPathComponent("requests.jsonl"), encoding: .utf8)
                try require(updatedLog.contains("EXPLICIT_NEW_INSTRUCTION") && !updatedLog.contains("ORIGINAL_MUST_NOT_REPLAY"), "follow-up sends only newly supplied text")
            }
        }
        let missingStore = try TaskStore(directory: root.appendingPathComponent("no-id"))
        let missing = try await missingStore.submit(.init(kind: .codex, prompt: "no IDs"))
        _ = try await missingStore.update(missing.id, generation: 0, status: .unknown)
        let missingHost = HostClient(store: missingStore, codexExecutable: script, allowedProjects: [], approvalDirectory: root)
        try await expectInputRejection { _ = try await missingHost.recover(missing.id) }
        print("EVIDENCE_STORE \(root.path)")
        print("DARVIS_RECOVERY_OK")
    }

    static let recoveryThread = "0b6c2f3e-8d41-4c3a-9a57-5f0e6b1d2c90"

    static var recoveryFixture: String { #"""
#!/usr/bin/python3
import json,sys,pathlib,os,time
root=pathlib.Path.cwd(); mode=root.name.split('+')[0]
(root/'fixture.pid').write_text(str(os.getpid()))
def emit(v): print(json.dumps(v),flush=True)
for line in sys.stdin:
    v=json.loads(line); method=v.get('method'); params=v.get('params',{})
    with open('requests.jsonl','a') as f: f.write(json.dumps(v)+'\n')
    if method=='initialize':
        emit({'id':v['id'],'result':{}})
    elif method=='initialized': continue
    elif method=='thread/read':
        assert params=={'threadId':'0b6c2f3e-8d41-4c3a-9a57-5f0e6b1d2c90','includeTurns':False}
        if mode=='timeout': time.sleep(30)
        if mode=='server-request':
            emit({'id':99,'method':'item/commandExecution/requestApproval','params':{}}); continue
        if not (root/'live').exists(): emit({'method':'turn/completed','params':{'turn':{'id':'saved-turn','status':'completed'}}})
        emit({'id':v['id'],'result':{'thread':{'id':'wrong' if mode=='wrong-thread' else '0b6c2f3e-8d41-4c3a-9a57-5f0e6b1d2c90','cwd':'/wrong' if mode=='wrong-cwd' else str(root)}}})
    elif method=='thread/turns/list' and params.get('limit')==1:
        assert (root/'live').exists()
        emit({'id':v['id'],'result':{'data':[{'id':'saved-turn','status':mode if mode in ['interrupted','failed','inProgress'] else 'completed'}]}})
    elif method=='thread/turns/list':
        assert params['threadId']=='0b6c2f3e-8d41-4c3a-9a57-5f0e6b1d2c90' and params['itemsView']=='full' and params['limit']==20
        if 'cursor' not in params or mode=='cursor-loop':
            time.sleep(.05)
            emit({'id':v['id'],'result':{'data':[{'id':'newer-turn','status':'completed','items':[{'type':'agentMessage','text':'WRONG_RESULT'}]}],'nextCursor':'older'}}); continue
        if mode=='malformed': emit({'id':v['id'],'result':{'data':'broken'}}); continue
        items=[{'type':'agentMessage','phase':'commentary','text':'DO_NOT_RESTORE'},
               {'type':'agentMessage','phase':'final_answer','delivery':'async','text':'ASYNC_DO_NOT_RESTORE'},
               {'type':'agentMessage','phase':'final_answer','text':'x'*1000001 if mode=='oversize' else 'Recovered final answer\nDARVIS-OUTCOME: succeeded' if mode=='reviewer-missing' else 'Recovered final answer'}]
        turn={'id':'missing' if mode=='missing' else 'saved-turn','status':mode if mode in ['interrupted','failed','inProgress'] else 'completed','items':items,'itemsView':'summary' if mode=='partial' else 'full','error':{'message':'Recorded failure'}}
        emit({'id':v['id'],'result':{'data':[turn],'nextCursor':None}})
    elif method=='thread/resume':
        assert params['threadId']=='0b6c2f3e-8d41-4c3a-9a57-5f0e6b1d2c90'
        emit({'id':v['id'],'result':{'thread':{'id':'0b6c2f3e-8d41-4c3a-9a57-5f0e6b1d2c90'}}})
    elif method=='turn/start':
        assert 'ORIGINAL_MUST_NOT_REPLAY' not in params['input'][0]['text']
        emit({'id':v['id'],'result':{'turn':{'id':'new-turn'}}})
        emit({'method':'item/agentMessage/delta','params':{'threadId':'0b6c2f3e-8d41-4c3a-9a57-5f0e6b1d2c90','turnId':'new-turn','delta':'New instruction done'}})
        emit({'method':'turn/completed','params':{'threadId':'0b6c2f3e-8d41-4c3a-9a57-5f0e6b1d2c90','turn':{'id':'new-turn','status':'completed'}}})
    else:
        if method: raise RuntimeError('Unexpected method: '+method)
"""# }
}
