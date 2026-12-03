import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func asideCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-aside-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let hostile = #"keyboard '\" `touch /tmp/nope` $(id) ; console.log('not code')"#
        for mode in ["full", "missing", "blocked", "bad-url", "duplicate", "oversized", "noisy", "timeout", "cancel"] {
            let fixture = root.appendingPathComponent("\(mode).py")
            try Data(asideFixture.utf8).write(to: fixture)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
            let browser = AsideBrowser(executable: fixture, timeout: mode == "timeout" ? 0.15 : 5)
            let task = Task { try await browser.search(hostile) }
            if mode == "cancel" {
                for _ in 0..<100 where !FileManager.default.fileExists(atPath: fixture.path + ".started") { try await Task.sleep(for: .milliseconds(10)) }
                task.cancel()
            }
            do {
                let hits = try await task.value
                try require(mode == "full" && hits.count == 1 && hits[0].title == hostile, "query stays data in fixed local Aside invocation")
            } catch is CancellationError { try require(mode == "cancel", "Aside cancellation propagates") }
            catch is DarvisError { try require(mode != "full" && mode != "cancel", "Aside \(mode) fails closed") }
            if mode == "cancel" || mode == "timeout" {
                let pidFile = fixture.path + ".started"
                if let pid = try? Int32(String(contentsOfFile: pidFile, encoding: .utf8)) {
                    for _ in 0..<150 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
                    try require(kill(pid, 0) != 0, "\(mode): owned CLI process exits")
                }
            }
        }
        try require(try LocalResearch.relevantIndices(#"{"indices":[1,0]}"#, count: 2) == [1,0], "relevance preserves ranked source indices")
        try require(try LocalResearch.relevantIndices(#"{"indices":[]}"#, count: 2).isEmpty, "irrelevant sources can all be rejected")
        let text = "실제 원문의 문장입니다. " + String(repeating: "한글 원문 ", count: 100)
        let snippets = LocalResearch.evidence(text)
        try require(!snippets.isEmpty && snippets.values.allSatisfy { text.contains($0) && $0.count <= 240 && $0.utf8.count <= 760 }, "evidence fragments are exact bounded substrings")
        let sourceA = URL(string: "https://example.com/a")!, sourceB = URL(string: "https://example.com/b")!
        let resolved = try LocalResearch.resolveQuotes(researchJSON.replacingOccurrences(of: "Quiet keys.", with: "e0"),
            evidence: [sourceA: ["e0": "Original Alpha evidence."], sourceB: ["e0": "Original Beta evidence."]])
        try require(resolved.candidates[0].points[0].quote == "Original Alpha evidence." && resolved.candidates[1].points[0].quote == "Original Beta evidence.", "citation IDs resolve only within their source")
        for output in [#"{"indices":[true]}"#, #"{"indices":[0.5]}"#, #"{"indices":[2]}"#, #"{"indices":[0,0]}"#, #"{"indices":[-1]}"#] {
            do { _ = try LocalResearch.relevantIndices(output, count: 2); throw CheckError.failed("invalid relevance accepted") }
            catch is DarvisError { }
        }
        for url in ["https://127.0.0.1/x", "https://intranet.local/x", "https://example.com:8443/x", "https://www.google.com/search?q=x"] {
            do { _ = try AsideBrowser.sourceURL(url, allowSearchRedirect: true); throw CheckError.failed("unsafe browser URL accepted") }
            catch is DarvisError { }
        }
        do { _ = try AsideBrowser.sourceURL("https://www.google.com/goto?url=x", allowSearchRedirect: false); throw CheckError.failed("search redirect accepted as evidence") }
        catch is DarvisError { }
        print("DARVIS_ASIDE_TRANSPORT_OK")
        try await asideSSRFCheck(root)
        try await asidePipelineCheck(root)
    }

    private static func asidePipelineCheck(_ root: URL) async throws {
        for mode in ["full", "retry", "irrelevant", "cancel-relevance"] {
            let directory = root.appendingPathComponent("pipeline-\(mode)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let modelFile = directory.appendingPathComponent("model.py")
            let browserFile = directory.appendingPathComponent("browser.py")
            try Data(localModelFixture.replacingOccurrences(of: "__REPORT__", with: researchJSON).utf8).write(to: modelFile)
            try Data(asideFixture.utf8).write(to: browserFile)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: browserFile.path)
            let model = Process()
            model.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            model.arguments = [modelFile.path, directory.path, mode]
            model.standardOutput = FileHandle.nullDevice; model.standardError = FileHandle.nullDevice
            try model.run()
            defer { if model.isRunning { model.terminate(); model.waitUntilExit() } }
            let portFile = directory.appendingPathComponent("port")
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: portFile.path) { try await Task.sleep(for: .milliseconds(20)) }
            let port = Int(try String(contentsOf: portFile, encoding: .utf8))!
            let page = StubWeb.Page(status: 200, html: "<html><head><title>Synthetic product</title></head><body><p>Quiet keys. Bluetooth connection.</p></body></html>")
            let network = StubWeb.network(["https://example.com/a": page, "https://example.com/b": page])
            let service = LocalResearch(model: .init(port: port), browser: AsideBrowser(executable: browserFile, network: network))
            let store = try TaskStore(directory: directory.appendingPathComponent("store"))
            let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], research: service, approvalDirectory: directory.appendingPathComponent("store"))
            let record = try await host.submit(.init(kind: .research, prompt: "research Alpha Beta", target: "공개 웹"))
            if mode == "cancel-relevance" {
                for _ in 0..<300 where !FileManager.default.fileExists(atPath: directory.appendingPathComponent("relevance-count").path) { try await Task.sleep(for: .milliseconds(20)) }
                _ = try await host.cancel(record.id)
                try await Task.sleep(for: .milliseconds(1100))
            }
            let final = try await inputRecord(store, id: record.id) { $0.status.isTerminal }
            let searches = try String(contentsOfFile: browserFile.path + ".searches", encoding: .utf8).split(separator: "\n").count
            switch mode {
            case "full", "retry":
                try require(final.status == .completed && final.research?.isComplete == true && final.research?.engine?.contains("Aside") == true,
                            "\(mode): Aside transport + local relevance + verified comparison + real store")
                try require(searches == (mode == "retry" ? 3 : 2), "\(mode): bounded query count")
                let restored = try TaskStore(directory: directory.appendingPathComponent("store"))
                try require(await restored.get(record.id)?.research == final.research, "Aside result survives restart")
            case "irrelevant":
                try require(final.status == .failed && final.research == nil && searches == 2, "unrelated sources rejected after one retry")
            default:
                try require(final.status == .cancelled && final.research == nil && searches == 1, "cancellation during relevance prevents late comparison")
            }
        }
        print("DARVIS_ASIDE_PIPELINE_OK")
    }

    static func asideProbe() async throws {
        setbuf(stdout, nil)
        let index = CommandLine.arguments.firstIndex(of: "--aside-probe")!
        let query = CommandLine.arguments[index + 1]
        let browser = AsideBrowser()
        let hits = try await browser.search(query)
        for hit in hits { print("HIT \(hit.title) \(hit.url)") }
        guard let first = hits.first else { throw CheckError.failed("no search results") }
        let page = try await browser.read(first.url)
        print("PAGE \(page.title) \(page.sourceURL) \(page.text.count) characters")
        print(page.text)
        print("DARVIS_ASIDE_PROBE_OK")
    }

    private static let asideFixture = #"""
#!/usr/bin/python3
import sys,json,pathlib,time,os
script=pathlib.Path(__file__)
mode=script.stem
assert sys.argv[1:4]==['repl','--host','local']
line=sys.argv[4].split('\n',1)[0]
assert line.startswith('const request = ') and line.endswith(';')
request=json.loads(line[len('const request = '):-1])
pathlib.Path(str(script)+'.started').write_text(str(os.getpid()))
assert request['operation']=='search'
with open(str(script)+'.searches','a') as f:f.write(request['value']+'\n')
if mode in ['timeout','cancel']:time.sleep(10)
if mode=='missing':print('Error: CLI failure with zero exit status');sys.exit(0)
if mode=='oversized':print('x'*260000);sys.exit(0)
# Real case: an Aside CLI that floods stderr past 32,000 bytes must fail the search even when its frame is good.
if mode=='noisy':sys.stderr.write('e'*32001);sys.stderr.flush();time.sleep(0.5)
reply={'hits':[{'title':request['value'],'url':'https://example.com/a','context':'Synthetic product'}]}
if request['value'].startswith('Beta'):reply['hits'][0]['url']='https://example.com/b'
if mode=='blocked':reply={'error':'blocked'}
if mode=='bad-url':reply['hits'][0]['url']='https://127.0.0.1/private'
frame=request['marker']+json.dumps(reply)
print(frame,flush=True)
if mode=='duplicate':print(frame,flush=True)
"""#
}
