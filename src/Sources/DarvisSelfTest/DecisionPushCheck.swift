import Foundation
import Darwin
import CryptoKit
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor func decisionPushCheck() async throws {
    let rig = PushRig()
    defer { rig.cleanUp() }
    try await decisionPushPayloadCheck(rig)
    try await decisionPushRegisterCheck(rig)
    try await decisionPushQuietCheck(rig)
    try await decisionPushHoldCheck(rig)
    try await decisionPushOneSenderCheck(rig)
    try await decisionPushAnswerCheck(rig)
    try await decisionPushGuardCheck(rig)
    try await decisionPushOpenCheck(rig)
    try await decisionPushListTapCheck(rig)
    try await decisionPushSweepCheck(rig)
    try await decisionPushSecretCheck(rig)
    print("DECISION_PUSH_OK E1 E2 E3 E4 E5 E6 E7 E8 E9 E10")
}

private func expect(_ ok: Bool, _ label: String) throws {
    if !ok { throw CheckError.failed("decision push: \(label)") }
}

private func kst(_ text: String) -> Date { ISO8601DateFormatter().date(from: text + "+09:00")! }

@MainActor private func settle(_ done: () -> Bool) async {
    for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
}

private final class PushBoard: @unchecked Sendable {
    private let lock = NSLock()
    private var cards: [[String: Any]] = []
    private var asks: [[String: Any]] = []
    private var log: [URLRequest] = []
    private var failing = false
    private var session: String?

    func set(cards: [[String: Any]], asks: [[String: Any]] = []) { lock.withLock { self.cards = cards; self.asks = asks } }
    var readsFail: Bool { get { lock.withLock { failing } } set { lock.withLock { failing = newValue } } }
    var requests: [URLRequest] { lock.withLock { log } }
    var posts: [URLRequest] { requests.filter { $0.httpMethod == "POST" } }
    var writes: [URLRequest] { posts.filter { $0.url?.path != "/api/session" } }
    var liveSession: String? { lock.withLock { session } }

    func handle(_ r: URLRequest) -> (Data, HTTPURLResponse) {
        lock.lock(); defer { lock.unlock() }
        log.append(r)
        func answer(_ code: Int, _ object: Any, headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
            (try! JSONSerialization.data(withJSONObject: object), HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: nil, headerFields: headers)!)
        }
        let path = r.url?.path ?? ""
        if failing, r.httpMethod != "POST" { return answer(503, ["error": "down"]) }
        if path == "/api/tasks", r.httpMethod != "POST" { return answer(200, ["tasks": cards]) }
        if path == "/api/asks" { return answer(200, ["items": asks]) }
        if path == "/api/session" {
            session = "sid-\(log.count)"
            return answer(200, ["ok": true, "csrf": "csrf-\(session!)"], headers: ["Set-Cookie": "dasks_session=\(session!); Path=/"])
        }
        return answer(201, ["ok": true])
    }
}

private func askCard(_ id: String, updated: String = "2026-11-20T01:00:00Z", version: Int = 1) -> [String: Any] {
    ["id": id, "title": id, "title_ko": "카드 \(id)", "status": "blocked-on-user", "alex_ask": ["q": "x"], "version": version, "updated": updated]
}

private func ask(_ card: String, revision: Int = 1, text: String = "가족방 안건 사본을 v1에 넣을까요?",
                 choices: [String] = ["A", "B", "none"]) -> [String: Any] {
    ["card": card, "text": text + "\n선택지: A 넣기 / B 뒤로",
     "options": [["key": "A", "text": "v1에 넣기"], ["key": "B", "text": "출시 뒤로"]], "rec": ["key": "B", "why": "v1 범위가 늘어나요"],
     "request": ["card": card, "ask": "k1", "revision": revision, "scope": "card: \(card)\nrevision: \(revision)\nask: k1", "choices": choices]]
}

private final class FakeAPNs: @unchecked Sendable {
    struct Sent { let request: URLRequest; let body: Data }
    private let lock = NSLock()
    private var sent: [Sent] = []
    private var logs: [String] = []
    func take() -> [Sent] { lock.withLock { defer { sent = [] }; return sent } }
    var count: Int { lock.withLock { sent.count } }
    func note(_ line: String) { lock.withLock { logs.append(line) } }
    var log: [String] { lock.withLock { logs } }
    var send: AgentPush.Send {
        { [self] request, body in lock.withLock { sent.append(Sent(request: request, body: body)); return (200, nil) } }
    }
}

@MainActor private final class MacNotifier: DecisionPingNotifier {
    var posted: [DecisionPingItem] = []
    func permission() async -> DecisionPingPermission { .allowed }
    func ask() async -> Bool { true }
    func register(_ categories: [DecisionPingCategories.Category]) {}
    func post(_ item: DecisionPingItem) { posted.append(item) }
    func remove(_ ids: [String]) {}
}

private final class Clock: @unchecked Sendable { var now = kst("2026-11-25T10:00:00") }

@MainActor private final class PushMac {
    let endpoint: PairingEndpoint
    let apns = FakeAPNs()
    let notifier = MacNotifier()
    let push: AgentPush
    let model: DasksTurnsModel
    let center: DecisionPingCenter
    let link: MacLink

    init(_ rig: PushRig, name: String, key: Bool = true, flag: Bool? = true, inbox: Bool? = nil) throws {
        endpoint = try PairingEndpoint(host: "100.64.0.\(rig.macs + 20)", port: 18741, name: name, identity: UUID(),
                                       secret: Data(repeating: UInt8(rig.macs + 1), count: 32))
        rig.macs += 1
        let folder = try rig.keyFolder(name, files: key)
        let clock = rig.clock, apns = apns
        push = AgentPush(directory: folder, send: apns.send, now: { clock.now }, log: { apns.note($0) })
        push.pairingStarted(endpoint, fresh: false)
        let board = rig.board
        model = DasksTurnsModel(client: DasksBoardClient(board: rig.url, passphrases: .memory("pw"), transport: { board.handle($0) }))
        let suite = "darvis-decision-push-\(UUID().uuidString)"
        rig.suites.append(suite)
        center = DecisionPingCenter(model: model, notifier: notifier, defaults: UserDefaults(suiteName: suite)!,
                                    now: { clock.now }, log: { apns.note($0) }, open: { _ in })
        center.releaseHooks.append(push.sendDecision)
        let center = center
        link = MacLink(push: push, flag: flag, inbox: inbox,
                       binding: HostDecisionPush.Binding(away: { center.away }, setAway: { center.setAway($0) }))
    }

    var client: RemoteClient { RemoteClient(endpoint: endpoint, transport: link.transport) }
    var phoneMac: PhoneAgentPush.Mac { PhoneAgentPush.Mac(key: endpoint.identity, target: client) }
    var decisionTokens: Int { push.decisionTokens.all(pairing: endpoint.pushID).count }
}

private final class MacLink: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [HostCall] = []
    private var up = true
    private var wait: Duration?
    let push: AgentPush
    let flag: Bool?
    let inbox: Bool?
    let binding: HostDecisionPush.Binding

    init(push: AgentPush, flag: Bool?, inbox: Bool?, binding: HostDecisionPush.Binding) {
        self.push = push; self.flag = flag; self.inbox = inbox; self.binding = binding
    }
    var reachable: Bool { get { lock.withLock { up } } set { lock.withLock { up = newValue } } }
    var delay: Duration? { get { lock.withLock { wait } } set { lock.withLock { wait = newValue } } }
    var sent: [HostCall] { lock.withLock { calls } }
    func names() -> [String] { sent.map { String(describing: $0).components(separatedBy: "(").first ?? "" } }

    var transport: @Sendable (Data, PairingEndpoint) async throws -> Data {
        { [self] payload, _ in
            let call = try JSONDecoder().decode(HostCall.self, from: payload)
            let (reachable, delay) = lock.withLock { () -> (Bool, Duration?) in calls.append(call); return (up, wait) }
            if let delay { try await Task.sleep(for: delay) }
            guard reachable else { throw URLError(.cannotConnectToHost) }
            let reply: HostReply
            do {
                switch call {
                case .info:
                    var info = HostInfo(name: "Mac", projectPath: nil)
                    info.supportsAgentInbox = inbox
                    info.supportsAgentPush = true
                    info.supportsDecisionPush = flag
                    reply = .info(info)
                case .agentPushRegister, .agentPushUnregister: reply = try HostRPC.agentPush(call, push: push)
                default: reply = try await HostRPC.decisionPush(call, push: push, binding: flag == true ? binding : nil)
                }
            } catch let error as DarvisError { reply = .failure(error.localizedDescription) }
            return try JSONEncoder().encode(reply)
        }
    }
}

@MainActor private final class PushRig {
    let root = URL(fileURLWithPath: "/tmp/dvdpush-\(UUID().uuidString.prefix(8))", isDirectory: true)
    let key = P256.Signing.PrivateKey()
    let board = PushBoard()
    let url = URL(string: "http://dpush-\(UUID().uuidString.prefix(8).lowercased()).test:4747")!
    let clock = Clock()
    var suites: [String] = []
    var macs = 0
    let devToken = Data(repeating: 0xab, count: 32), prodToken = Data(repeating: 0xcd, count: 32)

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.removeObject(forKey: DasksAnswered.key(for: url))
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    func keyFolder(_ name: String, files: Bool) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if files {
            let config = #"{"keyID":"ABCDE12345","teamID":"TEAM123456","topic":"app.darvis.phone"}"#
            try Data(config.utf8).write(to: folder.appendingPathComponent("apns.json"))
            try Data(key.pemRepresentation.utf8).write(to: folder.appendingPathComponent("apns.p8"))
            for file in ["apns.json", "apns.p8"] { chmod(folder.appendingPathComponent(file).path, 0o600) }
        }
        chmod(folder.path, 0o700)
        return folder
    }

    func phone(_ permission: PhoneAgentPush.Permission = .allowed, defaults: UserDefaults? = nil,
               selected: @escaping @MainActor () -> UUID?) -> PhoneAgentPush {
        let phone = PhoneAgentPush(defaults: defaults ?? scratchDefaults())
        phone.readPermission = { permission }
        phone.askPermission = { permission }
        phone.isInFront = { true }
        phone.environment = "development"
        phone.selected = selected
        return phone
    }

    func scratchDefaults() -> UserDefaults {
        let suite = "darvis-decision-push-phone-\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    func phoneModel(login: Bool = true) -> DasksTurnsModel {
        let board = board
        return DasksTurnsModel(client: DasksBoardClient(board: url, passphrases: .memory(login ? "pw" : nil), transport: { board.handle($0) }))
    }

    var asked = 0
    func newAsk() -> String {
        asked += 1
        return "dpush.t-\(asked)"
    }
}

private func askKey(_ card: String) -> String { "ask|\(card)|k1|1|\(DasksTurns.digest("card: \(card)\nrevision: 1\nask: k1"))" }

private func json(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:] }

@MainActor private func decisionPushPayloadCheck(_ rig: PushRig) async throws {
    let mac = try PushMac(rig, name: "e1")
    try await HostRPC.decisionPush(.decisionPushRegister(token: rig.devToken, environment: "development"), push: mac.push, binding: mac.link.binding)
    try await HostRPC.decisionPush(.decisionPushRegister(token: rig.prodToken, environment: "production"), push: mac.push, binding: mac.link.binding)
    let card = rig.newAsk()
    rig.board.set(cards: [askCard(card)], asks: [ask(card)])
    await mac.center.start()
    await mac.model.refresh()
    await mac.push.settle()
    let item = try mac.notifier.posted.first { $0.card == card }.unwrappedPush("posted \(card)")
    try expect(item.key == askKey(card), "E1 the ping is the card's ask")
    let sent = mac.apns.take()
    try expect(sent.count == 2, "E1 one request per decision token (\(sent.count))")
    try expect(Set(sent.compactMap { $0.request.url?.absoluteString }) == [
        "https://api.sandbox.push.apple.com/3/device/" + String(repeating: "ab", count: 32),
        "https://api.push.apple.com/3/device/" + String(repeating: "cd", count: 32)], "E1 each token on its own host")
    for one in sent {
        let body = json(one.body), aps = body["aps"] as? [String: Any] ?? [:]
        try expect(Set(body.keys) == ["aps", DecisionPingPush.field], "E1 custom keys are the ping's only (\(body.keys.sorted()))")
        try expect((aps["alert"] as? [String: String]) == ["title": item.title, "body": item.body], "E1 title and body as the Mac shows them")
        try expect(aps["category"] as? String == item.category && aps["sound"] as? String == "default", "E1 category and sound")
        try expect((body[DecisionPingPush.field] as? [String: String]) == ["key": item.key, "card": card, "board": DasksRequests.origin(rig.url)],
                   "E1 the key, card and board")
        try expect(DecisionPingPush.board(userInfo: body) == DasksRequests.origin(rig.url), "E1 the phone reads the board back")
        try expect(DecisionPingPush.key(userInfo: body) == item.key, "E1 the phone reads the key back")
        try expect(one.request.value(forHTTPHeaderField: "apns-collapse-id") == item.id && item.id.utf8.count <= 64,
                   "E1 the collapse id comes from the key")
        try expect(one.request.value(forHTTPHeaderField: "apns-push-type") == "alert"
                   && one.request.value(forHTTPHeaderField: "apns-topic") == "app.darvis.phone", "E1 alert to the key's topic")
        try expect(one.body.count <= DecisionPingPush.maxBytes, "E1 at most 4 KB")
    }
    try expect(sent[0].request.value(forHTTPHeaderField: "authorization") == sent[1].request.value(forHTTPHeaderField: "authorization"),
               "E1 one provider token for every send")
    let long = DecisionPingItem(key: "ask|dpush.t-long|k1|1", card: "dpush.t-long", title: "결정 필요 · 긴 질문",
                                body: String(repeating: "아주 긴 질문 줄이에요. ", count: 600), category: DecisionPingCategories.all[1].id,
                                raisedAt: rig.clock.now)
    mac.push.sendDecision(long)
    await mac.push.settle()
    let cut = mac.apns.take()
    try expect(cut.count == 2 && cut.allSatisfy { $0.body.count <= DecisionPingPush.maxBytes }, "E1 a long body still fits 4 KB")
    let cutBody = json(cut[0].body), cutAlert = (cutBody["aps"] as? [String: Any])?["alert"] as? [String: String] ?? [:]
    let shownBody = cutAlert["body"] ?? ""
    try expect(shownBody.count < long.body.count && shownBody.hasSuffix("…") && long.body.hasPrefix(String(shownBody.dropLast())),
               "E1 the body is cut at its end")
    try expect((cutBody[DecisionPingPush.field] as? [String: String]) == ["key": long.key, "card": long.card]
               && cutAlert["title"] == long.title, "E1 the keys and title stay whole")
}

@MainActor private func decisionPushRegisterCheck(_ rig: PushRig) async throws {
    let mac = try PushMac(rig, name: "e2", inbox: nil)
    let key = mac.endpoint.identity
    let phone = rig.phone { key }
    await phone.tokenChanged(rig.devToken, macs: [mac.phoneMac])
    try expect(mac.decisionTokens == 1 && mac.push.tokens.all(pairing: mac.endpoint.pushID).isEmpty,
               "E2 the decision token registers with the inbox off, apart from the coding-alert tokens")
    let card = rig.newAsk()
    rig.board.set(cards: [askCard(card)], asks: [ask(card)])
    await mac.center.start()
    await mac.model.refresh()
    await mac.push.settle()
    try expect(mac.apns.take().count == 1, "E2 a release reaches Send")
    let older = try PushMac(rig, name: "e2-old", flag: nil)
    let oldKey = older.endpoint.identity
    let oldPhone = rig.phone { oldKey }
    await oldPhone.tokenChanged(rig.devToken, macs: [older.phoneMac])
    try expect(older.decisionTokens == 0 && !older.link.names().contains("decisionPushRegister"), "E2 an older Mac gets no decision token")
    let declined = try PushMac(rig, name: "e2-denied")
    let deniedKey = declined.endpoint.identity
    let denied = rig.phone(.denied) { deniedKey }
    await denied.tokenChanged(rig.devToken, macs: [declined.phoneMac])
    try expect(declined.decisionTokens == 0 && !declined.link.names().contains("decisionPushRegister"), "E2 denied permission registers nothing")
    let unpaired = AgentPush(directory: try rig.keyFolder("e2-unpaired", files: true), send: FakeAPNs().send)
    try expect((try? await HostRPC.decisionPush(.decisionPushRegister(token: rig.devToken, environment: "development"), push: unpaired, binding: mac.link.binding)) == nil,
               "E2 no pairing refuses the token")
    try expect((try? await HostRPC.decisionPush(.decisionPushRegister(token: Data(repeating: 1, count: 8), environment: "development"), push: mac.push, binding: mac.link.binding)) == nil
               && mac.decisionTokens == 1, "E2 a wrong-size token is refused")
    mac.push.pairingStarted(mac.endpoint, fresh: true)
    try expect(mac.push.decisionTokens.all(pairing: mac.endpoint.pushID).isEmpty, "E2 a new pairing clears decision tokens")
}

@MainActor private func decisionPushQuietCheck(_ rig: PushRig) async throws {
    let keyless = try PushMac(rig, name: "e3-nokey", key: false)
    try await HostRPC.decisionPush(.decisionPushRegister(token: rig.devToken, environment: "development"), push: keyless.push, binding: keyless.link.binding)
    let tokenless = try PushMac(rig, name: "e3-notoken")
    _ = try HostRPC.agentPush(.agentPushRegister(token: rig.devToken, environment: "development"), push: tokenless.push)
    let card = rig.newAsk()
    rig.board.set(cards: [askCard(card)], asks: [ask(card)])
    for mac in [keyless, tokenless] {
        await mac.center.start()
        await mac.model.refresh()
        await mac.push.settle()
        try expect(mac.notifier.posted.count == 1, "E3 the Mac banner still shows")
        try expect(mac.apns.count == 0, "E3 no key or no decision token: no request")
        try expect(mac.apns.log.filter { $0.contains("decision push") }.count <= 1, "E3 at most one log line")
    }
}

@MainActor private func decisionPushHoldCheck(_ rig: PushRig) async throws {
    let mac = try PushMac(rig, name: "e4")
    let key = mac.endpoint.identity
    let phone = rig.phone { key }
    await phone.tokenChanged(rig.devToken, macs: [mac.phoneMac])
    await mac.center.start()
    let away = PhoneDecisionAway()
    await away.refresh(mac: key, target: mac.client)
    try expect(away.state == .ready(false), "E4 the phone reads the Mac's 외출 (\(away.state))")
    await away.set(true, mac: key, target: mac.client)
    try expect(away.state == .ready(true) && mac.center.away, "E4 the phone's switch sets the Mac's 외출")
    let older = rig.newAsk(), newer = rig.newAsk()
    rig.board.set(cards: [askCard(newer, updated: "2026-11-21T01:00:00Z"), askCard(older, updated: "2026-11-19T01:00:00Z")],
                  asks: [ask(newer), ask(older)])
    await mac.model.refresh()
    await mac.push.settle()
    try expect(mac.apns.count == 0, "E4 외출 on: no request")
    mac.center.setAway(false)
    await settle { mac.apns.count >= 2 }
    await mac.push.settle()
    let sent = mac.apns.take()
    let order = sent.compactMap { DecisionPingPush.key(userInfo: json($0.body)) }
    try expect(order.count == 2 && order[0].contains(older) && order[1].contains(newer), "E4 외출 off: the held pings go, oldest first (\(order))")
    await away.refresh(mac: key, target: mac.client)
    try expect(away.state == .ready(false), "E4 either switch applies to both")
    rig.clock.now = kst("2026-11-25T23:00:00")
    let night = rig.newAsk()
    rig.board.set(cards: [askCard(night)], asks: [ask(night)])
    await mac.model.refresh()
    await mac.push.settle()
    try expect(mac.apns.count == 0, "E4 quiet hours: no request")
    rig.clock.now = kst("2026-11-26T07:00:00")
    await mac.center.release(.morning)
    await mac.push.settle()
    try expect(mac.apns.take().count == 1, "E4 07:00 releases the held ping to the phone")
    rig.clock.now = kst("2026-11-25T10:00:00")
    mac.link.reachable = false
    await away.refresh(mac: key, target: mac.client)
    try expect(away.state == .offline, "E4 no Mac reachable: 끊김")
    mac.link.reachable = true
    let other = try PushMac(rig, name: "e4-other")
    mac.link.delay = .milliseconds(200)
    let slow = Task { @MainActor in await away.refresh(mac: key, target: mac.client) }
    try await Task.sleep(for: .milliseconds(20))
    mac.center.setAway(true)
    await away.refresh(mac: other.endpoint.identity, target: other.client)
    await slow.value
    try expect(away.state == .ready(false), "E4 a reply from a Mac no longer selected is ignored (\(away.state))")
    mac.center.setAway(false)
    mac.link.delay = nil
}

@MainActor private func decisionPushOneSenderCheck(_ rig: PushRig) async throws {
    let book = try PushMac(rig, name: "e5-book"), studio = try PushMac(rig, name: "e5-studio")
    var selected = book.endpoint.identity
    let phone = rig.phone { selected }
    let macs = [book.phoneMac, studio.phoneMac]
    await phone.tokenChanged(rig.devToken, macs: macs)
    try expect(book.decisionTokens == 1 && studio.decisionTokens == 0, "E5 only the selected Mac holds the decision token")
    let card = rig.newAsk()
    rig.board.set(cards: [askCard(card)], asks: [ask(card)])
    for mac in [book, studio] {
        await mac.center.start()
        await mac.model.refresh()
        await mac.push.settle()
    }
    try expect(book.apns.count + studio.apns.count == 1 && book.apns.take().count == 1, "E5 one request in total, from the selected Mac")
    selected = studio.endpoint.identity
    await phone.sync(macs)
    try expect(book.decisionTokens == 0 && studio.decisionTokens == 1, "E5 changing the selection moves the token")
    let next = rig.newAsk()
    rig.board.set(cards: [askCard(next)], asks: [ask(next)])
    for mac in [book, studio] {
        await mac.model.refresh()
        await mac.push.settle()
    }
    try expect(book.apns.count == 0 && studio.apns.take().count == 1, "E5 the next ping comes from the new Mac only")
    let one = try PushMac(rig, name: "e5-one"), two = try PushMac(rig, name: "e5-two")
    let saved = rig.scratchDefaults()
    var chosen = one.endpoint.identity
    let pair = [one.phoneMac, two.phoneMac]
    let before = rig.phone(defaults: saved) { chosen }
    await before.tokenChanged(rig.devToken, macs: pair)
    one.link.reachable = false
    chosen = two.endpoint.identity
    await before.sync(pair)
    try expect(one.decisionTokens == 1 && two.decisionTokens == 1, "E5 an asleep Mac keeps the token for now")
    one.link.reachable = true
    let relaunched = rig.phone(defaults: saved) { chosen }
    await relaunched.tokenChanged(rig.devToken, macs: pair)
    try expect(one.decisionTokens == 0 && two.decisionTokens == 1, "E5 after a relaunch the woken old Mac still loses the token")
}

@MainActor private func phonePing(_ rig: PushRig, login: Bool = true) async throws -> (PhoneDecisionPing, DasksTurnsModel, String, String) {
    let card = rig.newAsk()
    rig.board.set(cards: [askCard(card)], asks: [ask(card)])
    let model = rig.phoneModel(login: login)
    let turns = await model.refresh() ?? []
    let key = try turns.first { $0.card.id == card }.map(\.answerKey).unwrappedPush("\(card) turn")
    return (PhoneDecisionPing(model: model), model, card, key)
}

@MainActor private func decisionPushAnswerCheck(_ rig: PushRig) async throws {
    let (ping, model, card, key) = try await phonePing(rig)
    let before = rig.board.writes.count
    await ping.respond(action: DecisionPingCategories.action("B"), key: key, board: DasksRequests.origin(rig.url))
    let writes = Array(rig.board.writes.dropFirst(before))
    let request = try DasksTurns.decodeAsks(JSONSerialization.data(withJSONObject: ["items": [ask(card)]])).first.unwrappedPush("ask").request
    let session = try rig.board.liveSession.unwrappedPush("session")
    let inApp = try DasksRequests.write(rig.url, tap: .answerAsk(request, choice: "B", comment: nil), session: session, csrf: "csrf-\(session)")
    try expect(writes.count == 1 && writes[0].url == inApp.url && writes[0].httpBody == inApp.httpBody
               && writes[0].allHTTPHeaderFields == inApp.allHTTPHeaderFields, "E6 B writes exactly what the in-app B writes")
    try expect(ping.openKey == nil && !model.turns.contains { $0.answerKey == key }, "E6 nothing opens after a recorded answer")
    let (typed, typedModel, typedCard, typedKey) = try await phonePing(rig)
    typedModel.drafts[typedCard] = "다음 주에 다시 보기"
    let posts = rig.board.posts.count
    await typed.respond(action: DecisionPingCategories.action("B"), key: typedKey, board: DasksRequests.origin(rig.url))
    try expect(rig.board.posts.count == posts && typed.openKey == typedKey && typedModel.drafts[typedCard] == "다음 주에 다시 보기",
               "E6 a typed 답 draft: zero POSTs and the card opens")
}

@MainActor private func decisionPushGuardCheck(_ rig: PushRig) async throws {
    var (ping, _, _, key) = try await phonePing(rig)
    var posts = rig.board.posts.count
    rig.board.readsFail = true
    await ping.respond(action: DecisionPingCategories.action("A"), key: key, board: DasksRequests.origin(rig.url))
    rig.board.readsFail = false
    try expect(rig.board.posts.count == posts && ping.openKey == key, "E7 a failed read: zero POSTs and the card opens")
    (ping, _, _, key) = try await phonePing(rig)
    posts = rig.board.posts.count
    rig.board.set(cards: [])
    await ping.respond(action: DecisionPingCategories.action("A"), key: key, board: DasksRequests.origin(rig.url))
    try expect(rig.board.posts.count == posts && ping.openKey == key, "E7 a closed key: zero POSTs and the card opens")
    (ping, _, _, key) = try await phonePing(rig, login: false)
    posts = rig.board.posts.count
    await ping.respond(action: DecisionPingCategories.action("A"), key: key, board: DasksRequests.origin(rig.url))
    try expect(rig.board.posts.count == posts && ping.openKey == key, "E7 no login: zero POSTs and the card opens")
    for board in ["http://other-board.test:4747", nil] {
        (ping, _, _, key) = try await phonePing(rig)
        posts = rig.board.posts.count
        await ping.respond(action: DecisionPingCategories.action("A"), key: key, board: board)
        let opened: Bool
        switch ping.shown {
        case .list: opened = board != nil
        case .card(let turn): opened = board == nil && turn.answerKey == key
        case .loading: opened = false
        }
        try expect(rig.board.posts.count == posts && ping.openKey == key && opened,
                   "E7 board \(board ?? "none"): zero POSTs; another board opens the list, no board the card")
    }
}

@MainActor private func decisionPushOpenCheck(_ rig: PushRig) async throws {
    for action in [DecisionPingCategories.openAction, DecisionPingCenter.defaultAction] {
        let card = rig.newAsk()
        rig.board.set(cards: [askCard(card)], asks: [ask(card)])
        let cold = PhoneDecisionPing(model: rig.phoneModel())
        let key = askKey(card)
        let posts = rig.board.posts.count
        await cold.respond(action: action, key: key, board: DasksRequests.origin(rig.url))
        try expect(rig.board.posts.count == posts, "E8 \(action): zero POSTs")
        guard cold.openKey == key, case .card(let turn) = cold.shown, turn.answerKey == key else {
            throw CheckError.failed("decision push: E8 \(action) shows DasksDecisionCard for that key (\(String(describing: cold.openKey)))")
        }
        rig.board.set(cards: [])
        let late = PhoneDecisionPing(model: rig.phoneModel())
        await late.respond(action: action, key: key, board: DasksRequests.origin(rig.url))
        guard late.openKey == key, case .list = late.shown else { throw CheckError.failed("decision push: E8 key closed shows DasksTurnPanel") }
    }
}

@MainActor private func decisionPushListTapCheck(_ rig: PushRig) async throws {
    let x = rig.newAsk(), y = rig.newAsk()
    rig.board.set(cards: [askCard(x), askCard(y)], asks: [ask(x), ask(y)])
    let model = rig.phoneModel()
    let turns = await model.refresh() ?? []
    let rowX = try turns.first { $0.card.id == x }.unwrappedPush("\(x) turn")
    let rowY = try turns.first { $0.card.id == y }.unwrappedPush("\(y) turn")
    model.focusedID = rowX.id
    let ping = PhoneDecisionPing(model: model)
    await ping.respond(action: DecisionPingCategories.openAction, key: rowX.answerKey, board: "http://other-board.test:4747")
    guard case .list = ping.shown, ping.openForeign else { throw CheckError.failed("decision push: E8 another board's ping opens the list") }
    ping.select(rowX)
    guard case .card(let shownX) = ping.shown, shownX.answerKey == rowX.answerKey, !ping.openForeign else {
        throw CheckError.failed("decision push: E8 one tap on the already-focused row opens that card")
    }
    await ping.respond(action: DecisionPingCategories.openAction, key: rowX.answerKey, board: "http://other-board.test:4747")
    ping.select(rowY)
    guard case .card(let shownY) = ping.shown, shownY.answerKey == rowY.answerKey, model.focusedID == rowY.id, !ping.openForeign else {
        throw CheckError.failed("decision push: E8 a tap on another row opens that card")
    }
}

@MainActor private func decisionPushSweepCheck(_ rig: PushRig) async throws {
    let open = rig.newAsk(), closed = rig.newAsk()
    rig.board.set(cards: [askCard(open)], asks: [ask(open)])
    let model = rig.phoneModel()
    let ping = PhoneDecisionPing(model: model)
    var removed: [String] = []
    ping.delivered = { [(id: "n-open", key: askKey(open)), (id: "n-closed", key: askKey(closed))] }
    ping.removeDelivered = { removed += $0 }
    ping.start()
    rig.board.readsFail = true
    await model.refresh()
    try await Task.sleep(for: .milliseconds(100))
    try expect(removed.isEmpty, "E9 after a failed read the banners stay")
    rig.board.readsFail = false
    await model.refresh()
    await settle { !removed.isEmpty }
    try expect(removed == ["n-closed"], "E9 after a good read the closed key's banner goes (\(removed))")
}

@MainActor private func decisionPushSecretCheck(_ rig: PushRig) async throws {
    let mac = try PushMac(rig, name: "e10")
    try await HostRPC.decisionPush(.decisionPushRegister(token: rig.devToken, environment: "development"), push: mac.push, binding: mac.link.binding)
    let secret = "sk-ant-api03-" + String(repeating: "Ab3dE5", count: 12)
    try expect(SecretText.isSecret(secret), "E10 the fixture looks like a credential")
    for (title, body) in [("결정 필요 · \(secret)", "질문"), ("결정 필요 · 카드", "이 키를 넣을까요? \(secret)")] {
        mac.push.sendDecision(DecisionPingItem(key: "ask|dpush.t-secret|k1|1", card: "dpush.t-secret", title: title, body: body,
                                               category: DecisionPingCategories.all[0].id, raisedAt: rig.clock.now))
    }
    await mac.push.settle()
    try expect(mac.apns.count == 0, "E10 secret-looking text: no request")
    try expect(!mac.apns.log.contains { $0.contains(secret) || $0.contains("이 키를") }, "E10 and its words are in no log line")
    let ask = AgentInbox.Ask(id: "a1", request: AgentInbox.AskRequest(agent: .claude, sessionID: "s", cwd: "/x", tool: "Bash", detail: "ls"),
                             createdAt: rig.clock.now, expiresAt: rig.clock.now.addingTimeInterval(55))
    let pins: [(Data, String)] = [
        (AgentPush.payload(.waiting), #"{"aps":{"alert":{"body":"\#(AgentPush.waitingWords)"},"sound":"default"}}"#),
        (AgentPush.payload(.ask), #"{"aps":{"alert":{"body":"\#(AgentPush.askWords)"},"sound":"default"}}"#),
        (AgentPush.payload(.ask, ask: ask, mac: "m1"),
         #"{"aps":{"alert":{"body":"\#(AgentPush.askWords)"},"category":"DARVIS_AGENT_ASK","sound":"default"},"ask":{"digest":"\#(ask.digest)","id":"a1","mac":"m1"}}"#),
    ]
    for (made, pinned) in pins {
        try expect(made == Data(pinned.utf8), "E10 the coding-alert payload is unchanged (\(String(decoding: made, as: UTF8.self)))")
    }
}

private extension Optional {
    func unwrappedPush(_ what: String) throws -> Wrapped {
        guard let self else { throw CheckError.failed("decision push: missing \(what)") }
        return self
    }
}
