import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func readerCheck() async throws {
        let url = URL(string: "https://example.com")!
        try require(try WebReadCommand.parse("  https://example.com 읽어 줘  ") == url && WebReadCommand.parse("read https://example.com") == url,
                    "Korean and English read commands preserve the URL")
        try require(try WebReadCommand.parse("크롬에서 키보드 검색해 줘") == nil && WebReadCommand.parse("https://example.com 읽어 주고 주문해 줘") == nil,
                    "reader does not consume browser or compound commands")
        for prompt in ["http://example.com 읽어 줘", "https://localhost 읽어 줘", "https://example.com\n읽어 줘"] {
            do { _ = try WebReadCommand.parse(prompt); throw CheckError.failed("invalid read accepted") }
            catch is CheckError { throw CheckError.failed("invalid read accepted") }
            catch {}
        }
        let html = """
        <html><head><title>한글 &amp; Source</title><script>secretScript()</script><style>secretStyle</style></head>
        <body><h1>읽기 시험</h1><p>문장 <strong>하나</strong> &amp; 둘</p><p>다음 문장</p>
        <div style="display: none">hiddenTest</div><form>formTest<input value="private"></form>
        <script>bodyScript()</script><img src="https://example.com/never-request.png"></body></html>
        """
        let page = try PublicPageReader.extract(Data(html.utf8), url: url, mimeType: "text/html")
        try require(page.title == "한글 & Source" && page.text.contains("문장 하나 & 둘") && page.text.contains("\n\n다음 문장"),
                    "HTML becomes readable Korean text with decoded entities and paragraph breaks")
        try require(!["secretScript", "secretStyle", "hiddenTest", "formTest", "bodyScript", "never-request"].contains(where: page.text.contains),
                    "scripts, styles, forms and inline-hidden text are excluded")
        let long = try PublicPageReader.extract(Data(String(repeating: "가", count: 12_001).utf8), url: url, mimeType: "text/plain")
        try require(long.isTruncated && long.text.count == 12_000, "long body is explicitly marked as partial")
        for (data, mime) in [(Data("<html><body><script>x()</script></body></html>".utf8), "text/html"),
                             (Data("<html><body><input type='password'><p>Login</p></body></html>".utf8), "text/html"),
                             (Data("PDF".utf8), "application/pdf"),
                             (Data(repeating: 65, count: 1_000_001), "text/plain")] {
            do { _ = try PublicPageReader.extract(data, url: url, mimeType: mime); throw CheckError.failed("unreadable document accepted") }
            catch is CheckError { throw CheckError.failed("unreadable document accepted") }
            catch {}
        }
        print("PASS: empty, password, unsupported and oversized documents are rejected")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-reader-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: root)
        let request = TaskRequest(kind: .readPage, prompt: "https://example.com 읽어 줘", target: "공개 웹", pageURL: url)
        let record = try await store.submit(request)
        _ = try await store.update(record.id, generation: 0, status: .completed, page: page)
        let replay = try await host.submit(request)
        try require(replay.id == record.id && replay.page == page, "replay returns the same source text and timestamp without fetching again")
        var changed = request; changed.pageURL = URL(string: "https://example.org")!
        do { _ = try await store.submit(changed); throw CheckError.failed("read replay changed destination") }
        catch DarvisError.replayConflict { print("PASS: read replay cannot change destination") }
        changed.requestID = UUID()
        let forged = TaskRequest(kind: .launchApp, prompt: "메모 열어", target: "Notes", pageURL: url)
        for bad in [changed, forged] {
            let reply = try await HostRPC.handle(JSONEncoder().encode(HostCall.submit(bad)), client: host)
            guard case .failure = try JSONDecoder().decode(HostReply.self, from: reply) else { throw CheckError.failed("forged reader request accepted") }
        }
        try require(await store.all().count == 1, "forged reader requests never reach persistence")
        let restored = try TaskStore(directory: root)
        try require(await restored.get(record.id)?.page == page, "page text, source and timestamp survive restart")
        let old = TaskRecord(kind: .launchApp, title: "메모", prompt: "메모 열어", target: "Notes")
        let legacy = try JSONDecoder().decode(TaskRecord.self, from: JSONEncoder().encode(old))
        try require(legacy.page == nil && legacy.pageURL == nil, "old records without page fields still decode")
        try await readPageTaskSSRFCheck(root)
        print("DARVIS_READER_OK")
    }

    static func readerLiveCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-reader-live-\(UUID().uuidString)")
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: root)
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Darvis reader check") { try await HostRPC.handle($0, client: host) }
        do {
            let remote = RemoteClient(endpoint: endpoint)
            let request = TaskRequest(kind: .readPage, prompt: "https://example.com 읽어 줘", target: "공개 웹", pageURL: URL(string: "https://example.com")!)
            let first = try await remote.submit(request)
            var final = first
            for _ in 0..<140 {
                try await Task.sleep(for: .milliseconds(250))
                if let latest = try await remote.listTasks().first(where: { $0.id == first.id }) { final = latest }
                if final.status.isTerminal { break }
            }
            try require(final.status == .completed && final.page?.title == "Example Domain" && final.page?.text.contains("documentation examples") == true,
                        "authenticated RPC fetched real public page text")
            try require(final.prompt == request.prompt && final.page?.sourceURL.host == "example.com", "live result carries original request and source")
            let replay = try await remote.submit(request)
            try require(replay.id == first.id && replay.page?.fetchedAt == final.page?.fetchedAt, "replay preserves the original fetch timestamp")
            var cancelRequest = request; cancelRequest.requestID = UUID()
            let pending = try await host.submit(cancelRequest)
            let cancelled = try await host.cancel(pending.id)
            try await Task.sleep(for: .milliseconds(400))
            let settled = await store.get(pending.id)
            try require(cancelled.status == .cancelled && settled?.status == .cancelled && settled?.page == nil,
                        "cancelled read cannot publish a late page result")
            print("EVIDENCE_STORE \(root.path)")
            print("DARVIS_READER_LIVE_OK")
            await listener.stop()
        } catch { await listener.stop(); throw error }
    }

    static func readPageTaskSSRFCheck(_ root: URL) async throws {
        let web = try JSONDecoder().decode([String: StubWeb.Page].self, from: Data(readPageWeb.utf8))
        let store = try TaskStore(directory: root.appendingPathComponent("ssrf"))
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], pageNetwork: StubWeb.network(web), approvalDirectory: root.appendingPathComponent("ssrf"))
        func read(_ address: String) async throws -> (record: TaskRecord?, privateSent: [String]) {
            StubWeb.reset()
            let url = URL(string: address)!
            let submitted = try await host.submit(TaskRequest(kind: .readPage, prompt: "\(address) 읽어 줘", target: "공개 웹", pageURL: url))
            var record = await store.get(submitted.id)
            for _ in 0..<100 where record?.status.isTerminal != true {
                try await Task.sleep(for: .milliseconds(50))
                record = await store.get(submitted.id)
            }
            return (record, StubWeb.sent.filter { ssrfPrivateHosts.contains(URL(string: $0)?.host ?? "") })
        }
        for address in ["https://router.example.net/admin", "https://nas.example.net/"] {
            let (record, sent) = try await read(address)
            try require(sent.isEmpty, "readPage task, private host \(address): zero requests to the private host (sent: \(sent))")
            try require(record?.status == .failed && record?.page == nil, "readPage task, private host \(address): the task fails with no page")
            try require(record?.error?.contains("공개") == true, "readPage task, private host \(address): the refusal names the public-only rule (\(record?.error ?? "nil"))")
        }
        print("PASS: readPage task private-host case: router and tailnet hosts fail with zero requests sent")
        let (redirect, redirectSent) = try await read("https://example.com/ssrf-redirect")
        try require(redirectSent.isEmpty, "readPage task, private redirect: zero requests to the router (sent: \(redirectSent))")
        try require(redirect?.status == .failed && redirect?.page == nil, "readPage task, private redirect: the task fails with no page")
        print("PASS: readPage task private-redirect case: the redirect to the router is not followed")
        let (article, _) = try await read("https://example.com/article")
        try require(article?.status == .completed && article?.page?.text.contains("Public article text.") == true,
                    "readPage task, public host: the task completes with the page text")
        try require(StubWeb.sent == ["https://example.com/article"], "readPage task, public host: the page itself was read over the stub (sent: \(StubWeb.sent))")
        print("PASS: readPage task public-read case: a public page completes with its text")
    }

    private static let readPageWeb = #"""
{"https://example.com/ssrf-redirect": {"status": 302, "location": "https://router.example.net/admin"},
 "https://example.com/article": {"status": 200, "html": "<html><head><title>Article</title></head><body><main><p>Public article text.</p></main></body></html>"},
 "https://router.example.net/admin": {"status": 200, "html": "<html><head><title>Router admin</title></head><body><p>Router admin console.</p></body></html>"},
 "https://nas.example.net/": {"status": 200, "html": "<html><head><title>NAS</title></head><body><p>NAS files.</p></body></html>"}}
"""#
}
