import Foundation
import Network
import DarvisCore
import DarvisUI

@MainActor func dasksLiveCheck() async throws {
    let board = URL(string: "http://live.board.test:4747")!
    let liveTasksJSON = #"""
    {"tasks":[
     {"id":"darvis.t-live-1","title":"Live 1","title_ko":"실시간 창 붙이기","status":"doing","now":"테스트 돌리는 중","now_state":"active","claimed_by":"wake:macbook:123","version":4,"updated":"2026-11-24T13:10:00Z"},
     {"id":"dasks.t-live-2","title":"Live 2","status":"doing","now":"코드 읽는 중","claimed_by":"wake:studio:456","version":2,"updated":"2026-11-24T13:20:00Z"},
     {"id":"shared.t-todo","title":"Todo","status":"todo","version":1}
    ]}
    """#
    let liveWindowJSON = #"""
    {"card":"darvis.t-live-1","seq":3,"updated_at":"2026-11-24T13:11:00Z","run_id":"r1","actor":"wake:macbook:123","phase":"testing",
     "steps":[{"seq":1,"at":"2026-11-24T13:10:10Z","kind":"tool","text":"Read DasksTurns.swift"},{"seq":2,"at":"2026-11-24T13:10:40Z","kind":"test","text":"swift build ok"}],
     "files":[{"path":"src/Sources/DarvisCore/DasksLive.swift","status":"A","added":188,"deleted":0}],
     "diff":"diff --git a/src/Sources/DarvisCore/DasksLive.swift b/src/Sources/DarvisCore/DasksLive.swift\n+struct DasksLiveWindow {}",
     "diff_truncated":false}
    """#
    let statsJSON = #"""
    {"limits":{"updated":"2026-11-24T13:00:00Z","stale":false,"rows":[
     {"tool":"claude","acct":"a","label":"Main","used_7d":0.97,"state":"capped"},
     {"tool":"claude","acct":"b","label":"Sub","used_7d":0.42,"state":"ok"},
     {"tool":"codex","acct":"c","label":"Codex","used_7d":0.18,"state":"ok"}
    ]}}
    """#

    let cards = try DasksTurns.decodeBoard(Data(liveTasksJSON.utf8))
    let doing = DasksTurns.doingCards(cards)
    guard doing.map(\.id) == ["dasks.t-live-2", "darvis.t-live-1"] else {
        throw CheckError.failed("dasks live: doing order mismatch \(doing.map(\.id))")
    }
    guard doing[1].title == "실시간 창 붙이기" && doing[1].now == "테스트 돌리는 중" && doing[1].claimedBy == "wake:macbook:123" else {
        throw CheckError.failed("dasks live: doing card fields mismatch \(doing[1])")
    }

    let window = try JSONDecoder().decode(DasksLiveWindow.self, from: Data(liveWindowJSON.utf8))
    guard window.hasData && window.phaseLabel == "테스트 중" && window.steps.count == 2 && window.files.count == 1 else {
        throw CheckError.failed("dasks live: live window decode mismatch \(window)")
    }

    let quota = try DasksQuotaSummary.decodeStats(Data(statsJSON.utf8))
    guard quota.compactLine == "Claude Sub 42%" else {
        throw CheckError.failed("dasks live: expected active non-capped Claude quota, got \(String(describing: quota.compactLine))")
    }

    var parser = DasksSSEParser()
    var parsed: [DasksSSEEvent] = []
    let rawStream = ": keepalive\n\nevent: live\ndata: {\"card\":\"darvis.t-live-1\",\"seq\":3}\n\nevent: change\r\ndata: {\"version\":99}\r\n\r\n"
    for b in rawStream.utf8 {
        if let ev = parser.feed(b) { parsed.append(ev) }
    }
    guard parsed == [.live(card: "darvis.t-live-1", seq: 3), .change(version: 99)] else {
        throw CheckError.failed("dasks live: byte SSE parser mismatch \(parsed)")
    }

    let liveReq = DasksRequests.live(board, card: "darvis.t-live-1")
    guard liveReq.url?.path == "/api/tasks/darvis.t-live-1/live" && !liveReq.httpShouldHandleCookies else {
        throw CheckError.failed("dasks live: live request mismatch")
    }
    let statsReq = DasksRequests.stats(board)
    guard statsReq.url?.path == "/api/stats" && !statsReq.httpShouldHandleCookies else {
        throw CheckError.failed("dasks live: stats request mismatch")
    }

    let sseServer = try await LoopbackLiveBoard(tasksJSON: liveTasksJSON, liveWindowJSON: liveWindowJSON, statsJSON: statsJSON)
    defer { sseServer.stop() }
    let liveClient = DasksBoardClient(board: sseServer.url, passphrases: .memory(nil))
    let model = DasksLiveModel(client: liveClient, pollInterval: .seconds(2), enableSSE: true)
    model.start()
    defer { model.stop() }

    let deadline = ContinuousClock.now + .seconds(20)
    while ContinuousClock.now < deadline {
        if model.sseEventsReceived >= 2 && model.doing.count == 2 && model.windows["darvis.t-live-1"]?.seq == 3 && model.lastDoingReadAt != nil && model.lastQuotaReadAt != nil {
            break
        }
        try await Task.sleep(for: .milliseconds(50))
    }
    guard model.sseEventsReceived >= 2 else {
        throw CheckError.failed("dasks live: real HTTP SSE received \(model.sseEventsReceived) events (expected >= 2) after \(sseServer.eventsRequested) stream requests")
    }
    guard model.doing.count == 2 && model.quota?.compactLine == "Claude Sub 42%" && model.windows["darvis.t-live-1"]?.steps.count == 2 else {
        throw CheckError.failed("dasks live: live model state after SSE mismatch (doing \(model.doing.count), quota \(model.quota?.compactLine ?? "nil"), "
            + "window steps \(model.windows["darvis.t-live-1"]?.steps.count ?? -1), load error \(model.loadError ?? "none"))")
    }

    DarvisProfile.setGuestForTesting(true)
    defer { DarvisProfile.setGuestForTesting(nil) }
    let guestClient = DasksBoardClient(board: board, passphrases: .memory("pw"), transport: { _ in
        throw CheckError.failed("guest build attempted transport")
    })
    do { _ = try await guestClient.doingCards(); throw CheckError.failed("guest build read doingCards") } catch is DasksBoardError {}
    do { _ = try await guestClient.liveWindow(card: "darvis.t-live-1"); throw CheckError.failed("guest build read liveWindow") } catch is DasksBoardError {}
    do { _ = try await guestClient.quotaSummary(); throw CheckError.failed("guest build read quotaSummary") } catch is DasksBoardError {}
}

private final class LoopbackLiveBoard: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "darvis.selftest.live-sse")
    private let streams = OpenStreams()
    let url: URL

    private final class OpenStreams: @unchecked Sendable {
        private let lock = NSLock()
        private var open: [NWConnection] = []
        private var requests = 0
        var count: Int { lock.withLock { requests } }
        func track(_ conn: NWConnection) { lock.withLock { open.append(conn) } }
        func countEvents() { lock.withLock { requests += 1 } }
        func takeAll() -> [NWConnection] { lock.withLock { defer { open = [] }; return open } }
    }

    var eventsRequested: Int { streams.count }

    init(tasksJSON: String, liveWindowJSON: String, statsJSON: String) async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        let queue = self.queue, streams = self.streams
        self.listener = listener
        let routes = ["/api/tasks": tasksJSON, "/api/stats": statsJSON, "/api/tasks/darvis.t-live-1/live": liveWindowJSON]
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            let once = OnceClaim()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let p = listener.port?.rawValue, once.claim() { cont.resume(returning: p) }
                case .failed(let err):
                    if once.claim() { cont.resume(throwing: err) }
                default: break
                }
            }
            listener.newConnectionHandler = { conn in
                streams.track(conn)
                conn.start(queue: queue)
                Self.readHead(conn, Data()) { head in Self.answer(conn, head: head, routes: routes, streams: streams) }
            }
            listener.start(queue: queue)
        }
        self.url = URL(string: "http://127.0.0.1:\(port)")!
    }

    private static func readHead(_ conn: NWConnection, _ sofar: Data, then: @escaping @Sendable (String) -> Void) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, done, error in
            let all = sofar + (data ?? Data())
            if all.range(of: Data("\r\n\r\n".utf8)) != nil || done || error != nil || all.count > 65_536 {
                then(String(decoding: all, as: UTF8.self))
            } else {
                readHead(conn, all, then: then)
            }
        }
    }

    private static func answer(_ conn: NWConnection, head: String, routes: [String: String], streams: OpenStreams) {
        let path = head.split(separator: "\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        if path == "/api/events" {
            streams.countEvents()
            let sse = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nX-Content-Type-Options: nosniff\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
                + "event: live\ndata: {\"card\":\"darvis.t-live-1\",\"seq\":3}\n\n"
                + "event: change\ndata: {\"version\":10}\n\n"
            finish(conn, Data(sse.utf8))
            return
        }
        let body: String
        if let known = routes[path] { body = known }
        else if path.hasPrefix("/api/tasks/") && path.hasSuffix("/live") {
            body = #"{"card":"dasks.t-live-2","seq":0,"steps":[],"files":[],"diff":"","diff_truncated":false}"#
        } else {
            finish(conn, Data("HTTP/1.1 404 Not Found\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}".utf8))
            return
        }
        let payload = Data(body.utf8)
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n"
        finish(conn, Data(head.utf8) + payload)
    }

    private static func finish(_ conn: NWConnection, _ reply: Data) {
        conn.send(content: reply, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in drain(conn) })
    }

    private static func drain(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, done, error in
            if done || error != nil { conn.cancel() } else { drain(conn) }
        }
    }

    func stop() {
        listener.cancel()
        for conn in streams.takeAll() { conn.cancel() }
    }
}
