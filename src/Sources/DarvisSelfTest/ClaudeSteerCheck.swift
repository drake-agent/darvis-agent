import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func claudeSteerCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-claude-steer-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fake-claude.py")
        try Data(claudeSteerFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [root], claudeExecutable: script,
                              approvalDirectory: root.appendingPathComponent("store"), keepGoing: false)
        func request(_ text: String, talk: Bool = false) -> TaskRequest {
            var request = TaskRequest(kind: .claude, prompt: text, target: "Claude Code", projectPath: root.path)
            request.codexPrompt = .init(original: text, text: text)
            if talk { request.agentConversation = true; request.projectPath = nil }
            return request
        }
        func waitRunningStep(_ id: UUID) async throws -> TaskRecord {
            for _ in 0..<400 {
                if let task = try await host.listTasks().first(where: { $0.id == id }), task.status == .running,
                   task.steps?.contains(where: { $0.state == .running }) == true { return task }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CheckError.failed("the Claude task never showed its running tool call")
        }
        func waitDone(_ id: UUID) async throws -> TaskRecord {
            for _ in 0..<600 {
                if let task = try await host.listTasks().first(where: { $0.id == id }), task.status.isTerminal { return task }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CheckError.failed("the Claude task did not finish")
        }
        func note(_ task: TaskRecord, _ id: UUID) -> SteerNote? { task.steerNotes?.first { $0.id == id } }
        func rest(_ prompt: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(prompt + ".rest"), encoding: .utf8)
        }

        let mid = try await host.submit(request("steer-mid"))
        let running = try await waitRunningStep(mid.id)
        try require(running.canSteer, "a running Claude Code task can take a 한마디")
        let noteID = UUID()
        let steered = try await host.steer(mid.id, text: "테스트 먼저 돌려줘", requestID: noteID)
        try require(note(steered, noteID)?.text == "테스트 먼저 돌려줘", "the 한마디 is kept on the task")
        let midDone = try await waitDone(mid.id)
        try require(midDone.status == .completed && midDone.result == "FINAL steered 테스트 먼저 돌려줘",
                    "the turn that read the 한마디 gives the answer (\(midDone.status) \(midDone.result ?? midDone.error ?? ""))")
        try require(note(midDone, noteID)?.sentAt != nil && note(midDone, noteID)?.failure == nil, "the echoed 한마디 is marked delivered")
        let line = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("steer-mid.json"))) as? [String: Any]
        try require(line?["priority"] as? String == "next" && (line?["uuid"] as? String)?.isEmpty == false,
                    "the 한마디 line carries a uuid and \"priority\":\"next\" (taken after the tool call in flight)")
        do {
            _ = try await host.steer(mid.id, text: "또", requestID: UUID())
            throw CheckError.failed("a finished Claude task took a 한마디")
        } catch is DarvisError {}
        let midRest = try rest("steer-mid")
        try require(midRest.isEmpty, "a 한마디 to a finished task writes nothing (\(midRest))")
        print("PASS CS-1 a 한마디 lands in the running turn and its turn gives the answer")

        let late = try await host.submit(request("steer-late"))
        _ = try await waitRunningStep(late.id)
        let lateNote = UUID()
        _ = try await host.steer(late.id, text: "로그도 남겨줘", requestID: lateNote)
        let lateDone = try await waitDone(late.id)
        try require(lateDone.status == .completed && lateDone.result == "FINAL late 로그도 남겨줘",
                    "a 한마디 read after the turn ended runs as the next turn, whose answer replaces the held one (\(lateDone.result ?? lateDone.error ?? ""))")
        try require(note(lateDone, lateNote)?.sentAt != nil, "the late 한마디 is marked delivered once echoed")
        print("PASS CS-2 a 한마디 the turn missed keeps the input open for the next turn")

        let lost = try await host.submit(request("steer-lost"))
        _ = try await waitRunningStep(lost.id)
        let lostNote = UUID()
        _ = try await host.steer(lost.id, text: "이것도 해줘", requestID: lostNote)
        let lostDone = try await waitDone(lost.id)
        try require(lostDone.status == .completed && lostDone.result == "FINAL second",
                    "a second answer with the 한마디 still unechoed ends the task with it (\(lostDone.result ?? lostDone.error ?? ""))")
        try require(note(lostDone, lostNote)?.sentAt == nil && note(lostDone, lostNote)?.failure == SteerNote.unconfirmed,
                    "the unechoed 한마디 is failed as not confirmed, never marked delivered")
        print("PASS CS-4 a second answer without the echo ends the session and fails the 한마디")

        let talk = try await host.submit(request("steer-talk", talk: true))
        for _ in 0..<400 {
            if try await host.listTasks().first(where: { $0.id == talk.id })?.provider?.acceptedAt != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        do {
            _ = try await host.steer(talk.id, text: "짧게", requestID: UUID())
            throw CheckError.failed("a conversation-only Claude task took a 한마디")
        } catch is DarvisError {}
        let talkDone = try await waitDone(talk.id)
        let talkRest = try rest("steer-talk")
        try require(talkDone.status == .completed && talkDone.steerNotes?.isEmpty != false && talkRest.isEmpty,
                    "the refused 한마디 stores nothing and writes nothing (\(talkDone.status) \(talkRest))")
        print("PASS CS-5 a conversation-only Claude task refuses a 한마디")

        let asks = try await host.submit(request("steer-approve"))
        var asked: TaskRecord?
        for _ in 0..<400 {
            if let task = try await host.listTasks().first(where: { $0.id == asks.id }), task.pendingApproval != nil { asked = task; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let asked, let card = asked.pendingApproval else { throw CheckError.failed("the Bash approval card never showed") }
        _ = try await host.decideApproval(asked.id, submission: .init(approval: card, decision: .accept))
        let asksDone = try await waitDone(asks.id)
        try require(asksDone.status == .completed && asksDone.result == "FINAL approved",
                    "an echoed approval answer is skipped and the task finishes (\(asksDone.status) \(asksDone.result ?? asksDone.error ?? ""))")
        print("PASS CS-6 an approval answer Claude Code echoes back does not fail the task")

        await host.setClaudeSteerHold(.milliseconds(200))
        let slow = try await host.submit(request("steer-slow"))
        _ = try await waitRunningStep(slow.id)
        _ = try await host.steer(slow.id, text: "천천히 확인해줘", requestID: UUID())
        let slowDone = try await waitDone(slow.id)
        try require(slowDone.status == .completed && slowDone.result == "FINAL slow 천천히 확인해줘",
                    "once the 한마디 is echoed, the next turn's answer is taken even after the hold time (\(slowDone.result ?? slowDone.error ?? ""))")
        print("PASS CS-3 an echoed 한마디's turn gives the answer however long it runs")
        print("CLAUDE_STEER_CHECK_OK")
    }
}

private let claudeSteerFixture = #"""
#!/usr/bin/env python3
import json, os, sys, time
args = sys.argv[1:]
assert '--replay-user-messages' in args, 'replay flag'
session = args[args.index('--resume' if '--resume' in args else '--session-id')+1]
here = os.path.dirname(os.path.abspath(sys.argv[0]))
def emit(value): print(json.dumps(value), flush=True)
initialize = json.loads(sys.stdin.readline())
emit({'type':'control_response','response':{'subtype':'success','request_id':initialize['request_id'],'response':{}}})
first = json.loads(sys.stdin.readline())
prompt = first['message']['content']
# Claude Code echoes the prompt line too, here before `init`.
emit({'type':'user','isReplay':True,'uuid':'prompt-echo','session_id':session,'message':{'role':'user','content':prompt}})
tools = ['WebSearch','WebFetch'] if prompt == 'steer-talk' else ['Read','Glob','Grep','Edit','Write','Bash','TodoWrite']
emit({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'tools':tools,'mcp_servers':[],'permissionMode':'default'})
def end():
    # Like Claude Code: the process ends once its input is closed; whatever Darvis wrote after the run is kept.
    rest = sys.stdin.read()
    with open(os.path.join(here, prompt + '.rest'), 'w') as file: file.write(rest)
    sys.exit(0)
if prompt == 'steer-approve':
    emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'tool_use','id':'b2','name':'Bash','input':{'command':'echo hi'}}]}})
    emit({'type':'control_request','request_id':'perm1','request':{'subtype':'can_use_tool','tool_name':'Bash','input':{'command':'echo hi'}}})
    answer = json.loads(sys.stdin.readline())
    assert answer['type'] == 'control_response' and answer['response']['response']['behavior'] == 'allow'
    # Like claude 2.1.332 with --replay-user-messages: Darvis' own answer comes back on stdout.
    emit(answer)
    emit({'type':'user','session_id':session,'message':{'content':[{'type':'tool_result','tool_use_id':'b2','content':'hi'}]}})
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL approved','permission_denials':[]})
    end()
if prompt == 'steer-talk':
    emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'talking'}]}})
    time.sleep(0.6)
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL talk','permission_denials':[]})
    end()
emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'tool_use','id':'b1','name':'Bash','input':{'command':'sleep 1'}}]}})
steer = json.loads(sys.stdin.readline())
with open(prompt + '.json', 'w') as file: json.dump(steer, file)
assert steer['type'] == 'user' and steer['session_id'] == session and steer['priority'] == 'next' and steer['uuid']
text = steer['message']['content']
emit({'type':'user','session_id':session,'message':{'content':[{'type':'tool_result','tool_use_id':'b1','content':'ok'}]}})
if prompt == 'steer-mid':
    emit({'type':'user','isReplay':True,'uuid':steer['uuid'],'session_id':session,'message':{'role':'user','content':text}})
    emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'STEERED ' + text}]}})
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL steered ' + text,'permission_denials':[]})
elif prompt == 'steer-late':
    # The turn ends before Claude Code reads the 한마디; it runs as the next turn.
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL first','permission_denials':[]})
    time.sleep(0.3)
    emit({'type':'user','isReplay':True,'uuid':steer['uuid'],'session_id':session,'message':{'role':'user','content':text}})
    emit({'type':'assistant','session_id':session,'message':{'content':[{'type':'text','text':'LATE ' + text}]}})
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL late ' + text,'permission_denials':[]})
elif prompt == 'steer-slow':
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL first','permission_denials':[]})
    time.sleep(0.05)
    emit({'type':'user','isReplay':True,'uuid':steer['uuid'],'session_id':session,'message':{'role':'user','content':text}})
    time.sleep(0.8)
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL slow ' + text,'permission_denials':[]})
elif prompt == 'steer-lost':
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL first','permission_denials':[]})
    time.sleep(0.05)
    emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL second','permission_denials':[]})
end()
"""#
