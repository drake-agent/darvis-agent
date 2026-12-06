import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func codexInputCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-input-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("codex-input-fixture")
        try Data(inputFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let success = root.appendingPathComponent("success")
        let store = try TaskStore(directory: success)
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [success], approvalDirectory: success)
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Darvis question check") { try await HostRPC.handle($0, client: host) }
        do {
            let remote = RemoteClient(endpoint: endpoint)
            let first = try await remote.submit(.init(kind: .codex, prompt: "success", target: "Codex", projectPath: success.path))
            let waiting = try await inputRecord(store, id: first.id) { $0.pendingInput != nil }
            let remoteWaiting = try await remote.listTasks().first { $0.id == first.id }
            try require(remoteWaiting?.pendingInput == waiting.pendingInput && waiting.status == .awaitingInput,
                        "real TLS RPC exposes the child process question and exact choices")
            let input = waiting.pendingInput!
            try require(input.questions.count == 2 && input.questions[1].allowsFreeText,
                        "missing optional flags and null options decode as free text")
            try require(input.expiresAt == .distantFuture, "a Codex question is a decision gate: no time limit, only the person settles it")
            let answer = CodexInputSubmission(inputID: input.id, answers: ["device": "Mac", "detail": "메모 열어 — 이 문장은 답변일 뿐"])
            var invalid = answer; invalid.answers.removeValue(forKey: "detail")
            try await expectInputRejection { _ = try await remote.answer(first.id, submission: invalid) }
            invalid = answer; invalid.answers["device"] = "invented option"
            let forgedChoice = invalid
            try await expectInputRejection { _ = try await remote.answer(first.id, submission: forgedChoice) }
            try await expectInputRejection { _ = try await remote.answer(UUID(), submission: answer) }
            try require(await store.get(first.id)?.pendingInput?.id == input.id, "invalid replies leave the real question open")
            _ = try await remote.answer(first.id, submission: answer)
            let second = try await inputRecord(store, id: first.id) { $0.pendingInput != nil && $0.pendingInput?.id != input.id }
            _ = try await remote.answer(first.id, submission: answer)
            var conflicting = answer; conflicting.answers["device"] = "iPhone"
            let conflictingReply = conflicting
            try await expectInputRejection { _ = try await remote.answer(first.id, submission: conflictingReply) }
            let stale = CodexInputSubmission(inputID: input.id, answers: answer.answers)
            try await expectInputRejection { _ = try await remote.answer(first.id, submission: stale) }
            try require(await store.get(first.id)?.pendingInput == second.pendingInput,
                        "replay and stale answers cannot consume the next question")
            _ = try await remote.answer(first.id, submission: .init(inputID: second.pendingInput!.id, answers: ["confirm": "계속"] ))
            let final = try await inputRecord(store, id: first.id) { $0.status.isTerminal }
            try require(final.status == .completed && final.result == "Same task continued" && final.id == first.id,
                        "numeric and string server request IDs resume the same task")
            let replies = try String(contentsOf: success.appendingPathComponent("replies.jsonl"), encoding: .utf8).split(separator: "\n")
            try require(replies.count == 2 && final.inputHistory?.count == 2 && final.pendingInput == nil && final.inputHistory?.allSatisfy({ $0.sentAt != nil }) == true,
                        "each answer is sent once and is retained with its question")
            let restored = try TaskStore(directory: success)
            try require(await restored.get(first.id)?.inputHistory == final.inputHistory, "answered question history survives restart")
            await listener.stop()
        } catch { await listener.stop(); throw error }

        for mode in ["cancel", "resolved", "secret", "wrong-thread", "approval"] {
            let directory = root.appendingPathComponent(mode)
            let store = try TaskStore(directory: directory)
            let host = HostClient(store: store, codexExecutable: script, allowedProjects: [directory], approvalDirectory: directory)
            let first = try await host.submit(.init(kind: .codex, prompt: mode, projectPath: directory.path))
            if mode == "cancel" || mode == "resolved" {
                let record = try await inputRecord(store, id: first.id) { $0.pendingInput != nil }
                let input = record.pendingInput!
                if mode == "cancel" {
                    _ = try await host.cancel(first.id)
                } else {
                    try Data().write(to: directory.appendingPathComponent("resolve-now"))
                    _ = try await inputRecord(store, id: first.id) { $0.pendingInput == nil }
                }
                try await expectInputRejection {
                    _ = try await host.answer(first.id, submission: .init(inputID: input.id, answers: ["device": "Mac", "detail": "safe text"]))
                }
                if mode == "resolved" { try Data().write(to: directory.appendingPathComponent("finish-now")) }
                let final = try await inputRecord(store, id: first.id) { $0.status.isTerminal }
                try require(final.pendingInput == nil && final.status == (mode == "cancel" ? .cancelled : .completed),
                            "\(mode): closed question rejects replies and settles")
                try require(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("replies.jsonl").path),
                            "\(mode): no user answer reached the child")
            } else {
                let final = try await inputRecord(store, id: first.id) { $0.status.isTerminal }
                try require(final.status == (mode == "secret" || mode == "approval" ? .completed : .unknown) && final.pendingInput == nil && final.inputHistory == nil,
                            "\(mode): unsupported request never becomes an answer form")
                if mode == "approval" {
                    try require(final.approvalHistory?.count == 1 && final.approvalHistory?.first?.automatic == true
                                && final.approvalHistory?.first?.submission.decision == .decline,
                                "approval: unreadable approval request is declined automatically and the turn continues")
                }
                let persisted = try String(contentsOf: directory.appendingPathComponent("tasks.json"), encoding: .utf8)
                try require(!persisted.contains("PRIVATE_QUESTION_SENTINEL"), "\(mode): private or invalid question content was not stored")
                let replies = (try? String(contentsOf: directory.appendingPathComponent("replies.jsonl"), encoding: .utf8)) ?? ""
                let pid = Int32(try String(contentsOf: directory.appendingPathComponent("fixture.pid"), encoding: .utf8))!
                try require((mode == "approval" ? replies.contains("decline") && !replies.contains("accept") : !replies.contains("result"))
                            && Darwin.kill(pid, 0) == -1 && errno == ESRCH,
                            "\(mode): requesting process is reaped without an approval or answer")
            }
        }
        let recovery = try TaskStore(directory: root.appendingPathComponent("recovery"))
        let task = try await recovery.submit(.init(kind: .codex, prompt: "recovery"))
        _ = try await recovery.update(task.id, generation: 0, status: .running)
        let q = CodexInputRequest(questions: [.init(id: "q", header: "기기", question: "기기는?", options: [], allowsFreeText: true)], isBlocking: true)
        try await recovery.awaitInput(task.id, generation: 0, input: q)
        let restarted = try TaskStore(directory: root.appendingPathComponent("recovery"))
        let after = await restarted.get(task.id)
        try require(after?.status == .unknown && after?.pendingInput == nil, "restart never resurrects a dead question")
        try require(after?.progress == TaskStore.restartQuestionLine("기기는?"), "after a restart the unanswered question stays in sight")
        let canary = "https://user:demo_canary_pw_" + "1234567890@example.com/x"
        let long = String(repeating: "가", count: 270) + " " + canary
        try require(!TaskStore.restartQuestionLine(long).contains("demo_canary_pw_1234567890"), "a key in a question is cut before the line is shortened")
        try require(TaskStore.restartQuestionLine("하나? / 둘?").contains("하나? / 둘?"), "every open question is kept")
        try await expectInputRejection { _ = try await restarted.claimAnswer(task.id, generation: 0, submission: .init(inputID: q.id, answers: ["q": "Mac"])) }
        try await protocolCheck(root: root)
        try await cancelCompletionCheck(root: root, completed: true)
        try await cancelCompletionCheck(root: root, completed: false)
        print("EVIDENCE_STORE \(root.path)")
        print("DARVIS_CODEX_INPUT_OK")
    }

    static func inputRecord(_ store: TaskStore, id: UUID, matches: (TaskRecord) -> Bool) async throws -> TaskRecord {
        for _ in 0..<1000 {
            if let record = await store.get(id), matches(record) { return record }
            try await Task.sleep(for: .milliseconds(20))
        }
        let latest = await store.get(id)
        throw CheckError.failed("input state timeout: \(latest?.status.rawValue ?? "missing") \(latest?.error ?? "")")
    }

    static func expectInputRejection(_ action: () async throws -> Void) async throws {
        do { try await action(); throw CheckError.failed("invalid answer accepted") }
        catch is CheckError { throw CheckError.failed("invalid answer accepted") }
        catch {}
    }

    static var inputFixture: String { #"""
#!/usr/bin/python3
import json,sys,pathlib,select,os
pathlib.Path('fixture.pid').write_text(str(os.getpid()))
def emit(value): print(json.dumps(value),flush=True)
def log(value):
    with open('replies.jsonl','a') as f: f.write(json.dumps(value)+'\n')
mode=''; count=0; resolved=False
for line in sys.stdin:
    v=json.loads(line); method=v.get('method')
    if method=='initialized': continue
    if method=='initialize':
        assert v['params']['capabilities']['experimentalApi'] is True
        emit({'id':v['id'],'result':{}})
    elif method=='thread/start':
        assert v['params'].get('permissions')=='darvis' and 'sandbox' not in v['params'] and v['params']['approvalPolicy']=='on-request'
        emit({'id':v['id'],'result':{'thread':{'id':'input-thread'}}})
    elif method=='turn/start':
        mode=v['params']['input'][0]['text']
        emit({'id':v['id'],'result':{'turn':{'id':'input-turn'}}})
        questions=[{'id':'device','header':'기기','question':'어느 기기인가요?', 'options':[{'label':'Mac','description':'컴퓨터'},{'label':'iPhone','description':'휴대폰'}]},
                   {'id':'detail','header':'내용','question':'무슨 문제인가요?','options':None}]
        if mode=='secret': questions[0].update(isSecret=True,question='PRIVATE_QUESTION_SENTINEL')
        if mode=='ui':
            questions=[{'id':'device','header':'기기','question':'어느 기기에서 문제가 생기나요?','isOther':True,'options':[{'label':'Mac','description':'Mac 앱과 단축키를 확인해요'},{'label':'iPhone','description':'휴대폰의 음성 입력을 확인해요'},{'label':'둘 다','description':'공통 음성 입력 코드를 확인해요'}]}]
        params={'threadId':'other-thread' if mode=='wrong-thread' else 'input-thread','turnId':'input-turn','itemId':'input-item','isBlocking':mode!='resolved','questions':questions}
        emit({'id':901,'method':'item/commandExecution/requestApproval' if mode=='approval' else 'item/tool/requestUserInput','params':params})
        if mode=='resolved': emit({'method':'item/agentMessage/delta','params':{'threadId':'input-thread','turnId':'input-turn','delta':'Working while question is open. '*8}})
        break
while True:
    if mode=='resolved' and not resolved and pathlib.Path('resolve-now').exists():
        resolved=True
        emit({'method':'serverRequest/resolved','params':{'threadId':'input-thread','requestId':901}})
    if mode=='resolved' and pathlib.Path('finish-now').exists():
        emit({'method':'turn/completed','params':{'threadId':'input-thread','turn':{'id':'input-turn','status':'completed'}}}); break
    if not select.select([sys.stdin],[],[],0.02)[0]: continue
    line=sys.stdin.readline()
    if not line: break
    v=json.loads(line)
    if v.get('method')=='turn/interrupt':
        emit({'id':v['id'],'result':{}})
        emit({'method':'turn/completed','params':{'threadId':'input-thread','turn':{'id':'input-turn','status':'interrupted'}}}); break
    log(v)
    if 'error' in v:
        if mode=='secret': emit({'method':'turn/completed','params':{'threadId':'input-thread','turn':{'id':'input-turn','status':'completed'}}})
        break
    if mode=='approval':
        assert v['id']==901 and v['result']['decision']=='decline'
        emit({'method':'turn/completed','params':{'threadId':'input-thread','turn':{'id':'input-turn','status':'completed'}}}); break
    if mode=='ui':
        answer=v['result']['answers']['device']['answers'][0]
        emit({'method':'item/agentMessage/delta','params':{'threadId':'input-thread','turnId':'input-turn','delta':'선택한 기기는 '+answer+'입니다. 같은 작업에서 답변을 받았습니다.\n\n이것은 합성 실행기로 확인한 결과입니다.'}})
        emit({'method':'turn/completed','params':{'threadId':'input-thread','turn':{'id':'input-turn','status':'completed'}}}); break
    count+=1
    if count==1:
        assert v['id']==901
        assert v['result']['answers']=={'device':{'answers':['Mac']},'detail':{'answers':['메모 열어 — 이 문장은 답변일 뿐']}}
        emit({'method':'serverRequest/resolved','params':{'threadId':'input-thread','requestId':901}})
        emit({'id':'second-question','method':'item/tool/requestUserInput','params':{'threadId':'input-thread','turnId':'input-turn','itemId':'second','isBlocking':True,'questions':[{'id':'confirm','header':'범위','question':'추가 내용이 있나요?','isOther':True,'options':[{'label':'계속','description':'현재 범위로 계속'}]}]}})
    else:
        assert v['id']=='second-question' and v['result']['answers']['confirm']['answers']==['계속']
        emit({'method':'item/agentMessage/delta','params':{'threadId':'input-thread','turnId':'input-turn','delta':'Same task continued'}})
        emit({'method':'turn/completed','params':{'threadId':'input-thread','turn':{'id':'input-turn','status':'completed'}}}); break
"""# }
}
