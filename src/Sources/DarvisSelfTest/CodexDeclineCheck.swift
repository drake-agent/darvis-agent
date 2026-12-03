import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func codexDeclineCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-codex-decline-" + UUID().uuidString)
        let logs = root.appendingPathComponent("logs"), project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let codex = root.appendingPathComponent("fake-codex.py")
        try Data(codexDeclineFixture.utf8).write(to: codex)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: codex.path)
        setenv("DARVIS_CODEX_DECLINE_LOG", logs.path, 1)
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], approvalDirectory: root, keepGoing: false)

        for rule in ["Dasks", "claude", "codex", "편집 도구"] {
            try require(AgentOutcome.instruction.contains(rule), "the job instruction names \(rule)")
        }
        print("PASS: codex-decline the job instruction forbids board posting and nested agent CLIs, and asks for the own edit tool")

        let once = try await submit(host, project: project, prompt: "CANCEL_ONLY README.md 고쳐 줘")
        try await decline(store, host, once, number: 1)
        let resumed = try await waitRecord(store, once) { $0.status.isTerminal }
        try require(resumed.status == .completed, "the declined task goes on and completes, not cancelled (status \(resumed.status))")
        let onceTurns = try lines(logs, "turns.jsonl").filter { $0.contains(kind("CANCEL_ONLY")) }
        try require(onceTurns.count == 2 && onceTurns[1].contains(AgentOutcome.declineNote) && onceTurns[1].contains("\"same_thread\": true"),
                    "one follow-up turn on the same thread carries the decline note (turns \(onceTurns))")
        try require(try lines(logs, "replies.jsonl").filter { $0.contains(kind("CANCEL_ONLY")) }.first?.contains("\"cancel\"") == true,
                    "the decline went out as cancel")
        print("PASS: codex-decline a cancel-only decline resumes the thread once with the note; the task completes")

        let offered = try await submit(host, project: project, prompt: "DECLINE_OFFERED README.md 고쳐 줘")
        try await decline(store, host, offered, number: 1)
        let plain = try await waitRecord(store, offered) { $0.status.isTerminal }
        try require(plain.status == .completed, "a decline Codex accepts completes as today (status \(plain.status))")
        try require(try lines(logs, "turns.jsonl").filter { $0.contains(kind("DECLINE_OFFERED")) }.count == 1,
                    "no extra turn after a plain decline")
        try require(try lines(logs, "replies.jsonl").filter { $0.contains(kind("DECLINE_OFFERED")) }.first?.contains("\"decline\"") == true,
                    "the decline went out as decline")
        print("PASS: codex-decline a decline Codex offers goes as decline with no extra turn")

        let twice = try await submit(host, project: project, prompt: "CANCEL_TWICE README.md 고쳐 줘")
        try await decline(store, host, twice, number: 1)
        try await decline(store, host, twice, number: 2)
        let ended = try await waitRecord(store, twice) { $0.status.isTerminal }
        try require(ended.status == .cancelled, "a second cancel-decline ends the task cancelled as today (status \(ended.status))")
        try require(try lines(logs, "turns.jsonl").filter { $0.contains(kind("CANCEL_TWICE")) }.count == 2,
                    "no third turn after the second decline")
        print("PASS: codex-decline a second cancel-decline in the same task ends it cancelled")
    }

    private static func submit(_ host: HostClient, project: URL, prompt: String) async throws -> UUID {
        var request = TaskRequest(kind: .codex, prompt: prompt, target: "Codex", projectPath: project.path)
        request.codexPrompt = .init(original: prompt, text: prompt)
        return try await host.submitCodex(request).id
    }

    private static func decline(_ store: TaskStore, _ host: HostClient, _ id: UUID, number: Int) async throws {
        let record = try await waitRecord(store, id) { ($0.approvalHistory?.count ?? 0) == number - 1 && $0.pendingApproval != nil }
        _ = try await host.decideApproval(id, submission: .init(approval: record.pendingApproval!, decision: .decline))
    }

    private static func waitRecord(_ store: TaskStore, _ id: UUID, _ done: (TaskRecord) -> Bool) async throws -> TaskRecord {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let record = await store.get(id), done(record) { return record }
            try await Task.sleep(for: .milliseconds(30))
        }
        let record = await store.get(id)
        throw CheckError.failed("codex-decline: timed out (status \(String(describing: record?.status)), approval \(record?.pendingApproval != nil), error \(record?.error ?? "-"))")
    }

    private static func kind(_ name: String) -> String { "\"kind\": \"\(name)\"" }

    private static func lines(_ logs: URL, _ name: String) throws -> [String] {
        do { return try String(contentsOf: logs.appendingPathComponent(name), encoding: .utf8).split(separator: "\n").map(String.init) }
        catch CocoaError.fileReadNoSuchFile { return [] }
    }

    static var codexDeclineFixture: String { #"""
#!/usr/bin/python3
import json,os,sys,uuid
logs=os.environ['DARVIS_CODEX_DECLINE_LOG']
def emit(x):print(json.dumps(x,ensure_ascii=False),flush=True)
def log(name,value):
 with open(os.path.join(logs,name),'a') as f:f.write(json.dumps(value,ensure_ascii=False)+'\n')
thread='';kind='';turns=0
def ask(params,decisions,wire):
 emit({'id':wire,'method':'item/commandExecution/requestApproval','params':dict(params,itemId='cmd-%d'%wire,command='touch changed.txt',cwd=os.getcwd(),availableDecisions=decisions)})
 while True:
  reply=json.loads(sys.stdin.readline())
  if reply.get('id')==wire:
   log('replies.jsonl',{'kind':kind,'reply':reply});return reply['result']['decision']
for line in sys.stdin:
 v=json.loads(line);method=v.get('method');p=v.get('params',{})
 if method=='initialize':emit({'id':v['id'],'result':{}})
 elif method in ['thread/start','thread/resume']:
  thread=p.get('threadId') or 'thread-'+str(uuid.uuid4());emit({'id':v['id'],'result':{'thread':{'id':thread}}})
 elif method=='turn/start':
  text=p['input'][0]['text'];turn=str(uuid.uuid4());turns+=1
  for k in ['CANCEL_ONLY','DECLINE_OFFERED','CANCEL_TWICE']:
   if k in text:kind=k
  log('turns.jsonl',{'kind':kind,'turn':turns,'text':text,'same_thread':p['threadId']==thread})
  emit({'id':v['id'],'result':{'turn':{'id':turn}}})
  params={'threadId':thread,'turnId':turn}
  decision=None
  if turns==1 or kind=='CANCEL_TWICE':
   decision=ask(params,['accept','decline','cancel'] if kind=='DECLINE_OFFERED' else ['accept','cancel'],900+turns)
  if decision=='cancel':
   emit({'method':'turn/completed','params':dict(params,turn={'id':turn,'status':'interrupted'})});continue
  final='다른 방법으로 README.md를 고쳤어요.\nDARVIS-OUTCOME: succeeded'
  emit({'method':'item/completed','params':dict(params,item={'id':'answer-'+turn,'type':'agentMessage','phase':'final_answer','text':final})})
  emit({'method':'turn/completed','params':dict(params,turn={'id':turn,'status':'completed'})})
"""# }
}
