import Foundation
import Darwin
import CryptoKit
import DarvisCore
import DarvisHost
import DarvisUI

private final class FakeAPNs: @unchecked Sendable {
    struct Sent { let request: URLRequest; let body: Data }
    private let lock = NSLock()
    private var sent: [Sent] = []
    private var answers: [String: (Int, String?)] = [:]
    private var logs: [String] = []
    func answer(_ hex: String, _ status: Int, _ reason: String?) { lock.withLock { answers[hex] = (status, reason) } }
    func take() -> [Sent] { lock.withLock { defer { sent = [] }; return sent } }
    func note(_ line: String) { lock.withLock { logs.append(line) } }
    var log: [String] { lock.withLock { logs } }
    var send: AgentPush.Send {
        { [self] request, body in
            lock.withLock {
                sent.append(Sent(request: request, body: body))
                let token = request.url?.lastPathComponent ?? ""
                let reply = answers[token] ?? (200, nil)
                return (reply.0, reply.1)
            }
        }
    }
}

private final class FakeMac: AgentPushTarget, @unchecked Sendable {
    private let lock = NSLock()
    private var serving: Bool
    private var registered: [Data] = []
    private var dropped: [Data] = []
    init(serves: Bool) { serving = serves }
    var serves: Bool { get { lock.withLock { serving } } set { lock.withLock { serving = newValue } } }
    func agentPushSupport() async throws -> Bool { serves }
    func agentPushRegister(_ token: Data, environment: String) async throws { lock.withLock { registered.append(token) } }
    func agentPushUnregister(_ token: Data) async throws { lock.withLock { dropped.append(token) } }
    var counts: (registered: Int, dropped: Int) { lock.withLock { (registered.count, dropped.count) } }
}

extension SelfTest {
    static func agentPushCheck() async throws {
        let root = URL(fileURLWithPath: "/tmp/dvpush-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = P256.Signing.PrivateKey()
        let config = #"{"keyID":"ABCDE12345","teamID":"TEAM123456","topic":"app.darvis.phone","environment":"development"}"#
        func keyFolder(_ name: String, json: Bool = true, p8: Bool = true, fileMode: mode_t = 0o600, folderMode: mode_t = 0o700) throws -> URL {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if json { try Data(config.utf8).write(to: folder.appendingPathComponent("apns.json")) }
            if p8 { try Data(key.pemRepresentation.utf8).write(to: folder.appendingPathComponent("apns.p8")) }
            for file in ["apns.json", "apns.p8"] { chmod(folder.appendingPathComponent(file).path, fileMode) }
            chmod(folder.path, folderMode)
            return folder
        }
        let pairing = try PairingEndpoint(host: "100.64.0.9", port: 18741, name: "Mac", identity: UUID(), secret: Data(repeating: 7, count: 32))
        let devToken = Data(repeating: 0xab, count: 32), prodToken = Data(repeating: 0xcd, count: 32)
        let devHex = String(repeating: "ab", count: 32), prodHex = String(repeating: "cd", count: 32)
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        func push(_ folder: URL, _ apns: FakeAPNs) -> AgentPush {
            let push = AgentPush(directory: folder, send: apns.send, now: { clock }, askHold: .milliseconds(60), log: { apns.note($0) })
            push.pairingStarted(pairing, fresh: false)
            return push
        }
        func session(_ id: String, _ state: AgentInbox.State) -> AgentInbox.Session {
            AgentInbox.Session(agent: .claude, sessionID: id, cwd: "/Users/alex/secret-project", state: state, message: "rm -rf /tmp/x",
                               lastSeen: clock, stateSince: clock)
        }
        func ask(_ id: String, session: String, detail: String = "rm -rf ~/Projects/secret-project && echo sk-ant-api03-SECRETKEY",
                 macOnly: Bool? = nil) -> AgentInbox.Ask {
            var request = AgentInbox.AskRequest(agent: .claude, sessionID: session, cwd: "/Users/alex/secret-project", tool: "Bash", detail: detail)
            request.detailHasKey = macOnly
            return AgentInbox.Ask(id: id, request: request, createdAt: clock, expiresAt: clock.addingTimeInterval(55))
        }
        let macID = pairing.pushID
        func strings(_ value: Any) -> [String] {
            if let text = value as? String { return [text] }
            if let list = value as? [Any] { return list.flatMap(strings) }
            if let map = value as? [String: Any] { return map.values.flatMap(strings) }
            return []
        }
        func askWords(_ list: [FakeAPNs.Sent]) -> Bool {
            list.allSatisfy { item in
                guard let body = try? JSONSerialization.jsonObject(with: item.body) as? [String: Any],
                      let aps = body["aps"] as? [String: Any] else { return false }
                return Set(body.keys) == ["aps"] && Set(aps.keys) == ["alert", "sound"]
                    && (aps["alert"] as? [String: String]) == ["body": AgentPush.askWords] && aps["sound"] as? String == "default"
            }
        }
        func actionable(_ item: FakeAPNs.Sent, _ ask: AgentInbox.Ask) -> Bool {
            guard let body = try? JSONSerialization.jsonObject(with: item.body) as? [String: Any],
                  let aps = body["aps"] as? [String: Any] else { return false }
            return Set(body.keys) == ["aps", AgentInbox.PushAsk.key] && Set(aps.keys) == ["alert", "sound", "category"]
                && (aps["alert"] as? [String: String]) == ["body": AgentPush.askWords] && aps["sound"] as? String == "default"
                && aps["category"] as? String == AgentInbox.PushAsk.category
                && (body[AgentInbox.PushAsk.key] as? [String: String]) == ["id": ask.id, "digest": ask.digest, "mac": macID]
                && AgentInbox.PushAsk(userInfo: body) == AgentInbox.PushAsk(id: ask.id, digest: ask.digest, mac: macID)
        }

        let apns = FakeAPNs()
        let folder = try keyFolder("good")
        let sender = push(folder, apns)
        try HostRPC.agentPush(.agentPushRegister(token: devToken, environment: "development"), push: sender)
        try HostRPC.agentPush(.agentPushRegister(token: prodToken, environment: "production"), push: sender)
        try require(sender.tokens.all(pairing: AgentPushTokens.pairingID(pairing)).count == 2, "a register HostCall stores the token")
        var info = stat()
        try require(lstat(sender.tokens.file.path, &info) == 0 && (info.st_mode & 0o777) == 0o600, "the token file is 0600")

        sender.prime(AgentInbox.Snapshot(sessions: [session("old", .waiting), session("w", .working)]), asks: [])
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("old", .waiting), session("w", .working)]))
        await sender.settle()
        try require(apns.take().isEmpty, "sessions already waiting at start send nothing")

        let first = ask(UUID().uuidString, session: "s1")
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("old", .waiting), session("w", .working), session("s1", .blocked)]))
        sender.asksChanged([first])
        await sender.settle()
        let sent = apns.take()
        try require(sent.count == 2, "one new permission request makes exactly one request per registered token")
        for item in sent {
            let url = item.request.url
            let token = url?.lastPathComponent ?? ""
            try require(url?.host == (token == devHex ? "api.sandbox.push.apple.com" : "api.push.apple.com") && url?.scheme == "https",
                        "each token goes to its own environment's APNs host")
            try require(url?.path == "/3/device/\(token)" && [devHex, prodHex].contains(token), "path /3/device/<token>")
            try require(item.request.httpMethod == "POST", "POST")
            try require(item.request.value(forHTTPHeaderField: "apns-topic") == "app.darvis.phone", "apns-topic from the key config")
            try require(item.request.value(forHTTPHeaderField: "apns-push-type") == "alert", "apns-push-type: alert")
            let bearer = item.request.value(forHTTPHeaderField: "authorization") ?? ""
            try require(bearer.hasPrefix("bearer "), "a bearer token")
            let parts = bearer.dropFirst("bearer ".count).split(separator: ".").map(String.init)
            func decode(_ text: String) -> Data? {
                var value = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                while value.count % 4 != 0 { value += "=" }
                return Data(base64Encoded: value)
            }
            guard parts.count == 3, let header = decode(parts[0]).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
                  let claims = decode(parts[1]).flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
                  let signature = decode(parts[2]).flatMap({ try? P256.Signing.ECDSASignature(rawRepresentation: $0) }) else {
                throw CheckError.failed("the bearer is not a JWT")
            }
            try require(header["alg"] as? String == "ES256" && header["kid"] as? String == "ABCDE12345", "JWT header: ES256 with kid")
            try require(claims["iss"] as? String == "TEAM123456" && (claims["iat"] as? Int) == 1_800_000_000, "JWT claims: iss and iat")
            try require(key.publicKey.isValidSignature(signature, for: Data((parts[0] + "." + parts[1]).utf8)), "the JWT is signed with the .p8 key")
            let body = try JSONSerialization.jsonObject(with: item.body)
            try require(actionable(item, first), "the body is the fixed alert words, the category and the ask's id, digest and Mac id only")
            try require(Set(strings(body)) == [AgentPush.askWords, "default", AgentInbox.PushAsk.category, first.id, first.digest, macID],
                        "the body's only text is the fixed alert words, the category and the three opaque values")
            let raw = String(decoding: item.body, as: UTF8.self)
            for leak in ["rm -rf", "secret-project", "sk-ant", "SECRETKEY", "Bash", "s1", "/Users", "alex"] {
                try require(!raw.contains(leak), "the payload holds no command, path, key, tool or session (\(leak.prefix(6)))")
            }
        }

        sender.asksChanged([first])
        sender.asksChanged([first])
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("old", .waiting), session("w", .working), session("s1", .blocked)]))
        sender.asksChanged([])
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("old", .waiting), session("w", .working), session("s1", .waiting)]))
        await sender.settle()
        try require(apns.take().isEmpty, "repeats, a redraw, an ended request and the same spell's waiting send nothing")

        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("old", .waiting), session("w", .waiting), session("s1", .waiting)]))
        await sender.settle()
        let waiting = apns.take()
        try require(waiting.count == 2, "a session entering waiting sends once per token")
        try require(waiting.allSatisfy { Set(strings((try? JSONSerialization.jsonObject(with: $0.body)) ?? [:])) == [AgentPush.waitingWords, "default"] },
                    "the waiting alert is the fixed waiting line")
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("old", .waiting), session("w", .waiting), session("s1", .waiting)]))
        await sender.settle()
        try require(apns.take().isEmpty, "a repeated waiting report sends nothing")
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("w", .working)]))
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("w", .waiting)]))
        await sender.settle()
        try require(apns.take().count == 2, "after working, waiting again is a new spell")

        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("p1", .working)]))
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("p1", .blocked)]))
        await sender.settle()
        let prompt = apns.take()
        try require(prompt.count == 2 && askWords(prompt), "a permission_prompt whose desk ask never comes sends the plain approval line once per token")
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("p1", .blocked)]))
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("p1", .waiting)]))
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("p1", .blocked)]))
        await sender.settle()
        try require(apns.take().isEmpty, "a repeated blocked report, or waiting and back, sends nothing more")

        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("l1", .working)]))
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("l1", .blocked)]))
        await sender.settle()
        let slowAsk = apns.take()
        let collapse = slowAsk.first?.request.value(forHTTPHeaderField: "apns-collapse-id")
        try require(slowAsk.count == 2 && askWords(slowAsk) && collapse != nil
                    && slowAsk.allSatisfy { $0.request.value(forHTTPHeaderField: "apns-collapse-id") == collapse },
                    "a blocked spell whose desk ask is late: the plain alert goes once per token with one collapse id")
        let l1 = ask(UUID().uuidString, session: "l1")
        sender.asksChanged([l1])
        await sender.settle()
        let replaced = apns.take()
        try require(replaced.count == 2 && replaced.allSatisfy { actionable($0, l1) && $0.request.value(forHTTPHeaderField: "apns-collapse-id") == collapse },
                    "the late desk ask replaces that alert (same collapse id) with the buttons, once per token")
        sender.asksChanged([ask(UUID().uuidString, session: "l1"), l1])
        await sender.settle()
        try require(apns.take().isEmpty, "a second desk ask in that spell sends nothing more")
        sender.asksChanged([])
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("l1", .working)]))
        await sender.settle()
        _ = apns.take()

        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("d1", .working), session("d2", .working)]))
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("d1", .blocked), session("d2", .working)]))
        let d1 = ask(UUID().uuidString, session: "d1"), d2 = ask(UUID().uuidString, session: "d2")
        sender.asksChanged([d1])
        await sender.settle()
        let desk = apns.take()
        try require(desk.count == 2 && desk.allSatisfy { actionable($0, d1) }, "blocked then the desk ask: one alert per token in total, with that ask")
        sender.asksChanged([d2, d1])
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("d1", .blocked), session("d2", .blocked)]))
        await sender.settle()
        let deskFirst = apns.take()
        try require(deskFirst.count == 2 && deskFirst.allSatisfy { actionable($0, d2) }, "the desk ask then blocked: one alert per token in total, with that ask")
        sender.asksChanged([ask("ask-d3", session: "d1"), d2, d1])
        await sender.settle()
        try require(apns.take().isEmpty, "a second desk ask while the session's first is still open sends nothing")

        sender.asksChanged([d2])
        await sender.settle()
        try require(apns.take().isEmpty, "answering a desk ask sends nothing")
        let d4 = ask(UUID().uuidString, session: "d1")
        sender.asksChanged([d4, d2])
        await sender.settle()
        let again = apns.take()
        try require(again.count == 2 && again.allSatisfy { actionable($0, d4) },
                    "a new desk ask after the session's earlier ones were answered: one request per token, with the new ask")
        sender.asksChanged([d4, d2])
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("d1", .waiting), session("d2", .blocked)]))
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("d1", .blocked), session("d2", .blocked)]))
        await sender.settle()
        try require(apns.take().isEmpty, "a repeat of that ask, or blocked → waiting → blocked with no new ask, sends nothing more")
        sender.asksChanged([])
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("d1", .working), session("d2", .working)]))
        await sender.settle()
        _ = apns.take()

        func codex(_ id: String, _ state: AgentInbox.State) -> AgentInbox.Session {
            AgentInbox.Session(agent: .codex, sessionID: id, cwd: "/tmp", state: state, message: nil, lastSeen: clock, stateSince: clock)
        }
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [codex("c1", .working)]))
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [codex("c1", .blocked)]))
        await sender.settle()
        try require(apns.take().isEmpty, "a Codex session entering blocked sends nothing")

        let fresh = push(folder, apns)
        fresh.prime(AgentInbox.Snapshot(sessions: [session("b0", .blocked)]), asks: [])
        fresh.snapshotChanged(AgentInbox.Snapshot(sessions: [session("b0", .blocked)]))
        await fresh.settle()
        try require(apns.take().isEmpty, "sessions already blocked at start send nothing")

        let b0 = ask(UUID().uuidString, session: "b0")
        fresh.asksChanged([b0])
        await fresh.settle()
        let afterRestart = apns.take()
        try require(afterRestart.count == 2 && afterRestart.allSatisfy { actionable($0, b0) }, "a new desk ask after a restart: one request per token")
        fresh.asksChanged([ask("ask-b0-next", session: "b0"), b0])
        await fresh.settle()
        try require(apns.take().isEmpty, "a second desk ask while that one is still open sends nothing")

        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("m1", .working)]))
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("m1", .blocked)]))
        sender.asksChanged([ask(UUID().uuidString, session: "m1", macOnly: true)])
        await sender.settle()
        let keyed = apns.take()
        try require(keyed.count == 2 && askWords(keyed), "a macOnly ask: one plain alert per token, no category, no ask")
        sender.asksChanged([])
        sender.snapshotChanged(AgentInbox.Snapshot(sessions: [session("m1", .working)]))
        await sender.settle()
        _ = apns.take()

        apns.answer(devHex, 410, "Unregistered")
        apns.answer(prodHex, 400, "BadTopic")
        sender.asksChanged([ask("ask-2", session: "s2")])
        await sender.settle()
        _ = apns.take()
        try require(sender.tokens.all(pairing: AgentPushTokens.pairingID(pairing)).map(\.token) == [prodHex],
                    "a 410 reply removes that token; another 400 keeps it")
        apns.answer(prodHex, 400, "BadDeviceToken")
        sender.asksChanged([ask("ask-3", session: "s3")])
        await sender.settle()
        try require(apns.take().count == 1 && sender.tokens.all(pairing: AgentPushTokens.pairingID(pairing)).isEmpty,
                    "a 400 BadDeviceToken reply removes that token")
        let joined = apns.log.joined(separator: "\n")
        try require(!joined.contains(devHex) && !joined.contains(prodHex) && !joined.contains("eyJ") && !joined.contains("PRIVATE"),
                    "the log never holds a device token, the JWT or the key")

        try HostRPC.agentPush(.agentPushRegister(token: devToken, environment: "development"), push: sender)
        try HostRPC.agentPush(.agentPushRegister(token: prodToken, environment: "production"), push: sender)
        try HostRPC.agentPush(.agentPushUnregister(token: devToken), push: sender)
        try require(sender.tokens.all(pairing: AgentPushTokens.pairingID(pairing)).map(\.token) == [prodHex], "an unregister HostCall removes the token")
        try require((try? HostRPC.agentPush(.agentPushRegister(token: Data(repeating: 1, count: 4), environment: "development"), push: sender)) == nil
                    && (try? HostRPC.agentPush(.agentPushRegister(token: devToken, environment: "staging"), push: sender)) == nil,
                    "a short token or an unknown environment is refused")
        let rotated = try PairingEndpoint(host: "100.64.0.9", port: 18741, name: "Mac", identity: UUID(), secret: Data(repeating: 9, count: 32))
        sender.pairingStarted(rotated, fresh: true)
        try require(sender.tokens.all(pairing: AgentPushTokens.pairingID(pairing)).isEmpty
                    && sender.tokens.all(pairing: AgentPushTokens.pairingID(rotated)).isEmpty, "a new pairing credential clears all tokens")
        try HostRPC.agentPush(.agentPushRegister(token: devToken, environment: "development"), push: sender)
        sender.pairingStarted(rotated, fresh: false)
        try require(sender.tokens.all(pairing: AgentPushTokens.pairingID(rotated)).count == 1, "the same pairing again keeps its tokens")
        sender.pairingStopped()
        try require(sender.tokens.all(pairing: AgentPushTokens.pairingID(rotated)).isEmpty
                    && (try? HostRPC.agentPush(.agentPushRegister(token: devToken, environment: "development"), push: sender)) == nil,
                    "sharing off clears every token and takes none")

        func waitingForPhone(_ name: String) async throws -> (AgentPush, FakeAPNs) {
            let held = FakeAPNs()
            let mac = push(try keyFolder("held-\(name)"), held)
            mac.prime(AgentInbox.Snapshot(sessions: [session("\(name)", .working)]), asks: [])
            mac.snapshotChanged(AgentInbox.Snapshot(sessions: [session("\(name)", .blocked)]))
            await mac.settle()
            try require(held.take().isEmpty, "\(name): no token yet → zero sends")
            return (mac, held)
        }
        let (early, earlyAPNs) = try await waitingForPhone("h1")
        try early.register(devToken, environment: "development")
        await early.settle()
        let late = earlyAPNs.take()
        try require(late.count == 1 && askWords(late), "the first token arriving while the request is open sends it once, with the approval words")
        try early.register(devToken, environment: "development")
        await early.settle()
        try require(earlyAPNs.take().isEmpty, "a second register sends nothing more")
        let (withAsk, withAskAPNs) = try await waitingForPhone("h5")
        let h5 = ask(UUID().uuidString, session: "h5")
        withAsk.asksChanged([h5])
        await withAsk.settle()
        try withAsk.register(devToken, environment: "development")
        await withAsk.settle()
        let heldAsk = withAskAPNs.take()
        try require(heldAsk.count == 1 && actionable(heldAsk[0], h5), "a held alert whose desk ask is still open goes with that ask")
        let (answered, answeredAPNs) = try await waitingForPhone("h6")
        answered.asksChanged([ask(UUID().uuidString, session: "h6")])
        answered.asksChanged([])
        await answered.settle()
        try answered.register(devToken, environment: "development")
        await answered.settle()
        let heldGone = answeredAPNs.take()
        try require(heldGone.count == 1 && askWords(heldGone), "a held alert whose desk ask already left goes plain")
        let (ended, endedAPNs) = try await waitingForPhone("h2")
        ended.snapshotChanged(AgentInbox.Snapshot(sessions: [session("h2", .working)]))
        try ended.register(devToken, environment: "development")
        await ended.settle()
        try require(endedAPNs.take().isEmpty, "the session went back to work before the token: nothing")
        let (off, offAPNs) = try await waitingForPhone("h3")
        off.pairingStopped()
        off.pairingStarted(pairing, fresh: false)
        try off.register(devToken, environment: "development")
        await off.settle()
        try require(offAPNs.take().isEmpty, "sharing off drops a held alert")
        let (repaired, repairedAPNs) = try await waitingForPhone("h4")
        repaired.pairingStarted(pairing, fresh: true)
        try repaired.register(devToken, environment: "development")
        await repaired.settle()
        try require(repairedAPNs.take().isEmpty, "a new pairing drops a held alert")

        let p8Elsewhere = root.appendingPathComponent("elsewhere.p8")
        try Data(key.pemRepresentation.utf8).write(to: p8Elsewhere)
        chmod(p8Elsewhere.path, 0o600)
        let symlinked = try keyFolder("symlink", p8: false)
        try FileManager.default.createSymbolicLink(at: symlinked.appendingPathComponent("apns.p8"), withDestinationURL: p8Elsewhere)
        let malformed = try keyFolder("malformed")
        try Data("not json".utf8).write(to: malformed.appendingPathComponent("apns.json"))
        let cases: [(String, URL)] = [
            ("no key files", try keyFolder("none", json: false, p8: false)),
            ("apns.p8 missing", try keyFolder("half", p8: false)),
            ("apns.p8 a symlink", symlinked),
            ("files mode 0644", try keyFolder("loose", fileMode: 0o644)),
            ("folder mode 0755", try keyFolder("folder", folderMode: 0o755)),
            ("malformed apns.json", malformed),
        ]
        for (name, folder) in cases {
            let off = FakeAPNs()
            let quiet = push(folder, off)
            try quiet.register(devToken, environment: "development")
            quiet.asksChanged([ask("ask-x", session: "sx")])
            quiet.snapshotChanged(AgentInbox.Snapshot(sessions: [session("sy", .waiting)]))
            await quiet.settle()
            try require(off.take().isEmpty, "\(name) → zero sends")
            try require(quiet.tokens.all(pairing: AgentPushTokens.pairingID(pairing)).count == 1, "\(name) → the registration is kept")
            if name == "no key files" { try require(off.log.allSatisfy { !$0.contains("off") }, "no key files → no log line") }
            else { try require(off.log.filter { $0.contains("agent push off") }.count == 1, "\(name) → one log line naming the reason") }
        }

        try await phoneAgentPushCheck()
        try await phoneAskDenyCheck(mac: pairing)
        print("DARVIS_AGENT_PUSH_OK: one fixed-line alert per token per waiting spell (blocked, desk ask or waiting, either order; no Codex), again for a fresh ask after a deny, held until the first token, right host/topic/JWT, nothing without a well-kept key, tokens follow the pairing")
    }

    @MainActor private static func phoneAgentPushCheck() async throws {
        let devToken = Data(repeating: 0xab, count: 32), prodToken = Data(repeating: 0xcd, count: 32)
        let phone = PhoneAgentPush()
        var asked = 0, registered = 0
        var permission = PhoneAgentPush.Permission.notDetermined
        var front = false
        phone.readPermission = { permission }
        phone.askPermission = { asked += 1; permission = .allowed; return .allowed }
        phone.isInFront = { front }
        phone.registerRemote = { registered += 1 }
        let serving = FakeMac(serves: true), older = FakeMac(serves: false)
        let macs = [PhoneAgentPush.Mac(key: UUID(), target: serving), PhoneAgentPush.Mac(key: UUID(), target: older)]
        await phone.sync(macs)
        try require(asked == 0 && registered == 0, "the phone never asks from the background")
        front = true
        await phone.sync(macs)
        try require(asked == 1 && registered == 1, "the phone asks once in front, then registers")
        await phone.tokenChanged(devToken, macs: macs)
        try require(serving.counts.registered == 1 && older.counts.registered == 0, "the token goes only to a Mac that serves the inbox")
        await phone.sync(macs)
        try require(serving.counts.registered == 2, "every hand-off sends the token again (the Mac may have cleared it)")
        await phone.tokenChanged(prodToken, macs: macs)
        try require(serving.counts.registered == 3 && asked == 1, "a new token goes again, without asking again")
        phone.forget(macs[0])
        for _ in 0..<50 where serving.counts.dropped == 0 { try await Task.sleep(for: .milliseconds(20)) }
        try require(serving.counts.dropped == 1, "removing a Mac first asks it to drop the token")

        let later = FakeMac(serves: false), other = FakeMac(serves: false)
        let laterKey = UUID()
        let laterMacs = [PhoneAgentPush.Mac(key: laterKey, target: later)]
        await phone.sync(laterMacs)
        await phone.inboxPolled(laterKey, served: false, macs: laterMacs)
        try require(later.counts.registered == 0, "a Mac that does not serve the inbox gets no token")
        later.serves = true
        await phone.inboxPolled(laterKey, served: true, macs: laterMacs)
        try require(later.counts.registered == 1, "the selected Mac starting to serve the inbox gets the token while in front")
        await phone.inboxPolled(laterKey, served: true, macs: laterMacs)
        try require(later.counts.registered == 1, "the next poll of the same Mac sends nothing more")
        let otherMacs = [PhoneAgentPush.Mac(key: UUID(), target: other)]
        let pass = Task { @MainActor in await phone.keepSynced(every: .milliseconds(20)) { otherMacs } }
        defer { pass.cancel() }
        other.serves = true
        for _ in 0..<100 where other.counts.registered == 0 { try await Task.sleep(for: .milliseconds(10)) }
        try require(other.counts.registered >= 1, "the in-front pass hands the token to another Mac that starts serving")
        pass.cancel()
        try require(PhoneAgentPush.environment(profile: Data("<key>aps-environment</key>\n\t<string>development</string>".utf8)) == "development"
                     && PhoneAgentPush.environment(profile: nil) == "production", "the token's environment comes from the profile")
    }
    @MainActor private static func phoneAskDenyCheck(mac: PairingEndpoint) async throws {
        let ask = AgentInbox.Ask(id: UUID().uuidString, request: AgentInbox.AskRequest(agent: .claude, sessionID: "s1", cwd: "/tmp",
                                                                                       tool: "Bash", detail: "make"),
                                 createdAt: Date(), expiresAt: Date().addingTimeInterval(55))
        let alert = AgentPush.payload(.ask, ask: ask, mac: mac.pushID)
        guard let userInfo = try JSONSerialization.jsonObject(with: alert) as? [String: Any],
              let push = AgentInbox.PushAsk(userInfo: userInfo) else { throw CheckError.failed("the phone cannot read the Mac's ask alert") }
        try require(push == AgentInbox.PushAsk(id: ask.id, digest: ask.digest, mac: mac.pushID), "the phone reads the pushed id, digest and Mac")
        try require(AgentInbox.PushAsk(userInfo: (try JSONSerialization.jsonObject(with: AgentPush.payload(.ask)) as? [String: Any]) ?? [:]) == nil,
                    "a plain alert has nothing to deny")
        let good: [String: Any] = push.fields
        let broken: [(String, [String: Any])] = [
            ("no digest", good.filter { $0.key != "digest" }),
            ("an extra field", good.merging(["cwd": "/tmp"]) { a, _ in a }),
            ("a number id", good.merging(["id": 7]) { _, b in b }),
            ("an id that is no UUID", good.merging(["id": "ask-1"]) { _, b in b }),
            ("a short digest", good.merging(["digest": String(ask.digest.prefix(63))]) { _, b in b }),
            ("an uppercase digest", good.merging(["digest": ask.digest.uppercased()]) { _, b in b }),
            ("an empty Mac", good.merging(["mac": ""]) { _, b in b }),
        ]
        for (name, fields) in broken {
            try require(AgentInbox.PushAsk(userInfo: ["ask": fields]) == nil, "\(name) is not an ask to deny")
        }

        let other = try PairingEndpoint(host: "100.64.0.10", port: 18741, name: "Other", identity: UUID(), secret: Data(repeating: 3, count: 32))
        let saved = try JSONEncoder().encode(PairedComputers(computers: [PairedComputer(endpoint: other), PairedComputer(endpoint: mac)],
                                                             selectedID: nil))
        let storage = DenyStorage(saved: saved)
        let recorder = DenyRecorder()
        func client(_ endpoint: PairingEndpoint) -> any DarvisClient { RemoteClient(endpoint: endpoint, transport: recorder.transport) }
        var posted: [AgentInbox.PushAsk] = []
        func run(_ info: [AnyHashable: Any], timeout: Duration = .seconds(5)) async -> PhoneAskDeny.Outcome {
            await PhoneAskDeny.run(userInfo: info, deny: { await PhoneAskDeny.deny($0, storage: storage, makeClient: client, timeout: timeout) },
                                   post: { posted.append($0) })
        }

        recorder.reply = .acknowledged
        try require(await run(userInfo) == .denied && posted.isEmpty, "an acknowledged deny posts nothing")
        let calls = recorder.take()
        guard calls.count == 1, case .decideAgentPermission(let id, let digest, let allow) = calls[0].call else {
            throw CheckError.failed("the deny is one decideAgentPermission call")
        }
        try require(id == ask.id && digest == ask.digest && !allow, "the deny carries the pushed id and digest, allow false")
        try require(calls[0].endpoint == mac, "the deny goes to the Mac the alert names, not another saved one")

        recorder.reply = .failure("확인 끝남")
        try require(await run(userInfo) == .unconfirmed && posted == [push], "a refused deny posts exactly one 거절 확인 필요")
        recorder.reply = nil
        posted = []
        try require(await run(userInfo) == .unconfirmed && posted == [push], "an unreachable Mac posts exactly one 거절 확인 필요")
        recorder.delay = .seconds(3)
        recorder.reply = .acknowledged
        posted = []
        try require(await run(userInfo, timeout: .milliseconds(100)) == .unconfirmed && posted == [push],
                    "a Mac slower than the action's time posts exactly one 거절 확인 필요")
        recorder.delay = nil
        storage.locked = true
        posted = []
        try require(await run(userInfo) == .unconfirmed && posted == [push], "unreadable saved Macs post exactly one 거절 확인 필요")
        storage.locked = false
        _ = recorder.take()

        posted = []
        var unknown = userInfo
        unknown["ask"] = push.fields.merging(["mac": String(repeating: "0", count: 16)]) { _, b in b }
        try require(await run(unknown) == .nothingSent && posted.isEmpty, "an unknown Mac: nothing sent, nothing posted")
        var malformed = userInfo
        malformed["ask"] = good.filter { $0.key != "id" }
        try require(await run(malformed) == .nothingSent && posted.isEmpty, "a malformed alert: nothing sent, nothing posted")
        try require(recorder.take().isEmpty, "an unknown Mac or a malformed alert reaches no Mac")

        let notice = PhoneAskDeny.notice(push)
        try require(notice.content.body == PhoneAskDeny.noticeWords && notice.content.title.isEmpty
                    && AgentInbox.PushAsk(userInfo: notice.content.userInfo) == push && notice.identifier.hasSuffix(push.id),
                    "the notice reads 거절 확인 필요, names its request and Mac, and replaces itself for the same request")
        let category = PhoneAskDeny.category()
        try require(category.identifier == AgentInbox.PushAsk.category && category.actions.map(\.title) == ["거절", "열어서 보기"],
                    "the category has 거절 and 열어서 보기 only")
        try require(category.actions[0].options.contains(.destructive) && category.actions[0].options.contains(.authenticationRequired)
                    && !category.actions[0].options.contains(.foreground) && category.actions[1].options.contains(.foreground),
                    "거절 is destructive, needs an unlocked phone and stays in the background; 열어서 보기 opens the app")
    }
}

@MainActor private final class DenyStorage: PhonePairingStorage {
    let saved: Data
    var locked = false
    init(saved: Data) { self.saved = saved }
    func read() throws -> Data? { if locked { throw DarvisError.unpaired }; return saved }
    func write(_ data: Data) throws {}
    func readLegacy() throws -> PairingEndpoint? { nil }
    func removeLegacy() throws {}
}

private final class DenyRecorder: @unchecked Sendable {
    struct Sent { let call: HostCall; let endpoint: PairingEndpoint }
    private let lock = NSLock()
    private var sent: [Sent] = []
    private var answer: HostReply?
    private var wait: Duration?
    var reply: HostReply? { get { lock.withLock { answer } } set { lock.withLock { answer = newValue } } }
    var delay: Duration? { get { lock.withLock { wait } } set { lock.withLock { wait = newValue } } }
    func take() -> [Sent] { lock.withLock { defer { sent = [] }; return sent } }
    var transport: @Sendable (Data, PairingEndpoint) async throws -> Data {
        { [self] payload, endpoint in
            let call = try JSONDecoder().decode(HostCall.self, from: payload)
            let (reply, delay) = lock.withLock { () -> (HostReply?, Duration?) in
                sent.append(Sent(call: call, endpoint: endpoint))
                return (answer, wait)
            }
            if let delay { try await Task.sleep(for: delay) }
            guard let reply else { throw URLError(.cannotConnectToHost) }
            return try JSONEncoder().encode(reply)
        }
    }
}
