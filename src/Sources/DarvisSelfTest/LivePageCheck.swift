import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func livePagesCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-live-pages-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        DarvisProfile.setGuestForTesting(false)
        defer { DarvisProfile.setGuestForTesting(nil) }
        try livePageMergeRows()
        try await livePageBoardRows(root: root.appendingPathComponent("board"))
        try await livePageSaveRows()
        try await livePageReopenRows()
        try await livePageCardIDRows(root: root.appendingPathComponent("cards"))
        try await livePageStoreRows(root: root.appendingPathComponent("store"))
        try await livePagePhoneSupportRows()
        try await phonePageReadOrderCheck()
        print("DARVIS_LIVE_PAGES_OK")
    }

    static func livePageMergeRows() throws {
        let old = [LiveBlock(key: "s:a", content: .markdown("A old")),
                   LiveBlock(key: "s:b", content: .markdown("B Alex edited"), edited: true),
                   LiveBlock(key: "s:c", content: .checklist([LiveCheckItem(text: "one", checked: true), LiveCheckItem(text: "two", checked: false)]), edited: true),
                   LiveBlock(key: "alex:1", content: .markdown("Alex added"), edited: true, added: true),
                   LiveBlock(key: "s:d", content: .status(label: "상태", value: "todo"))]
        let fresh = [LiveBlock(key: "s:a", content: .markdown("A new")),
                     LiveBlock(key: "s:b", content: .markdown("B source")),
                     LiveBlock(key: "s:d", content: .status(label: "상태", value: "doing"))]
        let merged = LivePage.merge(old: old, fresh: fresh)
        try require(merged.first { $0.key == "s:a" }?.content == .markdown("A new"), "(a) unedited block replaced by refresh")
        try require(merged.first { $0.key == "s:b" }?.content == .markdown("B Alex edited"), "(a) edited block kept byte for byte")
        try require(merged.first { $0.key == "s:d" }?.content == .status(label: "상태", value: "doing"), "(a) unedited status replaced")
        let vanished = merged.first { $0.key == "s:c" }
        try require(vanished?.content == .checklist([LiveCheckItem(text: "one", checked: true), LiveCheckItem(text: "two", checked: false)]),
                    "(b) vanished source: edited checklist kept byte for byte")
        try require(vanished?.orphan == true, "(b) vanished source marked 원본 없음")
        try require(merged.first { $0.key == "alex:1" }?.orphan == false, "(b) a block Alex added is not marked 원본 없음")
        try require(merged.map(\.key) == ["s:a", "s:b", "s:c", "alex:1", "s:d"], "(b) kept blocks stay in place: \(merged.map(\.key))")
        try require(LivePage.markdown(of: vanished!).contains(LivePage.orphanMark), "(b) the mark shows in the page text")
        let back = LivePage.merge(old: merged, fresh: fresh + [LiveBlock(key: "s:c", content: .checklist([]))])
        try require(back.first { $0.key == "s:c" }?.orphan == false, "(b) mark cleared when the source returns")
        print("PASS LP-a/b refresh merge")
    }

    static func livePageBoardRows(root: URL) async throws {
        let log = RequestLog()
        let cards: [[String: Any]] = [["id": "darvis.t-one", "title": "One", "status": "todo", "updated": "2026-11-06T01:00:00Z"],
                                      ["id": "dash.t-other", "title": "Other project", "status": "doing"]]
        let transport: LivePageBoard.Transport = { request in
            log.add(request)
            let path = request.url?.path ?? ""
            let body: Any = path.hasSuffix("/api/asks") ? ["items": []] as Any : path.hasSuffix("/api/tasks") ? cards as Any : cards[0] as Any
            return (try JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let defaults = UserDefaults(suiteName: "darvis-live-pages-\(UUID().uuidString)")!
        defaults.set("http://127.0.0.1:47999", forKey: DasksBoardClient.boardKey)
        let board = LivePageBoard(board: { DasksBoardClient.savedBoard(defaults) }, transport: transport)
        for kind in [LivePageKind.dasksBoard, .dasksWaiting, .dasksCard("darvis.t-one")] { _ = try await board.build(kind, now: Date(), zone: .current) }
        defaults.set("http://127.0.0.1:48001", forKey: DasksBoardClient.boardKey)
        _ = try await board.build(.dasksBoard, now: Date(), zone: .current)
        let requests = log.all
        try require(requests.count >= 5, "(c) the builders made their requests (\(requests.count))")
        for request in requests {
            try require((request.httpMethod ?? "GET") == "GET", "(c) every Dasks request is GET: \(request.httpMethod ?? "")")
            try require(request.httpBody == nil, "(c) no request body")
            try require(request.value(forHTTPHeaderField: "Cookie") == nil, "(c) no Cookie header")
            try require(request.value(forHTTPHeaderField: DasksRequests.csrfHeader) == nil, "(c) no X-CSRF header")
            try require(request.httpShouldHandleCookies == false, "(c) no cookie store")
        }
        try require(requests.dropLast().allSatisfy { $0.url?.port == 47999 }, "(c) requests go to the saved board address")
        try require(requests.last?.url?.port == 48001, "(c) a changed darvis.dasks.board value moves the request")
        try require(Set(requests.map { $0.url?.path ?? "" }).isSubset(of: ["/api/tasks", "/api/asks", "/api/tasks/darvis.t-one"]),
                    "(c) only the three read paths: \(requests.map { $0.url?.path ?? "" })")
        print("PASS LP-c Dasks requests GET only")
    }

    static func livePageSavePage(_ blocks: [LiveBlock], title: String = "Darvis 보드") -> LivePage {
        LivePage(id: "0f0e0d0c-0000-4000-8000-000000000001", title: title, kind: .dasksBoard, blocks: blocks,
                 created: Date(timeIntervalSince1970: 1_800_000_000), updated: Date(timeIntervalSince1970: 1_800_000_000))
    }

    static func livePageSaveRows() async throws {
        let page = livePageSavePage([LiveBlock(key: "board:doing", content: .markdown("### 진행 중\n- darvis.t-one"))])

        let real = OneMemoryPages()
        try require(real.remoteCommand.contains("ONE_WRITER=agent:darvis@studio "), "(e) write command has ONE_WRITER=agent:darvis@studio")
        try require(real.remoteCommand.contains("ONE_KEYS_DIR=$HOME/.one-keys "), "(e) write command has ONE_KEYS_DIR=$HOME/.one-keys")
        try require(OneMemoryPages(local: true).remoteCommand == real.remoteCommand, "(e) the Studio's local command is the same")

        let dash = FakeOneMCP(scope: "project:dash")
        var result = await OneMemoryPages(run: dash.run).save(page, last: nil)
        try require(result.isRefused && dash.writes == 0, "(d) scope project:dash refused with no write (\(result.line); writes \(dash.writes))")

        let big = FakeOneMCP()
        let long = livePageSavePage([LiveBlock(key: "board:doing", content: .markdown(String(repeating: "가", count: 16_001)))])
        result = await OneMemoryPages(run: big.run).save(long, last: nil)
        try require(result.isRefused && big.writes == 0 && big.calls.isEmpty, "(d) page over 16,000 characters refused, nothing sent")

        let personal = FakeOneMCP()
        let marked = livePageSavePage([LiveBlock(key: "note:1", content: .markdown("eve에서 온 개인 사실"), personal: true)])
        result = await OneMemoryPages(run: personal.run).save(marked, last: nil)
        try require(result.isRefused && personal.calls.isEmpty && result.line.contains("note:1"), "(d) personal block refused and named (\(result.line))")

        let guest = FakeOneMCP()
        DarvisProfile.setGuestForTesting(true)
        result = await OneMemoryPages(run: guest.run).save(page, last: nil)
        DarvisProfile.setGuestForTesting(false)
        try require(result.isRefused && guest.calls.isEmpty, "(d) guest build refused, nothing sent")

        for code in ["E_KEY", "E_SCOPE"] {
            let fake = FakeOneMCP(writeErrors: [code])
            let before = page.saved
            result = await OneMemoryPages(run: fake.run).save(page, last: before)
            try require(result.isRefused && fake.writes == 1 && result.saved == nil, "(d) \(code) refused, one write, not retried (\(fake.writes))")
            try require(result.line.contains(code) || !result.line.isEmpty, "(d) \(code) gives a line")
        }

        let nokeys = FakeOneMCP()
        result = await OneMemoryPages(keysDir: nil, run: nokeys.run).save(page, last: nil)
        try require(result.isRefused && nokeys.calls.isEmpty, "(e) no ONE_KEYS_DIR: refused, nothing run")

        let ok = FakeOneMCP()
        result = await OneMemoryPages(run: ok.run).save(page, last: nil)
        guard let saved = result.saved else { throw CheckError.failed("first save not confirmed: \(result.line)") }
        try require(ok.calls == ["state", "get", "create"], "first save is state, get, create (\(ok.calls))")
        try require(saved.record == "live-page-" + page.id && saved.doc == "darvis-memory", "saved place is darvis-memory/live-page-<id>")
        try require(saved.hash == LivePage.hash(page.scrubbed(SecretText.scrub).snapshotJSON), "saved hash = sha256 of the scrubbed JSON")

        let moved = FakeOneMCP(record: ok.created, writeErrors: ["E_STALE"], hashAfterStale: "deadbeef")
        result = await OneMemoryPages(run: moved.run).save(page, last: saved)
        try require(result.isRefused && moved.writes == 1 && moved.created?["saved-hash"] == "deadbeef",
                    "(g) E_STALE and the record's saved-hash changed: refused, no further write (\(moved.calls))")
        let once = FakeOneMCP(record: ok.created, writeErrors: ["E_STALE"])
        result = await OneMemoryPages(run: once.run).save(page, last: saved)
        try require(result.saved != nil && once.writes == 2, "(g) E_STALE once then success (\(result.line); writes \(once.writes))")
        let twice = FakeOneMCP(record: ok.created, writeErrors: ["E_STALE", "E_STALE"])
        result = await OneMemoryPages(run: twice.run).save(page, last: saved)
        try require(result.isRefused && twice.writes == 2, "(g) E_STALE twice refused (\(twice.writes) writes)")
        let differs = FakeOneMCP(record: ok.created, remoteHashOverride: "0123")
        result = await OneMemoryPages(run: differs.run).save(page, last: saved)
        try require(result.isRefused && differs.writes == 0, "(g) remote hash differs before any write: refused")
        print("PASS LP-d/e/g save fail closed")
    }

    static func livePageReopenRows() async throws {
        let page = livePageSavePage([LiveBlock(key: "board:doing", content: .markdown("### 진행 중"), edited: true)])
        let ok = FakeOneMCP()
        guard let saved = await OneMemoryPages(run: ok.run).save(page, last: nil).saved, let record = ok.created else {
            throw CheckError.failed("(f) setup save failed")
        }
        let good = await OneMemoryPages(run: FakeOneMCP(record: record).run).reopen(record: saved.record)
        try require(good.page?.blocks == page.scrubbed(SecretText.scrub).blocks, "(f) a good reply restores the blocks")
        let refusals: [(String, FakeOneMCP)] = [("scope project:dash", FakeOneMCP(scope: "project:dash", record: record)),
                                                ("space personal", FakeOneMCP(record: record, space: "personal")),
                                                ("page-json not matching saved-hash", FakeOneMCP(record: record, remoteHashOverride: "00ff"))]
        for (label, fake) in refusals {
            let result = await OneMemoryPages(run: fake.run).reopen(record: saved.record)
            try require(result.page == nil && result.isRefused, "(f) reopen refused: \(label)")
        }
        print("PASS LP-f reopen checks")
    }

    static func livePageCardIDRows(root: URL) async throws {
        let store = LivePageStore(directory: root, board: LivePageBoard(transport: { _ in throw URLError(.notConnectedToInternet) }), memory: nil)
        for id in ["dash.t-other", "darvisx.t-a", "", "shared.t-x"] {
            do {
                _ = try await store.open(.dasksCard(id))
                throw CheckError.failed("(h) card page for \(id) was made")
            } catch let error as LivePageError {
                try require(!error.message.isEmpty, "(h) refusal has a line")
            }
        }
        try require(store.pages().isEmpty, "(h) no page made for a non-darvis card")
        do {
            _ = try ConversationTools.parse("live_page", arguments: ["action": "open", "target": "card", "card": "everest.t-x", "title": "", "markdown": "", "page": ""])
            throw CheckError.failed("(h) the tool accepted a non-darvis card")
        } catch is DarvisError {}
        print("PASS LP-h non-darvis card refused")
    }
}

extension SelfTest {
    @MainActor static func livePagePhoneSupportRows() async throws {
        var failed: [String] = []
        func row(_ name: String, _ body: () async throws -> Void) async {
            do { try await body(); print("PASS \(name)") } catch { failed.append(name); print("FAIL \(name): \(error)") }
        }

        await row("A1 failed support check is retried") {
            let mac = FakePageSource(support: .fails)
            let pages = PhonePages()
            pages.attach(source: mac)
            await mac.settled(supportCalls: 1)
            try require(pages.supports == false, "A1 Mac offline at attach: no 페이지 entry")
            mac.support = .yes
            await pages.checkSupport()
            try require(pages.supports == true, "A1 Mac back: the re-check shows 페이지")
        }

        await row("A2 refresh after recovery loads the list") {
            let mac = FakePageSource(support: .fails)
            let pages = PhonePages()
            pages.attach(source: mac)
            await mac.settled(supportCalls: 1)
            mac.support = .yes
            mac.summaries = [LivePageSummary(id: "p1", title: "보드", kind: "dasks-board", updated: Date(), blocks: 2),
                             LivePageSummary(id: "p2", title: "기다림", kind: "dasks-waiting", updated: Date(), blocks: 1)]
            await pages.refresh()
            try require(pages.supports == true, "A2 refresh re-checks support")
            try require(pages.summaries.count == 2, "A2 refresh loads the 2 pages (\(pages.summaries.count))")
            try require(pages.notice == nil, "A2 no notice")
        }

        await row("A3 failed check keeps a shown entry") {
            let mac = FakePageSource(support: .yes)
            let pages = PhonePages()
            pages.attach(source: mac)
            await mac.settled(supportCalls: 1)
            try require(pages.supports == true, "A3 Mac answered yes")
            mac.support = .fails
            await pages.checkSupport()
            try require(pages.supports == true, "A3 a failed re-check keeps 페이지")
        }

        await row("A4 a Mac that answers no stays hidden") {
            let mac = FakePageSource(support: .no)
            let pages = PhonePages()
            pages.attach(source: mac)
            await mac.settled(supportCalls: 1)
            await pages.checkSupport()
            try require(pages.supports == false, "A4 Mac answered no: no 페이지 entry")
            await pages.refresh()
            try require(pages.supports == false && mac.listCalls == 0, "A4 refresh makes no pageList call (\(mac.listCalls))")
        }

        await row("A5 an answer from a Mac no longer selected is dropped") {
            let first = FakePageSource(support: .yes, held: true)
            let second = FakePageSource(support: .fails)
            let pages = PhonePages()
            pages.attach(source: first)
            await first.settled(supportCalls: 1, answers: 0)
            pages.attach(source: second)
            await second.settled(supportCalls: 1)
            first.held = false
            await first.settled(answers: 1)
            try require(pages.supports == false, "A5 the first Mac's late yes is ignored")
        }

        await row("A-guest guest build sends no check") {
            DarvisProfile.setGuestForTesting(true)
            defer { DarvisProfile.setGuestForTesting(false) }
            let mac = FakePageSource(support: .yes)
            let pages = PhonePages()
            pages.attach(source: mac)
            await pages.checkSupport()
            await pages.refresh()
            try await Task.sleep(for: .milliseconds(50))
            try require(pages.supports == false && mac.supportCalls == 0 && mac.listCalls == 0, "A-guest no check, no 페이지")
        }

        guard failed.isEmpty else { throw CheckError.failed("phone page support rows failed: \(failed.joined(separator: ", "))") }
        print("PASS LP-A1..A5 phone page support re-check")
    }
}

final class FakePageSource: PageSource, @unchecked Sendable {
    enum Support { case fails, yes, no }
    private let lock = NSLock()
    private var _support: Support
    private var _held: Bool
    private var _summaries: [LivePageSummary] = []
    private var _supportCalls = 0
    private var _answers = 0
    private var _listCalls = 0

    init(support: Support, held: Bool = false) { _support = support; _held = held }

    var support: Support { get { lock.withLock { _support } } set { lock.withLock { _support = newValue } } }
    var held: Bool { get { lock.withLock { _held } } set { lock.withLock { _held = newValue } } }
    var summaries: [LivePageSummary] { get { lock.withLock { _summaries } } set { lock.withLock { _summaries = newValue } } }
    var supportCalls: Int { lock.withLock { _supportCalls } }
    var listCalls: Int { lock.withLock { _listCalls } }

    func pageSupport() async throws -> Bool {
        lock.withLock { _supportCalls += 1 }
        while held { try await Task.sleep(for: .milliseconds(5)) }
        defer { lock.withLock { _answers += 1 } }
        switch support {
        case .fails: throw URLError(.notConnectedToInternet)
        case .yes: return true
        case .no: return false
        }
    }

    func pageList() async throws -> [LivePageSummary] {
        lock.withLock { _listCalls += 1 }
        return summaries
    }

    func pageRead(id: String) async throws -> LivePage { throw URLError(.fileDoesNotExist) }

    func settled(supportCalls calls: Int = 0, answers: Int? = nil) async {
        let wanted = answers ?? calls
        for _ in 0..<400 {
            if lock.withLock({ _supportCalls >= calls && _answers >= wanted }) { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        for _ in 0..<5 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(20))
    }
}

final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    func add(_ request: URLRequest) { lock.withLock { requests.append(request) } }
    var all: [URLRequest] { lock.withLock { requests } }
}

final class FakeOneMCP: @unchecked Sendable {
    private let lock = NSLock()
    let scope: String
    let space: String?
    let remoteHashOverride: String?
    private var writeErrors: [String]
    private(set) var record: [String: String]?
    private var revision = 10
    private var log: [String] = []

    let hashAfterStale: String?

    init(scope: String = "project:darvis", record: [String: String]? = nil, space: String? = nil, remoteHashOverride: String? = nil,
         writeErrors: [String] = [], hashAfterStale: String? = nil) {
        self.scope = scope; self.record = record; self.space = space; self.remoteHashOverride = remoteHashOverride; self.writeErrors = writeErrors
        self.hashAfterStale = hashAfterStale
    }

    var calls: [String] { lock.withLock { log } }
    var writes: Int { calls.filter { $0 == "create" || $0 == "patch" }.count }
    var created: [String: String]? { lock.withLock { record } }

    var run: ChildProcess.Run {
        { [self] command, _ in (0, self.answer(command.input)) }
    }

    private func base() -> String { "\(revision):" + String(repeating: "a", count: 64) }

    private func answer(_ input: Data) -> String {
        let lines = String(decoding: input, as: UTF8.self).split(separator: "\n")
        guard let call = lines.compactMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }).first(where: { ($0["id"] as? Int) == 2 }),
              let params = call["params"] as? [String: Any], let name = params["name"] as? String else { return "" }
        let args = params["arguments"] as? [String: Any] ?? [:]
        return lock.withLock {
            log.append(name)
            let content: [String: Any]
            var isError = false
            switch name {
            case "state":
                content = ["base": base(), "doc": args["doc"] as? String ?? "", "scope": scope, "records": 1, "revision": revision]
            case "get":
                if var fields = record {
                    if let override = remoteHashOverride { fields["saved-hash"] = override }
                    var c: [String: Any] = ["base": base(), "doc": "darvis-memory", "id": fields["id"] ?? "", "scope": scope, "type": "knowledge",
                                            "text": Self.text(fields)]
                    if let space { c["space"] = space }
                    content = c
                } else {
                    isError = true; content = ["error": ["code": "E_NOT_FOUND", "message": "E_NOT_FOUND: no record"]]
                }
            default:
                if !writeErrors.isEmpty {
                    let code = writeErrors.removeFirst()
                    isError = true; content = ["error": ["code": code, "message": "\(code): refused"]]
                    if code == "E_STALE" { revision += 1; if let changed = hashAfterStale { record?["saved-hash"] = changed } }
                } else {
                    var fields = record ?? [:]
                    if name == "create" { fields["id"] = args["id"] as? String ?? ""; fields["title"] = args["title"] as? String ?? "" }
                    for field in (args["fields"] as? [[String: Any]] ?? []) + (args["set"] as? [[String: Any]] ?? []) {
                        guard let key = field["key"] as? String else { continue }
                        if let value = field["value"] as? String { fields[key] = value }
                        if let block = field["block"] as? [String] { fields[key] = block.joined(separator: "\n") }
                    }
                    record = fields
                    revision += 1
                    content = ["ok": true, "base": base(), "doc": "darvis-memory", "outcome": "ADD", "revision": revision, "writer": "agent:darvis@studio"]
                }
            }
            let reply: [String: Any] = ["jsonrpc": "2.0", "id": 2, "result": ["content": [["type": "text", "text": "x"]], "isError": isError, "structuredContent": content]]
            return #"{"id":1,"jsonrpc":"2.0","result":{}}"# + "\n" + String(decoding: try! JSONSerialization.data(withJSONObject: reply), as: UTF8.self) + "\n"
        }
    }

    static func text(_ fields: [String: String]) -> String {
        var out = "knowledge \(fields["id"] ?? "")\n  title: \(fields["title"] ?? "")\n  status: current\n"
        for key in fields.keys.sorted() where key != "id" && key != "title" {
            let value = fields[key] ?? ""
            if key == "body" || key == "page-json" {
                out += "  \(key): |\n" + value.split(separator: "\n", omittingEmptySubsequences: false).map { "    " + $0 + "\n" }.joined()
            } else {
                out += "  \(key): \(value)\n"
            }
        }
        return out + "  by: agent:darvis@studio\n  at: 2026-11-06T00:00:00Z\n"
    }
}
