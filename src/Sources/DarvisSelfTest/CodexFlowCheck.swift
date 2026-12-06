import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func codexFlowCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-codex-flow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("fixture.py")
        try Data(codexFlowFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let server = Process(); server.executableURL = script; server.arguments = ["model", root.path]
        server.standardOutput = FileHandle.nullDevice; server.standardError = FileHandle.nullDevice
        try server.run()
        defer { if server.isRunning { server.terminate(); server.waitUntilExit() } }
        let portFile = root.appendingPathComponent("port")
        let port = try await awaitEvent(seconds: 60, "the fake model server's port file") {
            guard server.isRunning || FileManager.default.fileExists(atPath: portFile.path) else {
                throw CheckError.failed("the fake model server ended before it wrote its port (status \(server.terminationStatus))")
            }
            return (try? String(contentsOf: portFile, encoding: .utf8)).flatMap { Int($0) }
        }
        let writing = CodexWriting(local: .init(port: port))
        let store = try TaskStore(directory: root.appendingPathComponent("store"))
        let host = HostClient(store: store, codexExecutable: script, allowedProjects: [root], codexWriting: writing, approvalDirectory: root,
                              keepGoing: false)
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Codex flow") { try await HostRPC.handle($0, client: host) }
        do {
            let remote = RemoteClient(endpoint: endpoint)
            let draftID = UUID(), text = "login.swift 원인을 조사해 줘. 파일은 수정하지 마."
            var draft: CodexPromptDraft?
            for _ in 0..<100 {
                draft = try await remote.prepareCodexPrompt(text, projectPath: root.path, parentTaskID: nil, requestID: draftID)
                if draft != nil { break }; try await Task.sleep(for: .milliseconds(30))
            }
            try require(draft?.model == "fixture-local" && draft?.original == text && draft?.text.contains("[원래 요청]\n" + text) == true,
                        "TLS draft retains exact original even when model drops its prohibition")
            try require(await store.all().isEmpty && !FileManager.default.fileExists(atPath: root.appendingPathComponent("submitted.jsonl").path),
                        "drafting never starts Codex or creates execution records")
            try await expectInputRejection { _ = try await remote.prepareCodexPrompt("changed", projectPath: root.path, parentTaskID: nil, requestID: draftID) }
            draft!.text = "사용자가 수정한 정확한 지시: 파일은 수정하지 마."
            var request = TaskRequest(kind: .codex, prompt: draft!.text, target: "Codex", projectPath: root.path)
            request.codexPrompt = draft
            let first = try await remote.submitCodex(request)
            try require(first.messages[0].createdAt <= first.createdAt, "original request appears before its answer card")
            try require(try await remote.submitCodex(request).id == first.id, "confirmed send replay has one execution")
            var changed = request; changed.codexPrompt?.original += " changed"
            try await expectInputRejection { _ = try await remote.submitCodex(changed) }
            let done = try await inputRecord(store, id: first.id) { $0.status == .completed && $0.codexSummary?.state == .ready }
            try require(done.result == "원인 후보 2개. 파일은 수정하지 않았습니다. 검증은 아직 하지 않았습니다.", "final answer excludes streamed commentary")
            try require(done.codexSummary?.text == done.result && done.codexSummary?.note != nil,
                        "short answer is quoted without changing its unverified status")
            let line = try String(contentsOf: root.appendingPathComponent("submitted.jsonl"), encoding: .utf8).split(separator: "\n")
            try require(line.count == 1 && line[0].contains("사용자가 수정한 정확한 지시"), "edited prompt reaches executor exactly once")
            try require(done.codexPrompt?.original == text && done.prompt == draft!.text && done.messages.first?.text == text, "original speech and sent prompt retained separately")
            try require(done.agentPlan?.map(\.text) == ["login.swift 읽기", "원인 정리"] && done.agentPlan?.last?.status == .inProgress,
                        "Codex plan reaches the record and is stored when the turn ends")
            try require(done.narration == "검증은 아직 하지 않았습니다.", "Codex narration keeps the last full sentence")
            let developer = try String(contentsOf: root.appendingPathComponent("developer.jsonl"), encoding: .utf8)
            try require(developer.contains(AgentNarration.instruction), "Codex coding threads are asked for Korean narration and a plan")
            let returned = try await remote.listTasks().first { $0.id == first.id }
            try require(returned?.codexSummary == done.codexSummary && returned?.result == done.result, "paired client receives summary and original")
            let restored = try TaskStore(directory: root.appendingPathComponent("store"))
            let restoredRecord = await restored.get(first.id)
            try require(restoredRecord?.codexPrompt == draft && restoredRecord?.codexSummary == done.codexSummary, "draft provenance and summary survive restart")
            var follow = TaskRequest(kind: .codex, prompt: "이어서 확인해 줘", target: "Codex", projectPath: root.path, parentTaskID: first.id)
            follow.codexPrompt = .init(original: follow.prompt, text: follow.prompt)
            try Data("fail".utf8).write(to: root.appendingPathComponent("summary-mode"))
            let next = try await remote.submitCodex(follow)
            let nextDone = try await inputRecord(store, id: next.id) { $0.status == .completed && $0.codexSummary?.state == .unavailable }
            try require(nextDone.threadID == done.threadID && nextDone.turnID != done.turnID && nextDone.parentTaskID == done.id,
                        "confirmed follow-up resumes saved thread")
            try require(nextDone.result == done.result && nextDone.error == nil, "summary failure preserves successful execution and original")
            var forged = follow; forged.requestID = UUID(); forged.parentTaskID = UUID()
            try await expectInputRejection { _ = try await remote.submitCodex(forged) }
            let cancelID = UUID()
            _ = try await remote.prepareCodexPrompt("slow", projectPath: root.path, parentTaskID: nil, requestID: cancelID)
            try await remote.cancelCodexPrompt(cancelID)
            try await Task.sleep(for: .milliseconds(1100))
            try await expectInputRejection { _ = try await remote.prepareCodexPrompt("slow", projectPath: root.path, parentTaskID: nil, requestID: cancelID) }
            try require(await store.all().count == 2, "cancelled drafting has no executable task")
            let bad = try await writing.prepare("bad-draft")
            try require(bad.text == "bad-draft" && bad.model == nil && bad.note != nil, "malformed model draft falls back visibly to original")
            try FileManager.default.removeItem(at: root.appendingPathComponent("summary-mode"))
            let answer = "수정 완료.\n\n작업 배경 설명.\n\n지원 표현: `열어`, `열어 줘`, `열어줘`.\n\n경고: 캐시를 만들지 못했습니다.\n\n실패 2개를 수정했습니다. 아직 실물 검증은 하지 않았습니다."
            let excerpt = await writing.summarize(answer)
            try require(excerpt.state == .ready && excerpt.text == answer.replacingOccurrences(of: "\n\n작업 배경 설명.", with: ""),
                        "model selecting only success cannot remove supported literals or warnings")
            for mode in ["outside", "duplicate", "empty"] {
                try Data(mode.utf8).write(to: root.appendingPathComponent("summary-mode"))
                try require(await writing.summarize(answer).state == .unavailable, "invalid excerpt IDs reject \(mode)")
            }
            try FileManager.default.removeItem(at: root.appendingPathComponent("summary-mode"))
            let tooLong = String(repeating: "금지 조건을 지켜 주세요. ", count: 650)
            let largeDraft = try await writing.prepare(tooLong)
            try require(largeDraft.text == tooLong && largeDraft.note != nil, "oversized combined draft falls back without truncating original")
            try await store.setCodexSummary(first.id, result: done.result!, summary: .init(state: .preparing))
            let afterRestart = try TaskStore(directory: root.appendingPathComponent("store"))
            let restartedRecord = await afterRestart.get(first.id)
            try require(restartedRecord?.status == .completed && restartedRecord?.codexSummary?.state == .unavailable,
                        "restart during summary preserves completed answer")
            let legacy = TaskRecord(kind: .codex, title: "Old", prompt: "Old", target: "Codex")
            let old = try JSONDecoder().decode(TaskRecord.self, from: JSONEncoder().encode(legacy))
            try require(old.codexPrompt == nil && old.codexSummary == nil, "legacy task loads without added fields")
            try require(try HostClient.codexThreadURL(done.threadID!).absoluteString == "codex://threads/\(done.threadID!)", "saved UUID maps to documented thread link")
            for bad in ["../../settings", "new?prompt=run", "https://example.com", ""] {
                do { _ = try HostClient.codexThreadURL(bad); throw CheckError.failed("unsafe thread accepted") } catch is DarvisError {}
            }
            await listener.stop()
        } catch { await listener.stop(); throw error }
        print("DARVIS_CODEX_FLOW_OK")
    }

    static var codexFlowFixture: String { #"""
#!/usr/bin/python3
import json,sys,pathlib,uuid,time
if len(sys.argv)>1 and sys.argv[1]=='model':
 from http.server import ThreadingHTTPServer,BaseHTTPRequestHandler
 root=pathlib.Path(sys.argv[2])
 class H(BaseHTTPRequestHandler):
  def log_message(self,*a):pass
  def do_GET(self):
   self.send_response(200);self.send_header('Content-Type','application/json');self.end_headers();self.wfile.write(b'{"data":[{"id":"fixture-local"}]}')
  def do_POST(self):
   data=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
   assert 'tools' not in data and data['model']=='fixture-local'
   content=data['messages'][1]['content'];summary='FINAL ANSWER' in data['messages'][0]['content']
   if content=='slow':time.sleep(1)
   value={'paragraphs':[0]} if summary else {'prompt':('정리한 요청: '+content if len(content)>1000 else 'login.swift 조사')}
   mode=(root/'summary-mode').read_text() if (root/'summary-mode').exists() else ''
   if summary and mode in ['outside','duplicate','empty']:value={'paragraphs':{'outside':[999],'duplicate':[0,0],'empty':[]}[mode]}
   output='invalid' if content=='bad-draft' or (summary and mode=='fail') else json.dumps(value,ensure_ascii=False)
   self.send_response(200);self.send_header('Content-Type','text/event-stream');self.end_headers()
   packets=[{'choices':[{'delta':{'content':output[i:i+512]},'finish_reason':None}]} for i in range(0,len(output),512)]
   packets.append({'choices':[{'delta':{},'finish_reason':'stop'}]})
   for packet in packets:
    self.wfile.write(('data: '+json.dumps(packet)+'\n\n').encode())
   self.wfile.write(b'data: [DONE]\n\n')
 server=ThreadingHTTPServer(('127.0.0.1',0),H);(root/'port.tmp').write_text(str(server.server_port));(root/'port.tmp').replace(root/'port');server.serve_forever()
else:
 def emit(x):print(json.dumps(x,ensure_ascii=False),flush=True)
 thread=''
 for line in sys.stdin:
  v=json.loads(line);method=v.get('method');p=v.get('params',{})
  if method=='initialize':emit({'id':v['id'],'result':{}})
  elif method in ['thread/start','thread/resume']:
   assert p.get('permissions')=='darvis' and 'sandbox' not in p and p['approvalPolicy']=='on-request'
   with open('developer.jsonl','a') as f:f.write(json.dumps(p.get('developerInstructions',''),ensure_ascii=False)+'\n')
   thread=p.get('threadId',str(uuid.uuid4()));emit({'id':v['id'],'result':{'thread':{'id':thread}}})
  elif method=='turn/start':
   text=p['input'][0]['text']
   with open('submitted.jsonl','a') as f:f.write(json.dumps(text,ensure_ascii=False)+'\n')
   turn=str(uuid.uuid4());emit({'id':v['id'],'result':{'turn':{'id':turn}}})
   params={'threadId':thread,'turnId':turn}
   emit({'method':'turn/plan/updated','params':dict(params,plan=[{'step':'login.swift 읽기','status':'completed'},{'step':'원인 정리','status':'inProgress'}])})
   emit({'method':'item/agentMessage/delta','params':dict(params,delta='조사 중입니다.')})
   emit({'method':'item/completed','params':dict(params,item={'id':'commentary','type':'agentMessage','phase':'commentary','text':'조사 중입니다.'})})
   final='원인 후보 2개. 파일은 수정하지 않았습니다. 검증은 아직 하지 않았습니다.'
   emit({'method':'item/agentMessage/delta','params':dict(params,delta=final)})
   emit({'method':'item/completed','params':dict(params,item={'id':'answer','type':'agentMessage','phase':'final_answer','text':final})})
   emit({'method':'turn/completed','params':dict(params,turn={'id':turn,'status':'completed'})})
"""# }
}
