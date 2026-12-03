import AppKit
import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

extension SelfTest {
    static func fakeBoard(_ cards: @escaping @Sendable () -> [[String: Any]], asks: [[String: Any]] = [], offline: @escaping @Sendable () -> Bool = { false })
        -> LivePageBoard {
        LivePageBoard(board: { URL(string: "http://127.0.0.1:47998")! }, transport: { request in
            if offline() { throw URLError(.notConnectedToInternet) }
            let path = request.url?.path ?? ""
            let list = cards()
            let body: Any
            var status = 200
            if path == "/api/asks" { body = ["items": asks] }
            else if path == "/api/tasks" { body = ["tasks": list] }
            else if let card = list.first(where: { "/api/tasks/" + ($0["id"] as? String ?? "") == path }) { body = card }
            else { body = ["error": "not found"]; status = 404 }
            return (try JSONSerialization.data(withJSONObject: body), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        })
    }

    static func livePageStoreRows(root: URL) async throws {
        let fm = FileManager.default
        let cards = LockedValue<[[String: Any]]>([["id": "darvis.t-one", "title": "첫 카드", "status": "todo", "updated": "2026-11-01T00:00:00Z"]])
        let offline = LockedValue(false)
        let board = fakeBoard({ cards.value }, offline: { offline.value })
        let store = LivePageStore(directory: root, board: board, memory: nil)

        let first = try await store.open(.dasksBoard)
        let again = try await store.open(.dasksBoard)
        try require(first.id == again.id && store.pages().count == 1, "board page reused")
        try require(first.markdown.contains("darvis.t-one") && first.blocks.contains { $0.key == "board:todo" }, "board page lists the card under 할 일")
        _ = try store.add(first.id, content: .checklist([LiveCheckItem(text: "확인", checked: true)]))
        _ = try store.edit(first.id, key: "board:doing", content: .markdown("Alex의 메모"))
        cards.value = [["id": "darvis.t-one", "title": "첫 카드", "status": "doing", "updated": "2026-11-02T00:00:00Z"]]
        let moved = try await store.refresh(first.id)
        try require(moved.blocks.first { $0.key == "board:todo" }.map { !LivePage.markdown(of: $0).contains("darvis.t-one") } == true,
                    "refresh moved the card out of 할 일")
        try require(moved.blocks.first { $0.key == "board:doing" }?.content == .markdown("Alex의 메모"), "edited block kept over a refresh")
        try require(moved.blocks.contains { $0.added && $0.content == .checklist([LiveCheckItem(text: "확인", checked: true)]) }, "added checklist kept")

        offline.value = true
        let failed = try await store.refresh(first.id)
        try require(failed.blocks == moved.blocks && failed.refreshError?.isEmpty == false && failed.refreshErrorAt != nil, "failed refresh keeps blocks, shows error")
        offline.value = false

        var all = try store.openNote(title: "블록 모음", markdown: "**굵게**\n- 하나", byDarvis: false)
        all = try store.add(all.id, content: .table(header: ["a", "b"], rows: [["1", "2|3"]]))
        all = try store.add(all.id, content: .checklist([LiveCheckItem(text: "x", checked: false)]))
        all = try store.add(all.id, content: .status(label: "상태", value: "doing"))
        all = try store.setBackground(all.id, minutes: 30)
        let reread = LivePageStore(directory: root, board: board, memory: nil)
        try require(reread.page(all.id) == store.page(all.id) && reread.pages().count == 2, "every block type round-trips through the file")
        let fileMode = (try fm.attributesOfItem(atPath: store.file.path)[.posixPermissions] as? NSNumber)?.intValue
        let folderMode = (try fm.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber)?.intValue
        try require(fileMode == 0o600 && folderMode == 0o700, "file 0600 (\(String(fileMode ?? 0, radix: 8))), folder 0700 (\(String(folderMode ?? 0, radix: 8)))")
        do { _ = try store.setBackground(all.id, minutes: 5); throw CheckError.failed("background under 15 minutes accepted") } catch is LivePageError {}

        let before = store.page(all.id)
        do { _ = try store.add(all.id, content: .markdown(String(repeating: "x", count: 70_000))); throw CheckError.failed("page over 64 KB accepted") }
        catch is LivePageError {}
        try require(store.page(all.id) == before && LivePageStore(directory: root, board: board, memory: nil).page(all.id) == before, "over-limit edit changed nothing")
        for n in 0..<48 { _ = try store.openNote(title: "n\(n)", markdown: "x", byDarvis: false) }
        try require(store.pages().count == LivePage.maxPages, "50 pages")
        do { _ = try store.openNote(title: "51", markdown: "x", byDarvis: false); throw CheckError.failed("page 51 accepted") } catch is LivePageError {}
        try require(store.pages().count == LivePage.maxPages, "page 51 refused whole")

        let failing = LivePageStore(directory: root.appendingPathComponent("w"), board: board, memory: nil, writer: { _, _ in throw CocoaError(.fileWriteUnknown) })
        do { _ = try failing.openNote(title: "x", markdown: "y", byDarvis: false); throw CheckError.failed("write failure accepted") } catch is LivePageError {}
        try require(failing.pages().isEmpty, "failed write: memory unchanged")

        let damagedRoot = root.appendingPathComponent("damaged")
        try fm.createDirectory(at: damagedRoot, withIntermediateDirectories: true)
        let damagedFile = damagedRoot.appendingPathComponent(LivePageStore.fileName)
        try Data("{not json".utf8).write(to: damagedFile)
        let damaged = LivePageStore(directory: damagedRoot, board: board, memory: nil)
        try require(damaged.isDamaged && damaged.pages().isEmpty, "damaged file opens empty")
        do { _ = try damaged.openNote(title: "x", markdown: "y", byDarvis: false); throw CheckError.failed("damaged store accepted a write") } catch is LivePageError {}
        try require(try Data(contentsOf: damagedFile) == Data("{not json".utf8), "damaged file never overwritten")
        print("PASS LP-store file rules, reuse, failed refresh")

        try await livePageGroupRows()
        try await livePagePersonalRows(root: root.appendingPathComponent("personal"), board: board)
        try await livePageReviewRows(root: root.appendingPathComponent("review"), board: board)
        try await MainActor.run { try livePageParentRows(root: root.appendingPathComponent("parent")) }
        try await livePagePersonalGapRows(root: root.appendingPathComponent("gaps"), board: board)
        try await livePageRecallTimeRows(root: root.appendingPathComponent("recall-time"), board: board)
        try livePageToolRows(store: store)
        try await livePageHostCallRows(store: store)
        try await livePagePhoneSecretRows(root: root.appendingPathComponent("phone-secret"), board: board)
        try await livePageGuestRows(root: root.appendingPathComponent("guest"))
    }

    static func livePageGroupRows() async throws {
        let zone = TimeZone(identifier: "Asia/Seoul")!
        let now = ISO8601DateFormatter().date(from: "2026-11-06T03:00:00Z")!
        var cards = [DasksCard(id: "darvis.t-turn", title: "차례", status: "blocked-on-user", needsUser: "골라 주세요"),
                     DasksCard(id: "darvis.t-done-today", title: "오늘", status: "done", updated: "2026-11-05T16:30:00Z"),
                     DasksCard(id: "darvis.t-done-old", title: "어제", status: "done", updated: "2026-11-05T14:00:00Z"),
                     DasksCard(id: "darvis.t-cancel", title: "취소", status: "cancelled"),
                     DasksCard(id: "darvis.t-spec", title: "스펙", status: "spec"),
                     DasksCard(id: "everest.t-other", title: "남의 카드", status: "doing")]
        cards += (0..<45).map { DasksCard(id: "darvis.t-todo-\($0)", title: "할 일 \($0)", status: "todo") }
        let blocks = LivePageBoard.boardBlocks(cards, now: now, zone: zone)
        func text(_ key: String) -> String { blocks.first { $0.key == key }.map(LivePage.markdown(of:)) ?? "" }
        try require(text("board:waiting").contains("darvis.t-turn") && !text("board:blocked").contains("darvis.t-turn"), "a turn is listed only under Alex 차례")
        try require(text("board:done-today").contains("darvis.t-done-today") && !blocks.map(LivePage.markdown(of:)).joined().contains("darvis.t-done-old"),
                    "done today in the Mac's zone; older done left out")
        try require(!blocks.map(LivePage.markdown(of:)).joined().contains("darvis.t-cancel"), "cancelled left out")
        try require(!blocks.map(LivePage.markdown(of:)).joined().contains("everest.t-other"), "other projects never reach a page")
        try require(text("board:other").contains("darvis.t-spec"), "other statuses under 기타")
        try require(text("board:todo").contains("+5 more") && text("board:todo").components(separatedBy: "\n- ").count == 41, "40 per group, then +N more")
        let waiting = LivePageBoard.waitingBlocks(DasksTurns.turns(cards))
        try require(waiting.map(\.key) == ["waiting:darvis.t-turn"], "waiting page: darvis turns only")
        try require(LivePageBoard.waitingBlocks([]).first?.key == "waiting:none", "nothing waiting is a page that says so")
        print("PASS LP-board groups")
    }

    static func livePagePersonalRows(root: URL, board: LivePageBoard) async throws {
        let store = LivePageStore(directory: root, board: board, memory: OneMemoryPages(run: FakeOneMCP().run))
        let before = try store.openNote(title: "회의 메모", markdown: "내용", byDarvis: true)
        let alex = try store.openNote(title: "Alex가 쓴 메모", markdown: "직접", byDarvis: false)
        try store.notePersonalRecall()
        let after = try store.openNote(title: "뒤에 쓴 메모", markdown: "eve 사실", byDarvis: true)
        try require(store.page(before.id)?.blocks.allSatisfy(\.personal) == true && store.page(before.id)?.titlePersonal == true,
                    "a block Darvis wrote before the personal hit in the window is marked")
        try require(store.page(after.id)?.blocks.allSatisfy(\.personal) == true, "a block Darvis writes after a personal hit is marked")
        try require(store.page(alex.id)?.blocks.contains(where: \.personal) == false, "Alex's own text is not marked")
        let refused = await store.saveResult(after.id)
        try require(refused.isRefused, "personal page refused (\(refused.line))")
        _ = try store.edit(after.id, key: store.page(after.id)!.blocks[0].key, content: .markdown("Alex가 고침"))
        try require(store.page(after.id)?.blocks[0].personal == true, "a personal block Alex edits stays personal")
        let saved = await store.saveResult(alex.id)
        try require(saved.kind == .saved && store.page(alex.id)?.saved?.record == "live-page-" + alex.id, "Alex's note saves (\(saved.line))")
        print("PASS LP-personal marks")
    }

    static func livePageToolRows(store: LivePageStore) throws {
        let tools = ConversationTools(pages: store)
        try require(tools.lunaDefinitions.contains { $0["name"] as? String == "live_page" }, "live_page offered with a page store")
        try require(!ConversationTools().lunaDefinitions.contains { $0["name"] as? String == "live_page" }, "no live_page without a store")
        func call(_ action: String, target: String = "", card: String = "", title: String = "", markdown: String = "", page: String = "") throws -> ConversationToolCall {
            try ConversationTools.parse("live_page", arguments: ["action": action, "target": target, "card": card, "title": title, "markdown": markdown, "page": page])
        }
        try require(try call("open", target: "board") == .livePage(.open(.board)), "show the Darvis board → open board")
        try require(try call("open", target: "waiting") == .livePage(.open(.waiting)), "what's waiting → open waiting")
        try require(try call("open", target: "card", card: "darvis.t-one") == .livePage(.open(.card("darvis.t-one"))), "card page")
        try require(try call("open", target: "note", title: "t", markdown: "a\nb") == .livePage(.open(.note(title: "t", markdown: "a\nb"))), "note")
        try require(try call("save") == .livePage(.save("")), "save")
        try require(try call("reopen", page: "live-page-x") == .livePage(.reopen("live-page-x", replace: false)), "reopen")
        try require(try call("list") == .livePage(.list), "list")
        try require(try call("refresh", page: "p") == .livePage(.refresh("p")), "refresh")
        for bad in [["action": "open", "target": "note", "card": "", "title": "", "markdown": "", "page": ""],
                    ["action": "delete", "target": "", "card": "", "title": "", "markdown": "", "page": ""],
                    ["action": "open", "target": "board", "card": "", "title": "", "markdown": "", "page": "", "extra": "x"]] {
            do { _ = try ConversationTools.parse("live_page", arguments: bad); throw CheckError.failed("bad live_page accepted: \(bad)") } catch is DarvisError {}
        }
        print("PASS LP-tool actions")
    }

    static func livePageHostCallRows(store: LivePageStore) async throws {
        for call in [HostCall.pageList, .pageRead(id: "abc")] {
            let data = try JSONEncoder().encode(call)
            let back = try JSONDecoder().decode(HostCall.self, from: data)
            try require(try JSONEncoder().encode(back) == data, "HostCall \(call) round-trips")
        }
        let page = store.pages()[0]
        guard case .pages(let list) = try JSONDecoder().decode(HostReply.self, from: try JSONEncoder().encode(HostReply.pages([LivePageSummary(page)]))),
              list == [LivePageSummary(page)],
              case .page(let back) = try JSONDecoder().decode(HostReply.self, from: try JSONEncoder().encode(HostReply.page(page))), back == page else {
            throw CheckError.failed("HostReply pages / page round-trip")
        }
        HostPages.bind(store)
        defer { HostPages.bind(nil) }
        let hostDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("lp-host-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: hostDirectory) }
        let client = HostClient(store: try TaskStore(directory: hostDirectory), codexExecutable: nil, allowedProjects: [], approvalDirectory: hostDirectory)
        func ask(_ call: HostCall) async throws -> HostReply {
            try JSONDecoder().decode(HostReply.self, from: try await HostRPC.handle(try JSONEncoder().encode(call), client: client))
        }
        guard case .info(let info) = try await ask(.info), info.supportsPages == true else { throw CheckError.failed("info says supportsPages") }
        guard case .pages(let list) = try await ask(.pageList), Set(list.map(\.id)) == Set(store.pages().map(\.id)) else {
            throw CheckError.failed("the Mac side lists the store's pages")
        }
        guard case .page(let read) = try await ask(.pageRead(id: page.id)), read == store.page(page.id) else { throw CheckError.failed("page read") }
        guard case .failure = try await ask(.pageRead(id: "../etc")) else { throw CheckError.failed("bad page id answered") }
        HostPages.bind(nil)
        guard case .info(let none) = try await ask(.info), none.supportsPages == nil, case .failure = try await ask(.pageList) else {
            throw CheckError.failed("unbound: no supportsPages, list refused")
        }
        print("PASS LP-HostCall page calls")
    }

    static func livePagePhoneSecretRows(root: URL, board: LivePageBoard) async throws {
        let token = ["ya29", "livepage", "phoneleak"].joined()
        let leak = "https://cb.example.com/done?" + ["access", "_token="].joined() + token
        let store = LivePageStore(directory: root, board: board, memory: nil)
        let now = Date()
        let secret = LivePage(title: "콜백 " + leak, kind: .note, blocks: [
            LiveBlock(key: "alex:\(UUID().uuidString)", content: .markdown("붙여 넣은 주소 " + leak)),
            LiveBlock(key: "alex:\(UUID().uuidString)", content: .table(header: ["이름", "값"], rows: [["주소", leak]])),
            LiveBlock(key: "alex:\(UUID().uuidString)", content: .checklist([LiveCheckItem(text: "열기 " + leak, checked: false)])),
            LiveBlock(key: "alex:\(UUID().uuidString)", content: .status(label: "상태", value: leak)),
        ], created: now, updated: now, refreshError: "실패 " + leak, refreshErrorAt: now,
           saved: LivePageSaved(doc: "doc-1", record: "rec-1", hash: "h", at: now), saveNote: "메모 " + leak)
        try store.insert(secret)
        let plain = try store.openNote(title: "평범한 메모", markdown: "보통 내용", byDarvis: false)
        HostPages.bind(store)
        defer { HostPages.bind(nil) }
        let hostDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("lp-secret-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: hostDirectory) }
        let client = HostClient(store: try TaskStore(directory: hostDirectory), codexExecutable: nil, allowedProjects: [], approvalDirectory: hostDirectory)
        func ask(_ call: HostCall) async throws -> (HostReply, Data) {
            let data = try await HostRPC.handle(try JSONEncoder().encode(call), client: client)
            return (try JSONDecoder().decode(HostReply.self, from: data), data)
        }
        let hidden = SecretText.Strict.hiddenLine
        let (listReply, listData) = try await ask(.pageList)
        guard case .pages(let list) = listReply else { throw CheckError.failed("phone page list answered") }
        try require(String(decoding: listData, as: UTF8.self).range(of: token) == nil, "phone page list never carries the token")
        try require(list.first { $0.id == secret.id }?.title == hidden, "a tripping title is the hidden line in the list")
        try require(list.first { $0.id == plain.id }?.title == plain.title, "a harmless title stays exact in the list")
        let (readReply, readData) = try await ask(.pageRead(id: secret.id))
        guard case .page(let read) = readReply else { throw CheckError.failed("phone page read answered") }
        try require(String(decoding: readData, as: UTF8.self).range(of: token) == nil, "phone page read never carries the token")
        let strings = [read.title, read.refreshError, read.saveNote] + read.blocks.flatMap { block -> [String?] in
            switch block.content {
            case .markdown(let text): [text]
            case .table(_, let rows): rows.flatMap { $0 }.filter { $0 != "주소" }
            case .checklist(let items): items.map(\.text)
            case .status(_, let value): [value]
            }
        }
        try require(strings.allSatisfy { $0 == hidden }, "title, every tripping block string, refresh error and save note are the hidden line")
        try require(read.id == secret.id && read.kind == secret.kind && read.blocks.map(\.key) == secret.blocks.map(\.key)
                        && read.updated == secret.updated, "id, kind, block keys and dates stay as stored")
        try require(store.page(secret.id) == secret, "the Mac store keeps the original strings")
        guard case (.page(let plainRead), _) = try await ask(.pageRead(id: plain.id)), plainRead == store.page(plain.id) else {
            throw CheckError.failed("a harmless page read equals the stored page")
        }
        print("PASS LP-phone secret gate")
    }

    static func livePageGuestRows(root: URL) async throws {
        DarvisProfile.setGuestForTesting(true)
        defer { DarvisProfile.setGuestForTesting(false) }
        let store = LivePageStore(directory: root, board: fakeBoard({ [] }), memory: OneMemoryPages(run: FakeOneMCP().run))
        do { _ = try await store.open(.dasksBoard); throw CheckError.failed("guest opened a board page") } catch is LivePageError {}
        do { _ = try store.openNote(title: "x", markdown: "y", byDarvis: false); throw CheckError.failed("guest made a note page") } catch is LivePageError {}
        HostPages.bind(store)
        try require(HostPages.bound == nil, "a guest build binds no page store (supportsPages stays nil)")
        print("PASS LP-guest no pages")
    }
}

extension SelfTest {
    static func livePageReviewRows(root: URL, board: LivePageBoard) async throws {
        let fake = FakeOneMCP()
        let store = LivePageStore(directory: root, board: board, memory: OneMemoryPages(run: fake.run))
        let note = try store.openNote(title: "t", markdown: "a\n", byDarvis: false)
        let first = await store.saveResult(note.id)
        let second = await store.saveResult(note.id)
        try require(first.kind == .saved && second.kind == .saved, "R3 note ending in a newline saves twice (\(second.line))")
        let list = try store.openNote(title: "list", markdown: "- parent\n- child", byDarvis: false)
        let listFake = FakeOneMCP()
        let listStore = LivePageStore(directory: root.appendingPathComponent("r1"), board: board, memory: OneMemoryPages(run: listFake.run))
        try listStore.insert(list)
        guard let saved = await listStore.saveResult(list.id).saved, var record = listFake.created else { throw CheckError.failed("R1 setup save") }
        record["body"] = record["body"]!.replacingOccurrences(of: "- child", with: "  - child")
        let moved = FakeOneMCP(record: record)
        let refused = await OneMemoryPages(run: moved.run).save(listStore.page(list.id)!, last: saved)
        try require(refused.isRefused && moved.writes == 0, "R1 a re-indented body is not overwritten (\(refused.line))")
        let tools = ConversationTools(pages: store)
        try await require(tools.approval(for: .livePage(.reopen("live-page-x", replace: true))) != nil, "R2 reopen_replace needs the on-screen confirmation")
        try await require(tools.approval(for: .livePage(.reopen("live-page-x", replace: false))) == nil, "R2 plain reopen asks nothing")
        try await MainActor.run {
            let model = LivePagesModel(service: store)
            try require(model.selectedID != nil && store.pageOnScreen == nil, "R4 no page on screen before the window shows")
            model.appeared()
            try require(store.pageOnScreen == model.selectedID, "R4 shown window: its page is on screen")
            model.disappeared()
            try require(store.pageOnScreen == nil, "R4 closed window: nothing on screen")
        }
        print("PASS LP-review R1-R4")
    }

    @MainActor static func livePageParentRows(root: URL) throws {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.accessory)
        let store = LivePageStore(directory: root, memory: nil)
        let page = try store.openNote(title: "통화 중 페이지", markdown: "내용", byDarvis: false)
        func testWindow() -> NSWindow {
            let made = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 900, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            made.isReleasedWhenClosed = false
            made.makeKeyAndOrderFront(nil)
            return made
        }
        func shown(_ controller: LivePagesWindowController) -> Bool {
            controller.isOpen && store.pageOnScreen == page.id && controller.model.refreshes
        }
        func gone(_ controller: LivePagesWindowController) -> Bool {
            !controller.isOpen && store.pageOnScreen == nil && !controller.model.refreshes
        }

        do {
            let parent = testWindow(), controller = LivePagesWindowController(service: store)
            controller.show(pageID: page.id, over: parent)
            try require(shown(controller), "LP-parent-hide setup: page shown over the call window")
            parent.orderOut(nil)
            try require(store.pageOnScreen == nil, "LP-parent-hide pageOnScreen still \(store.pageOnScreen ?? "nil") after the parent hid")
            try require(!controller.isOpen && !controller.model.refreshes, "LP-parent-hide page window closed, refresh stopped")
            parent.makeKeyAndOrderFront(nil)
            try require(!controller.isOpen, "LP-parent-hide old page window does not come back with the next call")
            parent.close(); controller.close()
        }
        print("PASS LP-parent-hide")

        do {
            let parent = testWindow(), controller = LivePagesWindowController(service: store)
            controller.show(pageID: page.id, over: parent)
            try require(shown(controller), "LP-parent-close setup: page shown over the chat window")
            parent.close()
            try require(gone(controller), "LP-parent-close page window closed with its parent (pageOnScreen \(store.pageOnScreen ?? "nil"))")
        }
        print("PASS LP-parent-close")

        do {
            let other = testWindow(), controller = LivePagesWindowController(service: store)
            controller.show(pageID: page.id, over: nil)
            other.orderOut(nil); other.close()
            try require(shown(controller), "LP-parent-other (a) a stand-alone page stays open when another window closes")
            controller.close()
        }
        do {
            let parentA = testWindow(), parentB = testWindow(), controller = LivePagesWindowController(service: store)
            controller.show(pageID: page.id, over: parentA)
            controller.show(pageID: page.id, over: parentB)
            parentA.orderOut(nil)
            try require(controller.isOpen && store.pageOnScreen == page.id, "LP-parent-other (b) a moved page stays open when the old parent hides")
            parentA.close(); parentB.close(); controller.close()
        }
        do {
            let parent = testWindow(), controller = LivePagesWindowController(service: store)
            controller.show(pageID: page.id, over: parent)
            parent.orderOut(nil)
            parent.makeKeyAndOrderFront(nil)
            controller.show(pageID: page.id, over: parent)
            try require(controller.isOpen && store.pageOnScreen == page.id, "LP-parent-other (c) re-shown page is back on screen")
            parent.orderOut(nil)
            try require(!controller.isOpen, "LP-parent-other (c) a second hang-up closes it again")
            parent.close(); controller.close()
        }
        print("PASS LP-parent-other")
    }

    static func livePagePersonalGapRows(root: URL, board: LivePageBoard) async throws {
        let store = LivePageStore(directory: root.appendingPathComponent("pin"), board: board, memory: OneMemoryPages(run: FakeOneMCP().run))
        let shown = try store.openNote(title: "보이는 페이지", markdown: "a", byDarvis: false)
        let other = try store.openNote(title: "다른 페이지", markdown: "b", byDarvis: false)
        let tools = ConversationTools(pages: store)
        store.setOnScreen(shown.id)
        let pinned = try tools.pinned(.livePage(.reopen("", replace: true)))
        store.setOnScreen(other.id)
        try require(pinned == .livePage(.reopen(shown.id, replace: true)), "reopen_replace names the page on screen when it asks")
        try await require((tools.approval(for: pinned)?.command ?? "").contains(shown.id), "the confirmation names that page")
        store.setOnScreen(nil)
        do { _ = try tools.pinned(.livePage(.reopen("", replace: true))); throw CheckError.failed("reopen_replace with no page on screen ran") } catch is DarvisError {}

        let memoryDir = root.appendingPathComponent("facts")
        let memory = ConversationMemory(directory: memoryDir)
        _ = try await memory.remember("동생 생일은 3월 2일")
        let factFake = FakeOneMCP()
        let factStore = LivePageStore(directory: root.appendingPathComponent("fact"), board: board, memory: OneMemoryPages(run: factFake.run))
        _ = try await ConversationTools(memory: memory, pages: factStore).perform(.recall("생일"))
        let note = try factStore.openNote(title: "생일 정리", markdown: "3월 2일", byDarvis: true)
        try require(factStore.page(note.id)?.blocks.allSatisfy(\.personal) == true, "a local fact hit marks Darvis's next note personal")
        let factSave = await factStore.saveResult(note.id)
        try require(factSave.isRefused && factFake.writes == 0, "that note is not saved (\(factSave.line))")

        let full = LockedValue(false)
        let diskFake = FakeOneMCP()
        let diskStore = LivePageStore(directory: root.appendingPathComponent("disk"), board: board, memory: OneMemoryPages(run: diskFake.run),
                                      writer: { data, url in
                                          if full.value { throw CocoaError(.fileWriteOutOfSpace) }
                                          try ProtectedFile.replace(url, with: data, protectionClass: ProtectedFile.untilFirstUnlock)
                                      })
        let written = try diskStore.openNote(title: "메모", markdown: "Darvis가 씀", byDarvis: true)
        full.value = true
        do { try diskStore.notePersonalRecall(); throw CheckError.failed("a recall time that could not be stored was reported as stored") } catch is LivePageError {}
        try require(diskStore.page(written.id)?.blocks.contains(where: \.personal) == false, "setup: the mark did not reach the file")
        let diskHeld = await diskStore.saveResult(written.id)
        try require(diskHeld.isRefused && diskFake.calls.isEmpty, "nothing is saved while the page file cannot be written (\(diskHeld.line))")
        full.value = false
        let diskSave = await diskStore.saveResult(written.id)
        try require(diskSave.kind == .saved && diskFake.writes == 1, "a note whose recall was withheld saves once the disk has room (\(diskSave.line))")

        let clock = LockedValue(Date(timeIntervalSince1970: 1_800_000_000))
        let windowDir = root.appendingPathComponent("window")
        let windowStore = LivePageStore(directory: windowDir, board: board, memory: OneMemoryPages(run: FakeOneMCP().run), now: { clock.value })
        let killed = try windowStore.openNote(title: "메모", markdown: "창이 닫히기 전 종료", byDarvis: true)
        let alexNote = try windowStore.openNote(title: "메모", markdown: "Alex가 씀", byDarvis: false)
        let killedFake = FakeOneMCP()
        let afterKill = LivePageStore(directory: windowDir, board: board, memory: OneMemoryPages(run: killedFake.run), now: { clock.value })
        let killedSave = await afterKill.saveResult(killed.id)
        try require(killedSave.kind == .saved && killedFake.writes == 1, "a note restarted inside its window, no recall, saves (\(killedSave.line))")
        let alexSave = await LivePageStore(directory: windowDir, board: board, memory: OneMemoryPages(run: FakeOneMCP().run), now: { clock.value }).saveResult(alexNote.id)
        try require(!alexSave.isRefused, "Alex's own note is not held back (\(alexSave.line))")

        let settled = try windowStore.openNote(title: "메모", markdown: "창이 닫힌 뒤 재시작", byDarvis: true)
        clock.value = clock.value.addingTimeInterval(LivePageStore.personalWindow + 1)
        await windowStore.tick()
        let settledFake = FakeOneMCP()
        let afterSettle = LivePageStore(directory: windowDir, board: board, memory: OneMemoryPages(run: settledFake.run), now: { clock.value })
        let settledSave = await afterSettle.saveResult(settled.id)
        try require(!settledSave.isRefused, "a note whose window closed saves after a restart (\(settledSave.line))")

        let carriedDir = root.appendingPathComponent("carried")
        let carriedFirst = LivePageStore(directory: carriedDir, board: board, memory: nil, now: { clock.value })
        let carried = try carriedFirst.openNote(title: "메모", markdown: "재시작 전에 씀", byDarvis: true)
        let carriedFake = FakeOneMCP()
        let carriedNext = LivePageStore(directory: carriedDir, board: board, memory: OneMemoryPages(run: carriedFake.run), now: { clock.value })
        try carriedNext.notePersonalRecall()
        try require(carriedNext.page(carried.id)?.blocks.allSatisfy(\.personal) == true, "a recall after the restart marks the note inside its window")
        let carriedSave = await carriedNext.saveResult(carried.id)
        try require(carriedSave.isRefused && carriedFake.writes == 0, "that note is not saved (\(carriedSave.line))")

        clock.value = clock.value.addingTimeInterval(LivePageStore.personalWindow + 1)
        let laterStore = LivePageStore(directory: carriedDir, board: board, memory: nil, now: { clock.value })
        let later = try laterStore.openNote(title: "메모", markdown: "창 밖에서 씀", byDarvis: true)
        let laterFake = FakeOneMCP()
        let laterSave = await LivePageStore(directory: carriedDir, board: board, memory: OneMemoryPages(run: laterFake.run), now: { clock.value }).saveResult(later.id)
        try require(laterSave.kind == .saved, "after a recall that was marked, a later note restarts and saves (\(laterSave.line))")

        let heldFake = FakeOneMCP()
        let heldStore = LockedValue<LivePageStore?>(nil)
        let heldArmed = LockedValue(true)
        let heldRun: ChildProcess.Run = { command, timeout in
            if heldArmed.value {
                heldArmed.value = false
                try? heldStore.value?.notePersonalRecall()
            }
            return await heldFake.run(command, timeout)
        }
        heldStore.value = LivePageStore(directory: root.appendingPathComponent("held"), board: board, memory: OneMemoryPages(run: heldRun))
        let heldNote = try heldStore.value!.openNote(title: "메모", markdown: "저장 중", byDarvis: true)
        let heldSave = await heldStore.value!.saveResult(heldNote.id)
        try require(heldSave.isRefused && heldFake.writes == 0, "a recall finishing during a save stops the write (writes \(heldFake.writes), \(heldSave.line))")
        try require(heldStore.value?.page(heldNote.id)?.saved == nil, "that note has no saved place")

        let oldDir = root.appendingPathComponent("old-file")
        try FileManager.default.createDirectory(at: oldDir, withIntermediateDirectories: true)
        let oldStamp = Date(timeIntervalSince1970: 1_800_000_000)
        let oldNote = LivePage(title: "메모", kind: .note, blocks: [LiveBlock(key: "darvis:old", content: .markdown("Darvis가 씀"))], created: oldStamp, updated: oldStamp)
        let oldAlex = LivePage(title: "메모", kind: .note, blocks: [LiveBlock(key: "alex:old", content: .markdown("Alex가 씀"), edited: true, added: true)], created: oldStamp, updated: oldStamp)
        struct OldFile: Encodable { var version = 1; var pages: [LivePage] }
        try LivePage.encoder.encode(OldFile(pages: [oldNote, oldAlex])).write(to: oldDir.appendingPathComponent(LivePageStore.fileName))
        let oldFake = FakeOneMCP()
        let oldStore = LivePageStore(directory: oldDir, board: board, memory: OneMemoryPages(run: oldFake.run))
        let oldSave = await oldStore.saveResult(oldNote.id)
        try require(oldSave.isRefused && oldFake.writes == 0 && oldFake.calls.isEmpty, "a Darvis note in a file without the recall time is not saved (\(oldSave.line))")
        let oldAlexSave = await oldStore.saveResult(oldAlex.id)
        try require(!oldAlexSave.isRefused, "Alex's note in that file saves (\(oldAlexSave.line))")

        let raceStore = LockedValue<LivePageStore?>(nil)
        let armed = LockedValue(true)
        let recalled = DispatchSemaphore(value: 0)
        raceStore.value = LivePageStore(directory: root.appendingPathComponent("race"), board: board, memory: nil,
                                        writer: { data, url in
                                            if armed.value {
                                                armed.value = false
                                                let store = raceStore.value
                                                Thread.detachNewThread { try? store?.notePersonalRecall(); recalled.signal() }
                                                Thread.sleep(forTimeInterval: 0.05)
                                            }
                                            try ProtectedFile.replace(url, with: data, protectionClass: ProtectedFile.untilFirstUnlock)
                                        })
        let raced = try raceStore.value!.openNote(title: "메모", markdown: "경합", byDarvis: true)
        recalled.wait()
        try require(raceStore.value?.page(raced.id)?.blocks.allSatisfy(\.personal) == true, "a recall landing during the note's write marks it")
        print("PASS LP-personal gaps")
    }
}

extension SelfTest {
    static func livePageRecallTimeRows(root: URL, board: LivePageBoard) async throws {
        let window = LivePageStore.personalWindow
        let clock = LockedValue(Date(timeIntervalSince1970: 1_900_000_000))
        func store(_ dir: URL, _ fake: FakeOneMCP? = nil) -> LivePageStore {
            LivePageStore(directory: dir, board: board, memory: fake.map { OneMemoryPages(run: $0.run) }, now: { clock.value })
        }

        let aDir = root.appendingPathComponent("a")
        let aNote = try store(aDir).openNote(title: "메모", markdown: "Darvis가 씀", byDarvis: true)
        clock.value = clock.value.addingTimeInterval(5 * 60)
        let aFake = FakeOneMCP()
        let aStore = store(aDir, aFake)
        clock.value = clock.value.addingTimeInterval(window)
        await aStore.tick()
        let aSave = await aStore.saveResult(aNote.id)
        try require(aSave.kind == .saved && aFake.writes == 1, "(a) restart inside the window, no recall: after the window the note saves (\(aSave.line))")

        let bDir = root.appendingPathComponent("b")
        let bNote = try store(bDir).openNote(title: "메모", markdown: "Darvis가 씀", byDarvis: true)
        clock.value = clock.value.addingTimeInterval(5 * 60)
        let bFake = FakeOneMCP()
        let bStore = store(bDir, bFake)
        try? bStore.notePersonalRecall()
        try require(bStore.page(bNote.id)?.blocks.allSatisfy(\.personal) == true && bStore.page(bNote.id)?.titlePersonal == true,
                    "(b) a recall after the restart marks the note and its title")
        try require(store(bDir).page(bNote.id)?.blocks.allSatisfy(\.personal) == true, "(b) the mark is in the file")
        let bSave = await bStore.saveResult(bNote.id)
        try require(bSave.isRefused && bFake.writes == 0, "(b) that note's save is refused (\(bSave.line))")

        let cDir = root.appendingPathComponent("c")
        let memory = ConversationMemory(directory: root.appendingPathComponent("c-facts"))
        _ = try await memory.remember("동생 생일은 3월 2일")
        let cFake = FakeOneMCP()
        let cStore = store(cDir, cFake)
        let cBefore = try cStore.openNote(title: "메모", markdown: "회의 정리", byDarvis: true)
        let tools = ConversationTools(memory: memory,
                                      estateRecall: { _ in [EstateRecallHit(title: "가족", text: "생일 파티는 토요일", since: "")] },
                                      workRecall: { _ in [WorkRecallHit(doc: "darvis-memory", title: "생일 알림 카드", text: "생일 알림 기능", at: "2026-11-01")] },
                                      pages: cStore)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: cDir.path)
        let cAnswer = try await tools.perform(.recall("생일"))
        let withheld = cAnswer.components(separatedBy: "\n").filter { $0.contains("개인 기억") }
        try require(!cAnswer.contains("3월 2일") && !cAnswer.contains("토요일"), "(c) personal hits (fact, estate) left out (\(cAnswer))")
        try require(withheld.count == 1, "(c) one Korean line says they were left out (\(cAnswer))")
        try require(cAnswer.contains("생일 알림 기능"), "(c) work hits still shown (\(cAnswer))")
        do { _ = try cStore.openNote(title: "생일", markdown: "정리", byDarvis: true); throw CheckError.failed("(c) a note written while the file is not writable was kept") }
        catch is LivePageError {}
        let cHeld = await cStore.saveResult(cBefore.id)
        try require(cHeld.isRefused && cFake.writes == 0, "(c) no note is saved while the page file cannot be written (\(cHeld.line))")
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cDir.path)
        try require(cStore.page(cBefore.id)?.blocks.contains(where: \.personal) == false, "(c) setup: no mark, nothing personal reached the note")
        let cLater = await cStore.saveResult(cBefore.id)
        try require(cLater.kind == .saved && cFake.writes == 1, "(c) once the folder is writable the note saves in the same run (\(cLater.line))")

        let dDir = root.appendingPathComponent("d")
        try fm.createDirectory(at: dDir, withIntermediateDirectories: true)
        let stamp = Date(timeIntervalSince1970: 1_800_000_000)
        let dDarvis = LivePage(title: "Darvis 제목", kind: .note, blocks: [LiveBlock(key: "darvis:old", content: .markdown("Darvis가 씀"))], created: stamp, updated: stamp)
        let dAlex = LivePage(title: "Alex 제목", kind: .note, blocks: [LiveBlock(key: "alex:old", content: .markdown("Alex가 씀"), edited: true, added: true)],
                              created: stamp, updated: stamp)
        struct DraftFile: Encodable { var version = 1; var pages: [LivePage]; var unsettled: [String]; var written: [String: Date] }
        try LivePage.encoder.encode(DraftFile(pages: [dDarvis, dAlex], unsettled: [], written: [:])).write(to: dDir.appendingPathComponent(LivePageStore.fileName))
        let dFake = FakeOneMCP()
        let dStore = store(dDir, dFake)
        _ = try dStore.openNote(title: "새 메모", markdown: "x", byDarvis: false)
        struct Stored: Decodable { var pages: [LivePage] }
        let onDisk = try JSONDecoder().decode(Stored.self, from: Data(contentsOf: dStore.file)).pages
        let darvisOnDisk = onDisk.first { $0.id == dDarvis.id }, alexOnDisk = onDisk.first { $0.id == dAlex.id }
        try require(darvisOnDisk?.blocks.allSatisfy(\.personal) == true && darvisOnDisk?.titlePersonal == true,
                    "(d) the first write marks every darvis: block and its title personal")
        try require(alexOnDisk?.blocks.contains(where: \.personal) == false && alexOnDisk?.titlePersonal == false, "(d) Alex's note is not marked")
        let dSave = await dStore.saveResult(dDarvis.id)
        try require(dSave.isRefused && dFake.writes == 0, "(d) the Darvis note is not saved (\(dSave.line))")
        let dAlexSave = await dStore.saveResult(dAlex.id)
        try require(dAlexSave.kind == .saved, "(d) Alex's note saves (\(dAlexSave.line))")

        for stale in [false, true] {
            let eFake = FakeOneMCP(writeErrors: stale ? ["E_STALE"] : [])
            let eStore = LockedValue<LivePageStore?>(nil)
            let states = LockedValue(0)
            let recallAt = stale ? 2 : 1
            let held: ChildProcess.Run = { command, timeout in
                if String(decoding: command.input, as: UTF8.self).contains(#""name":"state""#) {
                    states.value += 1
                    if states.value == recallAt { try? eStore.value?.notePersonalRecall() }
                }
                return await eFake.run(command, timeout)
            }
            eStore.value = LivePageStore(directory: root.appendingPathComponent("e-\(stale)"), board: board, memory: OneMemoryPages(run: held), now: { clock.value })
            let eNote = try eStore.value!.openNote(title: "메모", markdown: "저장 중", byDarvis: true)
            let before = eStore.value!.page(eNote.id)?.saved
            let eSave = await eStore.value!.saveResult(eNote.id)
            let sentAfterRecall = eFake.calls.split(separator: "state", omittingEmptySubsequences: false).last?.filter { $0 == "create" || $0 == "patch" } ?? []
            try require(states.value == recallAt && eSave.isRefused, "(e) \(stale ? "E_STALE retry" : "first try"): the save is refused (\(eSave.line))")
            try require(sentAfterRecall.isEmpty && eFake.created == nil, "(e) \(stale ? "E_STALE retry" : "first try"): zero create/patch after the recall (\(eFake.calls))")
            try require(eStore.value!.page(eNote.id)?.saved == before && before == nil, "(e) the page's saved state is unchanged")
        }
        print("PASS LP-recall time (a)-(e)")
    }
}

final class LockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
