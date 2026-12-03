import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func browserCheck() async throws {
        let prompt = "  크롬에서 무선 키보드 검색해 줘  "
        guard let search = try BrowserCommand.parse(prompt) else { throw CheckError.failed("search not recognized") }
        try require(search.browser == .chrome && search.operation == .search && search.value == "무선 키보드", "Korean search selects Chrome and retains query")
        let tricky = BrowserAction(browser: .safari, operation: .search, value: "키보드 & sort=price #한글 + ? =")
        let components = URLComponents(url: try tricky.destinationURL(), resolvingAgainstBaseURL: false)!
        try require(components.host == "www.google.com" && components.queryItems?.count == 1 && components.queryItems?.first?.value == tricky.value && components.fragment == nil,
                    "query punctuation cannot become extra URL parameters")
        try require(try BrowserCommand.parse("사파리에서 https://example.com/docs?lang=ko 열어 줘")?.browser == .safari,
                    "explicit HTTPS page selects Safari")
        try require(try BrowserCommand.parse("https://example.com 열어줘")?.browser == .chrome,
                    "bare HTTPS open defaults to Chrome")
        try require(try BrowserCommand.parse("search quiet keyboard in safari")?.value == "quiet keyboard", "English search preserves exact query")
        try require(try BrowserCommand.parse("로그인 오류를 조사해 줘") == nil && BrowserCommand.parse("크롬 열어") == nil,
                    "existing Codex and app commands are not consumed")
        for prompt in ["크롬에서 키보드 검색하고 주문해줘", "사파리에서 파일 삭제해줘", "크롬에서 키보드 검색하지 마", "크롬에서 키보드\n검색해줘"] {
            do { _ = try BrowserCommand.parse(prompt); throw CheckError.failed("unsupported browser command accepted") }
            catch is CheckError { throw CheckError.failed("unsupported browser command accepted: \(prompt)") }
            catch {}
        }
        print("PASS: compound, destructive and negative browser instructions rejected")
        var credentialFixture = URLComponents(string: "https://example.com")!
        credentialFixture.user = "fixture-user"
        credentialFixture.password = "fixture-password"
        let invalid = ["http://example.com", "javascript:alert(1)", "file:///etc/passwd", credentialFixture.url!.absoluteString, "https://example.com:444", "https://localhost", "https://studio.local", "https://127.0.0.1", "https://[::1]", "https://2130706433", "https://127.1", "https://example.com/#secret", "https://example.com\\@evil.com", "https://exa mple.com", "https://example.com\n/", "https://%31%32%37.0.0.1", "https://example.com.invalid"]
        for value in invalid {
            do { _ = try BrowserAction(browser: .chrome, operation: .openPage, value: value).destinationURL(); throw CheckError.failed("unsafe URL accepted: \(value)") }
            catch is CheckError { throw CheckError.failed("unsafe URL accepted: \(value)") }
            catch {}
        }
        print("PASS: dangerous schemes, credentials, private literals and malformed URLs rejected")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-browser-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: root)
        let request = TaskRequest(kind: .browser, prompt: prompt, target: "Chrome", browserAction: search)
        let saved = try await store.submit(request)
        _ = try await store.update(saved.id, generation: 0, status: .completed, result: "Synthetic acknowledgement; no browser opened")
        let replay = try await host.submit(request)
        try require(replay.id == saved.id && replay.prompt == prompt && replay.browserAction == search,
                    "browser replay preserves original prompt and destination without Codex")
        var conflict = request
        conflict.browserAction?.browser = .safari
        do { _ = try await store.submit(conflict); throw CheckError.failed("changed browser replay accepted") }
        catch DarvisError.replayConflict { print("PASS: replay cannot change browser destination") }
        var tampered = request; tampered.requestID = UUID(); tampered.browserAction?.value = "different query"
        var target = request; target.requestID = UUID(); target.target = "Notes"
        var missing = request; missing.requestID = UUID(); missing.browserAction = nil
        for bad in [tampered, target, missing] {
            let response = try await HostRPC.handle(JSONEncoder().encode(HostCall.submit(bad)), client: host)
            guard case .failure = try JSONDecoder().decode(HostReply.self, from: response) else { throw CheckError.failed("forged browser RPC accepted") }
        }
        try require(await store.all().count == 1, "forged browser requests never reach dispatch or persistence")
        let reply = try await HostRPC.handle(JSONEncoder().encode(HostCall.list(offset: 0)), client: host)
        guard case .tasks(let records, _) = try JSONDecoder().decode(HostReply.self, from: reply) else { throw CheckError.failed("browser history failed") }
        try require(records.first?.browserAction == search, "browser metadata survives RPC response")
        let legacy = TaskRequest(kind: .launchApp, prompt: "메모 열어", target: "Notes")
        let old = try await store.submit(legacy)
        let roundtrip = try JSONDecoder().decode(TaskRecord.self, from: JSONEncoder().encode(old))
        try require(roundtrip.browserAction == nil && roundtrip.kind == .launchApp, "records without browser metadata remain readable")
        print("DARVIS_BROWSER_OK")
    }

    static func browserLiveCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-browser-live-\(UUID().uuidString)")
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: root)
        let listener = PairedListener()
        let endpoint = try await startOnFreePort(listener, name: "Darvis browser check") { try await HostRPC.handle($0, client: host) }
        do {
            let remote = RemoteClient(endpoint: endpoint)
            for prompt in ["사파리에서 https://example.com 열어 줘", "크롬에서 Darvis browser test 2026 검색해 줘"] {
                guard let action = try BrowserCommand.parse(prompt) else { throw CheckError.failed("live command not parsed") }
                let request = TaskRequest(kind: .browser, prompt: prompt, target: action.browser.title, browserAction: action)
                let first = try await remote.submit(request)
                var final = first
                for _ in 0..<120 {
                    try await Task.sleep(for: .milliseconds(250))
                    if let latest = try await remote.listTasks().first(where: { $0.id == first.id }) { final = latest }
                    if final.status.isTerminal { break }
                }
                try require(final.status == .completed && final.browserAction == action && final.prompt == prompt,
                            "live authenticated RPC handed a URL to \(action.browser.title)")
                try require(try await remote.submit(request).id == first.id, "repeated live request returns original record")
                print("DESTINATION \(try action.destinationURL().absoluteString)")
            }
            print("EVIDENCE_STORE \(root.path)")
            print("DARVIS_BROWSER_LIVE_OK")
            await listener.stop()
        } catch { await listener.stop(); throw error }
    }
}
