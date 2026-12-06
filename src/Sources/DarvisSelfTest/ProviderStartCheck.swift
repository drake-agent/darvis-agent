import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func providerStartCheck() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("darvis-provider-start-\(UUID().uuidString)", isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        try manager.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let codex = root.appendingPathComponent("codex-fixture"), claude = root.appendingPathComponent("claude-fixture")
        try Data(providerCodexFixture.utf8).write(to: codex)
        try Data(providerClaudeFixture.utf8).write(to: claude)
        for script in [codex, claude] { try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path) }
        setenv("DARVIS_PROVENANCE_PROBE", "sk-provenance-probe-0000", 1)
        defer { unsetenv("DARVIS_PROVENANCE_PROBE") }
        let storeFolder = root.appendingPathComponent("store", isDirectory: true)
        let store = try TaskStore(directory: storeFolder)
        let host = HostClient(store: store, codexExecutable: codex, allowedProjects: [project], claudeExecutable: claude, approvalDirectory: storeFolder)
        let turns = project.appendingPathComponent("turns.jsonl")

        let accepted = try await host.submit(.init(kind: .codex, prompt: "accept", target: "Codex", projectPath: project.path))
        try await waitFile(turns)
        let waiting = try await waitRecord(store, id: accepted.id) { $0.status == .running }
        let early = try providerJSON(waiting)
        try require(early?["executablePath"] as? String == codex.resolvingSymlinksInPath().path && early?["acceptedAt"] == nil,
                    "before the turn id the record is pre-accept with the executable path: \(early ?? [:])")
        try Data().write(to: project.appendingPathComponent("go"))
        let done = try await waitRecord(store, id: accepted.id) { $0.status.isTerminal }
        let confirmed = try providerJSON(done)
        try require(done.status == .completed && confirmed?["acceptedAt"] != nil && confirmed?["model"] as? String == "gpt-provider-test",
                    "the turn id confirms the run; the model is the one Codex reported: \(confirmed ?? [:])")
        try require(Set((confirmed ?? [:]).keys).isSubset(of: ["executablePath", "model", "acceptedAt"]), "provenance holds only path, model and time")
        print("PASS: Codex is pre-accept until turn/start answers with a turn id; path and model recorded")

        let silent = try await host.submit(.init(kind: .codex, prompt: "silent", target: "Codex", projectPath: project.path))
        let timedOut = try await waitRecord(store, id: silent.id, attempts: 2500) { $0.status.isTerminal }
        try require(timedOut.status == .unknown && (timedOut.error ?? "").contains("자동 재실행하지 않습니다"),
                    "a turn/start timeout ends unknown and says it is not run again: \(timedOut.status) \(timedOut.error ?? "")")
        let dying = try await host.submit(.init(kind: .codex, prompt: "die", target: "Codex", projectPath: project.path))
        let died = try await waitRecord(store, id: dying.id) { $0.status.isTerminal }
        try require(died.status == .unknown && (died.error ?? "").contains("자동 재실행하지 않습니다"),
                    "a provider death before the turn id ends unknown, no resend: \(died.status) \(died.error ?? "")")
        let held = try await host.submit(.init(kind: .codex, prompt: "hold", target: "Codex", projectPath: project.path))
        _ = try await waitRecord(store, id: held.id) { _ in (try? String(contentsOf: turns, encoding: .utf8))?.contains("hold") == true }
        let reopened = try TaskStore(directory: storeFolder)
        let afterRestart = await reopened.get(held.id)
        try require(afterRestart?.status == .unknown && afterRestart?.progress.contains("접수를 확인하기 전") == true,
                    "a restart before the turn id says the start was never confirmed: \(afterRestart?.progress ?? "-")")
        _ = try? await host.cancel(held.id)
        let sent = (try String(contentsOf: turns, encoding: .utf8)).split(separator: "\n")
        for prompt in ["accept", "silent", "die", "hold"] {
            try require(sent.filter { $0.contains("\"\(prompt)\"") }.count == 1, "\(prompt): exactly one turn/start, also after the restart")
        }
        print("PASS: Codex timeout, death and restart before the turn id end unknown with one send")

        let claudeTask = try await host.submit(claudeStartRequest("accept", project: project))
        let requests = project.appendingPathComponent("requests.jsonl")
        try await waitFile(requests)
        let claudeWaiting = try await waitRecord(store, id: claudeTask.id) { $0.status == .running }
        let claudeEarly = try providerJSON(claudeWaiting)
        try require(claudeEarly?["executablePath"] as? String == claude.resolvingSymlinksInPath().path && claudeEarly?["acceptedAt"] == nil,
                    "Claude is pre-accept until its init event: \(claudeEarly ?? [:])")
        try Data().write(to: project.appendingPathComponent("go-claude"))
        let claudeDone = try await waitRecord(store, id: claudeTask.id) { $0.status.isTerminal }
        let claudeConfirmed = try providerJSON(claudeDone)
        try require(claudeDone.status == .completed && claudeConfirmed?["acceptedAt"] != nil && claudeConfirmed?["model"] as? String == "claude-provider-test",
                    "Claude's init confirms the run with its model: \(claudeConfirmed ?? [:])")
        let claudeDying = try await host.submit(claudeStartRequest("die", project: project))
        let claudeDied = try await waitRecord(store, id: claudeDying.id) { $0.status.isTerminal }
        try require(claudeDied.status == .unknown && (claudeDied.error ?? "").contains("자동 재실행하지 않습니다"),
                    "a Claude death before init ends unknown, no resend: \(claudeDied.status) \(claudeDied.error ?? "")")
        let claudeSent = (try String(contentsOf: requests, encoding: .utf8)).split(separator: "\n")
        try require(claudeSent.count == 2, "one prompt per Claude task")
        let disk = try String(contentsOf: storeFolder.appendingPathComponent("tasks.json"), encoding: .utf8)
        try require(!disk.contains("sk-provenance-probe-0000") && !disk.contains("--permission-mode"),
                    "no environment value or launch argument reaches tasks.json")
        print("PASS: Claude is pre-accept until init; death before init ends unknown with one send")

        let old = root.appendingPathComponent("old-store", isDirectory: true)
        try manager.createDirectory(at: old, withIntermediateDirectories: true)
        let oldID = UUID()
        let oldBytes = Data(#"[{"id":"\#(oldID.uuidString)","requestID":"\#(UUID().uuidString)","kind":"codex","title":"이전 작업","prompt":"이전 작업","target":"Codex","status":"completed","messages":[],"progress":"결과가 도착했어요","result":"끝","createdAt":800000000,"updatedAt":800000000,"generation":0,"threadID":"thread-old","turnID":"turn-old","approvalHistory":[]}]"#.utf8)
        try oldBytes.write(to: old.appendingPathComponent("tasks.json"))
        let oldStore = try TaskStore(directory: old)
        let oldRecord = await oldStore.get(oldID)
        try require(oldRecord?.status == .completed && oldRecord?.threadID == "thread-old" && oldRecord?.result == "끝"
                    && (try providerJSON(oldRecord!)) == nil, "an old record loads with no provenance")
        try require((try Data(contentsOf: old.appendingPathComponent("tasks.json"))) == oldBytes, "opening an old tasks.json does not rewrite it")
        print("DARVIS_PROVIDER_START_OK")
    }

    private static func providerJSON(_ record: TaskRecord) throws -> [String: Any]? {
        let object = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(record)) as? [String: Any]
        return object?["provider"] as? [String: Any]
    }

    private static func waitRecord(_ store: TaskStore, id: UUID, attempts: Int = 1000, _ matches: (TaskRecord) -> Bool) async throws -> TaskRecord {
        for _ in 0..<attempts {
            if let record = await store.get(id), matches(record) { return record }
            try await Task.sleep(for: .milliseconds(20))
        }
        let latest = await store.get(id)
        throw CheckError.failed("provider start timeout: \(latest?.prompt ?? "-") \(latest?.status.rawValue ?? "missing") \(latest?.error ?? "")")
    }

    private static func waitFile(_ file: URL) async throws {
        for _ in 0..<1000 {
            if FileManager.default.fileExists(atPath: file.path) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CheckError.failed("fixture never wrote \(file.lastPathComponent)")
    }

    private static func claudeStartRequest(_ text: String, project: URL) -> TaskRequest {
        var request = TaskRequest(kind: .claude, prompt: text, target: "Claude Code", projectPath: project.path)
        request.codexPrompt = .init(original: "클로드 코드에서 " + text, text: text)
        return request
    }
}

private let providerCodexFixture = #"""
#!/usr/bin/python3
import json,sys,os,time
def emit(v): print(json.dumps(v),flush=True)
for line in sys.stdin:
    v=json.loads(line); method=v.get('method')
    if method=='initialized': continue
    if method=='initialize': emit({'id':v['id'],'result':{}})
    elif method=='thread/start':
        assert v['params'].get('permissions')=='darvis' and 'sandbox' not in v['params'] and v['params']['approvalPolicy']=='on-request'
        emit({'id':v['id'],'result':{'thread':{'id':'thread-'+str(os.getpid())},'model':'gpt-provider-test'}})
    elif method=='turn/start':
        mode=v['params']['input'][0]['text']
        with open('turns.jsonl','a') as f: f.write(json.dumps(mode)+'\n')
        if mode=='die': sys.exit(3)
        if mode in ['silent','hold']:
            for _ in sys.stdin: pass
            sys.exit(0)
        while not os.path.exists('go'): time.sleep(0.02)
        thread=v['params']['threadId']
        emit({'id':v['id'],'result':{'turn':{'id':'turn-1'}}})
        emit({'method':'item/agentMessage/delta','params':{'threadId':thread,'turnId':'turn-1','delta':'끝났어요.'}})
        emit({'method':'turn/completed','params':{'threadId':thread,'turn':{'id':'turn-1','status':'completed'}}})
    elif method=='turn/interrupt':
        emit({'id':v['id'],'result':{}}); sys.exit(0)
"""#

private let providerClaudeFixture = #"""
#!/usr/bin/env python3
import json, os, sys, time
args = sys.argv[1:]
assert args[args.index('--permission-mode')+1] == 'manual'
session = args[args.index('--session-id')+1]
initialize = json.loads(sys.stdin.readline())
print(json.dumps({'type':'control_response','response':{'subtype':'success','request_id':initialize['request_id'],'response':{}}}), flush=True)
prompt = json.loads(sys.stdin.readline())['message']['content']
with open('requests.jsonl','a') as file: file.write(json.dumps(prompt)+'\n')
if prompt == 'die': sys.exit(1)
while not os.path.exists('go-claude'): time.sleep(0.02)
def emit(value): print(json.dumps(value), flush=True)
emit({'type':'system','subtype':'init','cwd':os.getcwd(),'session_id':session,'model':'claude-provider-test','tools':['Read','Glob','Grep','Edit','Write','Bash','TodoWrite'],'mcp_servers':[],'permissionMode':'default'})
emit({'type':'result','subtype':'success','is_error':False,'session_id':session,'result':'FINAL '+prompt,'permission_denials':[]})
"""#
