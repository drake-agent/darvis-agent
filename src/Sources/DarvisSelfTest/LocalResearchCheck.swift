import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func localResearchLiveCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-local-live-\(UUID().uuidString)")
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: root)
        let index = CommandLine.arguments.firstIndex(of: "--local-research-live")!
        let query = CommandLine.arguments.count > index + 1 ? CommandLine.arguments[index + 1] : "SQLite PostgreSQL 데이터베이스 검색해서 비교해 줘"
        print("EVIDENCE_STORE \(root.path)")
        let record = try await host.submit(.init(kind: .research, prompt: query, target: "공개 웹"))
        var previous = ""
        for _ in 0..<1800 {
            guard let state = await store.get(record.id) else { throw CheckError.failed("lost task") }
            if state.progress != previous { print("PROGRESS \(state.progress)"); previous = state.progress }
            if state.status.isTerminal {
                if let error = state.error { print("ERROR \(error)") }
                try require(state.status == .completed && state.research?.isComplete == true, "real public search and local model comparison complete without Codex")
                let report = state.research!
                print("ENGINE \(report.engine ?? "missing")")
                print("SUMMARY \(report.summary ?? "missing")")
                for item in report.candidates { print("SOURCE \(item.name) \(item.sourceURL) \(item.page!.fetchedAt.ISO8601Format())") }
                print("DARVIS_LOCAL_RESEARCH_LIVE_OK")
                return
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        _ = try await host.cancel(record.id)
        throw CheckError.failed("live research timeout")
    }

    static func localResearchCheck() async throws {
        setbuf(stdout, nil)
        try require(try LocalResearch.queries(#"{"queries":["Alpha","Beta"]}"#) == ["Alpha", "Beta"], "local query plan is bounded and parsed")
        for invalid in [#"{"queries":["same","SAME"]}"#, #"{"queries":["https://example.com","Beta"]}"#, #"{"queries":["one"]}"#] {
            do { _ = try LocalResearch.queries(invalid); throw CheckError.failed("invalid plan accepted") }
            catch is DarvisError { }
        }
        let rss = #"<rss><channel><item><title>Alpha</title><link>https://example.com/a</link></item><item><link>http://127.0.0.1/a</link></item><item><link>https://example.com/a</link></item><item><link>https://example.com/b</link></item></channel></rss>"#
        try require(try PublicWebSearch.parse(Data(rss.utf8)).count == 2, "search rejects unsafe links and duplicates")
        do { _ = try PublicWebSearch.parse(Data("<!DOCTYPE rss><rss/>".utf8)); throw CheckError.failed("DOCTYPE accepted") }
        catch is DarvisError { }
        var output = "", stopped = false, done = false
        try LocalSSE.apply("data: {\"choices\":[{\"delta\":{\"content\":\"안녕\"}}]}", output: &output, stopped: &stopped, done: &done)
        try require(output == "안녕" && !done, "a local SSE content line is kept and the stream stays open")
        try LocalSSE.apply("data: {\"choices\":[{\"finish_reason\":\"stop\",\"delta\":{}}]}", output: &output, stopped: &stopped, done: &done)
        try require(stopped && !done, "finish_reason stop waits for the stream to end")
        try LocalSSE.finish(Data("data: [DONE]".utf8), output: &output, stopped: &stopped, done: &done)
        try require(done && stopped, "a [DONE] line without a newline ends the stream")
        done = false
        try LocalSSE.finish(Data(), output: &output, stopped: &stopped, done: &done)
        try require(done, "an empty leftover after stop ends the stream")
        stopped = false
        done = false
        try LocalSSE.finish(Data(), output: &output, stopped: &stopped, done: &done)
        try require(!done, "an empty leftover before stop does not end the stream")
        do {
            try LocalSSE.finish(Data("data: {\"cho".utf8), output: &output, stopped: &stopped, done: &done)
            throw CheckError.failed("a cut SSE line was accepted")
        } catch is DarvisError { }
        do {
            try LocalSSE.apply("data: {\"choices\":[{\"delta\":{\"tool_calls\":[{}]}}]}", output: &output, stopped: &stopped, done: &done)
            throw CheckError.failed("a tool call was accepted")
        } catch is DarvisError { }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-local-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("model.py")
        try Data(localModelFixture.replacingOccurrences(of: "__REPORT__", with: researchJSON).utf8).write(to: executable)
        for mode in ["full", "unreadable", "unseen-url", "bad-quote", "bad-json", "truncated", "redirect", "tool", "cancel-search", "cancel-read", "cancel-model"] {
            let directory = root.appendingPathComponent(mode)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [executable.path, directory.path, mode]
            process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
            try process.run()
            defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
            let portFile = directory.appendingPathComponent("port")
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: portFile.path) { try await Task.sleep(for: .milliseconds(20)) }
            let port = Int(try String(contentsOf: portFile, encoding: .utf8))!
            let probe = LocalResearchProbe()
            let service = LocalResearch(model: .init(port: port), search: { query in
                await probe.searched()
                if mode == "cancel-search" { try await Task.sleep(for: .seconds(2)) }
                return [.init(title: query, url: URL(string: query == "Alpha" ? "https://example.com/a" : "https://example.com/b")!)]
            }, read: { url in
                await probe.read()
                if mode == "cancel-read" { try await Task.sleep(for: .seconds(2)) }
                if mode == "unreadable" { throw DarvisError.unsupported("Synthetic unreadable source") }
                return .init(title: "Synthetic source", sourceURL: url, text: "Quiet keys. Bluetooth connection.")
            })
            let store = try TaskStore(directory: directory.appendingPathComponent("store"))
            let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], research: service, approvalDirectory: directory.appendingPathComponent("store"))
            let listener = PairedListener()
            let endpoint = try await startOnFreePort(listener, name: "Local research check") { try await HostRPC.handle($0, client: host) }
            do {
                let remote = RemoteClient(endpoint: endpoint)
                let request = TaskRequest(kind: .research, prompt: "research Alpha Beta", target: "공개 웹")
                let record = try await remote.submit(request)
                try require(try await remote.submit(request).id == record.id, "\(mode): replay is one task")
                if mode.hasPrefix("cancel-") {
                    for _ in 0..<200 {
                        let ready: Bool
                        if mode == "cancel-search" { ready = await probe.searchCount > 0 }
                        else if mode == "cancel-read" { ready = await probe.readCount > 0 }
                        else { ready = FileManager.default.fileExists(atPath: directory.appendingPathComponent("comparing").path) }
                        if ready { break }
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    if mode == "cancel-model" {
                        let other = try await remote.submit(.init(kind: .research, prompt: "research another comparison", target: "공개 웹"))
                        let rejected = try await inputRecord(store, id: other.id) { $0.status.isTerminal }
                        try require(rejected.status == .failed, "busy local model rejects another comparison")
                    }
                    _ = try await remote.cancel(record.id)
                    try await Task.sleep(for: .milliseconds(1100))
                }
                let final = try await inputRecord(store, id: record.id) { $0.status.isTerminal }
                if mode == "full" {
                    try require(final.status == .completed && final.research?.isComplete == true && final.research?.engine?.contains("fixture-local") == true,
                                "real local HTTP + TLS + store completes without Codex executable")
                    try require(try await remote.listTasks().first?.research == final.research && final.result == nil, "phone receives local report without raw JSON")
                    let restored = try TaskStore(directory: directory.appendingPathComponent("store"))
                    try require(await restored.get(record.id)?.research == final.research, "local provenance and sources survive reload")
                } else if mode == "bad-quote" {
                    try require(final.status == .failed && final.research == nil, "unseen evidence ID prevents comparison")
                } else if mode.hasPrefix("cancel-") {
                    try require(final.status == .cancelled && final.research == nil, "\(mode): no late report after cancel")
                } else {
                    try require(final.status == .failed && final.research == nil, "\(mode): invalid or unavailable result is not published")
                }
                let calls = try String(contentsOf: directory.appendingPathComponent("calls"), encoding: .utf8)
                try require(!calls.contains("/trap"), "\(mode): local endpoint never follows redirects")
                await listener.stop()
            } catch {
                for active in await store.all() where !active.status.isTerminal { _ = try? await host.cancel(active.id) }
                await listener.stop(); throw error
            }
        }
        print("DARVIS_LOCAL_RESEARCH_OK")
    }

    static var localModelFixture: String { #"""
import sys,json,pathlib,time,copy
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
root=pathlib.Path(sys.argv[1]);mode=sys.argv[2]
report=json.loads(r'''__REPORT__''')
class Handler(BaseHTTPRequestHandler):
 def log_message(self,*args): pass
 def record(self):
  with open(root/'calls','a') as f:f.write(self.path+'\n')
 def do_GET(self):
  self.record();self.send_response(200);self.send_header('Content-Type','application/json');self.end_headers()
  self.wfile.write(json.dumps({'data':[{'id':'fixture-local'}]}).encode())
 def do_POST(self):
  self.record();data=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
  assert data['model']=='fixture-local' and data['stream'] is True and data['chat_template_kwargs']['enable_thinking'] is False
  assert 'tools' not in data
  plan=data['max_tokens']==350
  relevance=data['max_tokens']==200
  grounding=data['max_tokens']==500
  request=json.loads(data['messages'][1]['content']) if not plan or data['messages'][1]['content'].startswith('{') else {}
  if plan and 'candidates' in request:
   (root/'follow-planning').write_text('yes')
   if mode=='cancel-follow-plan':time.sleep(1)
   indices=[] if mode=='ambiguous' else ([99] if mode=='outside' else [min(1,len(request['candidates'])-1)])
   output=json.dumps({'indices':indices,'topic':'connectivity'})
  elif grounding:
   count_file=root/'grounding-count'
   count=int(count_file.read_text())+1 if count_file.exists() else 1
   count_file.write_text(str(count))
   issues=['The claimed current availability is unsupported.'] if mode=='grounding-reject' or (mode=='grounding-repair' and count==1) else []
   output=json.dumps({'issues':issues})
   if mode=='grounding-invalid':output='{"passed":true}'
   if mode=='cancel-grounding':time.sleep(1)
  elif not plan and not relevance:
   cited=copy.deepcopy(report)
   sources=request['sources']
   if any('candidateName' in s for s in sources):
    cited['candidates']=[c for c in cited['candidates'] if any(s['sourceURL']==c['sourceURL'] for s in sources)]
    cited['summary']='연결 방식에 관한 후속 답변입니다.'
   for candidate in cited['candidates']:
    source=next(s for s in sources if s['sourceURL']==candidate['sourceURL'])
    candidate['name']=source.get('candidateName',candidate['name'])
    for point in candidate['points']:
     point['quote']=next(e['id'] for e in source['evidence'] if point['quote'] in e['quote'])
   cited['caveats']=['Current inventory is guaranteed.']
   output=json.dumps(cited,ensure_ascii=False)
  else:output=json.dumps({'queries':['Alpha','Beta']}) if plan else ''
  if relevance:
   count_file=root/'relevance-count'
   count=int(count_file.read_text())+1 if count_file.exists() else 1
   count_file.write_text(str(count))
   output=json.dumps({'indices':[] if mode=='irrelevant' or (mode=='retry' and count==1) else [0]})
   if mode=='cancel-relevance':time.sleep(1)
  if not plan and not relevance and not grounding:
   (root/'comparing').write_text('yes')
   if mode=='cancel-model':time.sleep(1)
   if mode=='unseen-url':output=output.replace('https://example.com/b','https://example.net/unfetched')
   if mode=='bad-quote':output=output.replace('"quote": "e0"','"quote": "unseen-evidence"',1)
   if mode=='bad-json':output='not JSON'
   if mode=='redirect':
    self.send_response(307);self.send_header('Location','http://127.0.0.1:'+str(self.server.server_port)+'/trap');self.end_headers();return
  self.send_response(200);self.send_header('Content-Type','text/event-stream');self.end_headers()
  try:
   def emit(packet):self.wfile.write(('data: '+json.dumps(packet,ensure_ascii=False)+'\n\n').encode());self.wfile.flush()
   if not plan and mode=='tool':emit({'choices':[{'delta':{'tool_calls':[{'name':'shell'}]}}]})
   for offset in range(0,len(output),37):emit({'choices':[{'delta':{'content':output[offset:offset+37],'tool_calls':None,'function_call':None},'finish_reason':None}]})
   if not plan and mode=='truncated':return
   emit({'choices':[{'delta':{'content':None,'tool_calls':None},'finish_reason':'stop'}]})
   self.wfile.write(b'data: [DONE]\n\n');self.wfile.flush()
  except (BrokenPipeError,ConnectionResetError):pass
server=ThreadingHTTPServer(('127.0.0.1',0),Handler)
(root/'port').write_text(str(server.server_port))
server.serve_forever()
"""# }
}

private actor LocalResearchProbe {
    var searchCount = 0
    var readCount = 0
    func searched() { searchCount += 1 }
    func read() { readCount += 1 }
}
