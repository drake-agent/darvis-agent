import Foundation
import Darwin
import CryptoKit
import os
import DarvisCore

public struct AgentPushKey: Sendable {
    public let keyID: String
    public let teamID: String
    public let topic: String
    let key: P256.Signing.PrivateKey

    struct File: Codable { var keyID: String; var teamID: String; var topic: String; var environment: String? }

    public enum Load: Sendable {
        case none
        case refused(String)
        case ready(AgentPushKey)
    }

    public init(keyID: String, teamID: String, topic: String, key: P256.Signing.PrivateKey) {
        self.keyID = keyID; self.teamID = teamID; self.topic = topic; self.key = key
    }

    public static func load(directory: URL) -> Load {
        let json = directory.appendingPathComponent("apns.json").path, p8 = directory.appendingPathComponent("apns.p8").path
        var info = stat()
        let hasJSON = lstat(json, &info) == 0, hasP8 = lstat(p8, &info) == 0
        guard hasJSON || hasP8 else { return .none }
        guard hasJSON else { return .refused("apns.json missing") }
        guard hasP8 else { return .refused("apns.p8 missing") }
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(),
              (info.st_mode & 0o777) == 0o700 else { return .refused("key folder is not a 0700 folder of this user") }
        let jsonData: Data, pem: Data
        switch (readPrivate(json), readPrivate(p8)) {
        case (.success(let a), .success(let b)): jsonData = a; pem = b
        case (.failure(let reason), _): return .refused("apns.json \(reason.text)")
        case (_, .failure(let reason)): return .refused("apns.p8 \(reason.text)")
        }
        guard let file = try? JSONDecoder().decode(File.self, from: jsonData) else { return .refused("apns.json is malformed") }
        let topicCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard file.keyID.count == 10, file.keyID.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }),
              file.teamID.count == 10, file.teamID.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }),
              !file.topic.isEmpty, file.topic.count <= 200, file.topic.unicodeScalars.allSatisfy(topicCharacters.contains) else {
            return .refused("apns.json values are malformed")
        }
        guard let key = try? P256.Signing.PrivateKey(pemRepresentation: String(decoding: pem, as: UTF8.self)) else {
            return .refused("apns.p8 is not a P-256 key")
        }
        return .ready(AgentPushKey(keyID: file.keyID, teamID: file.teamID, topic: file.topic, key: key))
    }

    struct Reason: Error { let text: String }

    static func readPrivate(_ path: String) -> Result<Data, Reason> {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .failure(Reason(text: "is unreadable")) }
        guard (info.st_mode & S_IFMT) != S_IFLNK else { return .failure(Reason(text: "is a symlink")) }
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return .failure(Reason(text: "is unreadable")) }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return .failure(Reason(text: "is not a regular file")) }
        guard info.st_uid == getuid() else { return .failure(Reason(text: "belongs to another user")) }
        guard (info.st_mode & 0o777) == 0o600 else { return .failure(Reason(text: "is not mode 0600")) }
        guard info.st_size <= 16_384 else { return .failure(Reason(text: "is too big")) }
        var data = Data(count: Int(info.st_size))
        let count = data.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard count == Int(info.st_size) else { return .failure(Reason(text: "is unreadable")) }
        return .success(data)
    }

    public func jwt(now: Date) throws -> String {
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID], options: [.sortedKeys])
        let claims = try JSONSerialization.data(withJSONObject: ["iss": teamID, "iat": Int(now.timeIntervalSince1970)], options: [.sortedKeys])
        let input = Self.base64URL(header) + "." + Self.base64URL(claims)
        let signature = try key.signature(for: Data(input.utf8))
        return input + "." + Self.base64URL(signature.rawRepresentation)
    }

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public final class AgentPushTokens: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var token: String
        public var environment: String
        public var pairing: String
        public var at: Date
    }
    public static let limit = 8
    public static let environments = ["development", "production"]
    public let file: URL
    private let lock = NSLock()

    public init(file: URL) { self.file = file }

    public static func pairingID(_ endpoint: PairingEndpoint) -> String { endpoint.pushID }

    public func all(pairing: String?) -> [Entry] {
        guard let pairing else { return [] }
        return lock.withLock { stored() }.filter { $0.pairing == pairing }
    }

    public func add(_ token: Data, environment: String, pairing: String, now: Date) throws {
        guard (32...100).contains(token.count), Self.environments.contains(environment) else { throw DarvisError.invalidRequest }
        let hex = token.hex
        try lock.withLock {
            let next = [Entry(token: hex, environment: environment, pairing: pairing, at: now)] + stored().filter { $0.token != hex }
            try write(Array(next.prefix(Self.limit)))
        }
    }

    public func remove(_ token: Data) throws { try remove(hex: token.hex) }

    public func remove(hex: String) throws {
        try lock.withLock {
            let list = stored()
            if list.contains(where: { $0.token == hex }) { try write(list.filter { $0.token != hex }) }
        }
    }

    public func keep(pairing: String?) throws {
        try lock.withLock {
            let list = stored()
            let kept = list.filter { $0.pairing == pairing }
            if kept.count != list.count || (kept.isEmpty && FileManager.default.fileExists(atPath: file.path)) { try write(kept) }
        }
    }

    private func stored() -> [Entry] {
        guard case .success(let data) = AgentPushKey.readPrivate(file.path),
              let list = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return Array(list.prefix(Self.limit))
    }

    private func write(_ list: [Entry]) throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try ProtectedFile.replace(file, with: try JSONEncoder().encode(list), protectionClass: ProtectedFile.untilFirstUnlock)
    }
}

package struct AgentPushSpells: Sendable {
    package enum Alert: Equatable, Sendable {
        case ask, waiting
        case courierEnroll, courierSecret
    }
    package struct Raised: Equatable, Sendable {
        package let session: String
        package let alert: Alert
        package var ask: AgentInbox.Ask?
        package var collapse: String?
        package var replaces = false
        package init(session: String, alert: Alert, ask: AgentInbox.Ask? = nil, collapse: String? = nil) {
            self.session = session; self.alert = alert; self.ask = ask; self.collapse = collapse
        }
    }
    private var primed = false
    private var openAsks: [String: String] = [:]
    private var states: [String: AgentInbox.State] = [:]
    private var alerted: Set<String> = []
    private var spellAsks: [String: Set<String>] = [:]

    package init() {}

    package mutating func prime(_ snapshot: AgentInbox.Snapshot, asks: [AgentInbox.Ask]) {
        guard !primed else { return }
        primed = true
        for session in snapshot.sessions {
            states[session.id] = session.state
            guard session.state.needsYou else { continue }
            alerted.insert(session.id)
            spellAsks[session.id, default: []].insert(Self.beforeStart)
        }
        for ask in asks {
            openAsks[ask.id] = Self.key(ask)
            alerted.insert(Self.key(ask))
            spellAsks[Self.key(ask), default: []].insert(ask.id)
        }
    }

    package mutating func asks(_ list: [AgentInbox.Ask]) -> [Raised] {
        var alerts: [Raised] = []
        let open = Set(list.map(\.id))
        for ask in list where openAsks[ask.id] == nil {
            let key = Self.key(ask)
            let earlier = spellAsks[key] ?? []
            if !alerted.contains(key) || (!earlier.isEmpty && earlier.isDisjoint(with: open)) {
                alerts.append(Raised(session: key, alert: .ask, ask: ask))
                alerted.insert(key)
            }
            spellAsks[key, default: []].insert(ask.id)
        }
        openAsks = Dictionary(list.map { ($0.id, Self.key($0)) }, uniquingKeysWith: { first, _ in first })
        return alerts
    }

    package func isListed(_ id: String) -> Bool { openAsks[id] != nil }

    package func isOpen(_ session: String) -> Bool {
        states[session]?.needsYou == true || openAsks.values.contains(session)
    }

    package mutating func snapshot(_ snapshot: AgentInbox.Snapshot) -> [Raised] {
        var alerts: [Raised] = []
        var next: [String: AgentInbox.State] = [:]
        for session in snapshot.sessions {
            next[session.id] = session.state
            let entered = states[session.id] != session.state && !alerted.contains(session.id)
            if entered, session.state == .waiting {
                alerts.append(Raised(session: session.id, alert: .waiting))
                alerted.insert(session.id)
            } else if entered, session.state == .blocked, session.agent == .claude {
                alerts.append(Raised(session: session.id, alert: .ask))
                alerted.insert(session.id)
            } else if !session.state.needsYou {
                alerted.remove(session.id)
            }
        }
        alerted = alerted.filter { next[$0] != nil }
        spellAsks = spellAsks.filter { alerted.contains($0.key) }
        states = next
        return alerts
    }

    package static func key(_ ask: AgentInbox.Ask) -> String { "\(ask.agent.rawValue):\(ask.sessionID)" }
    private static let beforeStart = "<before-start>"
}

public final class AgentPush: @unchecked Sendable {
    public typealias Send = @Sendable (URLRequest, Data) async throws -> (status: Int, reason: String?)
    public static let shared = AgentPush()
    public static let askWords = "Claude Code · \(StatusWord.awaitingApproval)"
    public static let waitingWords = "Claude Code · \(StatusWord.awaitingAnswer)"
    public static let courierEnrollWords = "Courier 연결 \(StatusWord.waiting)"
    public static let courierSecretWords = "Courier 키 넣기 \(StatusWord.waiting)"
    public static let courierCategory = "DARVIS_COURIER_ASK"

    public static func defaultDirectory(support: URL = DarvisProfile.supportDirectory) -> URL {
        support.appendingPathComponent("agent-push", isDirectory: true)
    }

    public let directory: URL
    public let tokens: AgentPushTokens
    public let decisionTokens: AgentPushTokens
    private let send: Send
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void
    private let lock = NSLock()
    private var pairing: String?
    private var spells = AgentPushSpells()
    private var jwt: (token: String, keyID: String, at: Date)?
    private var lastKeyNote: String?
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var pending: [String: AgentPushSpells.Raised] = [:]
    private var deskAsks: [String: AgentInbox.Ask] = [:]
    private var holds: [String: UUID] = [:]
    private let askHold: Duration
    private var plainSent: [String: String] = [:]
    private var decisionChain: Task<Void, Never>?

    public init(directory: URL = AgentPush.defaultDirectory(), send: @escaping Send = AgentPush.urlSession,
                now: @escaping @Sendable () -> Date = { Date() }, // pattern-ok:
                askHold: Duration = .seconds(1),
                log: @escaping @Sendable (String) -> Void = { AgentPush.logger.notice("\($0, privacy: .public)") }) {
        self.directory = directory
        self.tokens = AgentPushTokens(file: directory.appendingPathComponent("tokens.json"))
        self.decisionTokens = AgentPushTokens(file: directory.appendingPathComponent("decision-tokens.json"))
        self.send = send; self.now = now; self.askHold = askHold; self.log = log
    }

    public static let logger = Logger(subsystem: "app.darvis", category: "AgentPush")

    public func pairingStarted(_ endpoint: PairingEndpoint, fresh: Bool) {
        let id = AgentPushTokens.pairingID(endpoint)
        lock.withLock { pairing = id; if fresh { pending = [:] } }
        do { try tokens.keep(pairing: fresh ? nil : id) } catch { log("agent push: token file not cleared") }
        do { try decisionTokens.keep(pairing: fresh ? nil : id) } catch { log("decision push: token file not cleared") }
    }

    public func pairingStopped() {
        lock.withLock { pairing = nil; pending = [:] }
        do { try tokens.keep(pairing: nil) } catch { log("agent push: token file not cleared") }
        do { try decisionTokens.keep(pairing: nil) } catch { log("decision push: token file not cleared") }
    }

    public func register(_ token: Data, environment: String) throws {
        guard let pairing = lock.withLock({ pairing }) else { throw DarvisError.invalidRequest }
        let at = now()
        let due = try lock.withLock { () -> [AgentPushSpells.Raised] in
            try tokens.add(token, environment: environment, pairing: pairing, now: at)
            defer { pending = [:] }
            return pending.filter { spells.isOpen($0.key) }.map(\.value)
        }
        for raised in due { deliver(raised) }
    }

    public func unregister(_ token: Data) throws {
        guard (32...100).contains(token.count) else { throw DarvisError.invalidRequest }
        try tokens.remove(token)
    }

    public func registerDecision(_ token: Data, environment: String) throws {
        guard let pairing = lock.withLock({ pairing }) else { throw DarvisError.invalidRequest }
        try decisionTokens.add(token, environment: environment, pairing: pairing, now: now())
    }

    public func unregisterDecision(_ token: Data) throws {
        guard lock.withLock({ pairing }) != nil, (32...100).contains(token.count) else { throw DarvisError.invalidRequest }
        try decisionTokens.remove(token)
    }

    public var isPaired: Bool { lock.withLock { pairing != nil } }

    public func prime(_ snapshot: AgentInbox.Snapshot, asks: [AgentInbox.Ask]) {
        lock.withLock { spells.prime(snapshot, asks: asks) }
    }

    public func asksChanged(_ asks: [AgentInbox.Ask]) {
        let alerts = lock.withLock { () -> [AgentPushSpells.Raised] in
            defer { dropEnded() }
            let fresh = asks.filter { !spells.isListed($0.id) }
            var alerts = spells.asks(asks)
            deskAsks = Dictionary(asks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for ask in fresh {
                let key = AgentPushSpells.key(ask)
                if pending[key]?.alert == .ask, pending[key]?.ask == nil { pending[key]?.ask = ask }
                if let collapse = plainSent.removeValue(forKey: key) {
                    alerts.removeAll { $0.session == key }
                    var replacement = AgentPushSpells.Raised(session: key, alert: .ask, ask: ask, collapse: collapse)
                    replacement.replaces = true
                    alerts.append(replacement)
                    continue
                }
                guard holds.removeValue(forKey: key) != nil else { continue }
                alerts.removeAll { $0.session == key }
                alerts.append(AgentPushSpells.Raised(session: key, alert: .ask, ask: ask))
            }
            return alerts
        }
        for alert in alerts { deliver(alert) }
    }

    public func courierAsked(_ ask: CourierPhone.Ask) {
        deliver(AgentPushSpells.Raised(session: "courier:\(ask.id)", alert: ask.kind == .enroll ? .courierEnroll : .courierSecret))
    }

    public func snapshotChanged(_ snapshot: AgentInbox.Snapshot) {
        let (alerts, held) = lock.withLock { () -> ([AgentPushSpells.Raised], [(String, UUID)]) in
            defer { dropEnded() }
            var alerts: [AgentPushSpells.Raised] = [], held: [(String, UUID)] = []
            for raised in spells.snapshot(snapshot) {
                if raised.alert == .ask, raised.ask == nil {
                    let hold = UUID()
                    holds[raised.session] = hold
                    held.append((raised.session, hold))
                } else {
                    alerts.append(raised)
                }
            }
            return (alerts, held)
        }
        for alert in alerts { deliver(alert) }
        for (session, hold) in held { startHold(session, hold) }
    }

    private func startHold(_ session: String, _ hold: UUID) {
        let wait = askHold
        lock.lock()
        defer { lock.unlock() }
        tasks[hold] = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self else { return }
            defer { _ = self.lock.withLock { self.tasks.removeValue(forKey: hold) } }
            let collapse = hold.uuidString
            let due = self.lock.withLock { () -> Bool in
                guard self.holds[session] == hold else { return false }
                self.holds[session] = nil
                guard self.spells.isOpen(session) else { return false }
                self.plainSent[session] = collapse
                return true
            }
            if due { self.deliver(AgentPushSpells.Raised(session: session, alert: .ask, collapse: collapse)) }
        }
    }

    private func dropEnded() {
        pending = pending.filter { spells.isOpen($0.key) }
        plainSent = plainSent.filter { spells.isOpen($0.key) }
    }

    package static func payload(_ alert: AgentPushSpells.Alert, ask: AgentInbox.Ask? = nil, mac: String? = nil) -> Data {
        let words: String
        switch alert {
        case .ask: words = askWords
        case .waiting: words = waitingWords
        case .courierEnroll: words = courierEnrollWords
        case .courierSecret: words = courierSecretWords
        }
        var aps: [String: Any] = ["alert": ["body": words], "sound": "default"]
        var object: [String: Any] = [:]
        if alert == .courierEnroll || alert == .courierSecret {
            aps["category"] = courierCategory
            if let mac { object[CourierPhone.pushKey] = ["mac": mac] }
        }
        if alert == .ask, let ask, ask.macOnly != true, let mac {
            aps["category"] = AgentInbox.PushAsk.category
            object[AgentInbox.PushAsk.key] = AgentInbox.PushAsk(id: ask.id, digest: ask.digest, mac: mac).fields
        }
        object["aps"] = aps
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    public static func host(environment: String) -> String {
        environment == "production" ? "api.push.apple.com" : "api.sandbox.push.apple.com"
    }

    private func readyKey() -> AgentPushKey? {
        switch AgentPushKey.load(directory: directory) {
        case .none:
            lock.withLock { lastKeyNote = nil }
            return nil
        case .refused(let reason):
            let first = lock.withLock { () -> Bool in
                defer { lastKeyNote = reason }
                return lastKeyNote != reason
            }
            if first { log("agent push off: \(reason)") }
            return nil
        case .ready(let loaded):
            lock.withLock { lastKeyNote = nil }
            return loaded
        }
    }

    private func deliver(_ raised: AgentPushSpells.Raised) {
        let alert = raised.alert
        guard let key = readyKey() else { return }
        let (list, body) = lock.withLock { () -> ([AgentPushTokens.Entry], Data) in
            let list = self.tokens.all(pairing: pairing)
            if list.isEmpty, pairing != nil {
                var held = raised
                held.replaces = false
                pending[raised.session] = held
            }
            let ask = raised.ask.flatMap { deskAsks[$0.id] == $0 ? $0 : nil }
            if raised.replaces, ask == nil { return ([], Data()) }
            return (list, Self.payload(alert, ask: ask, mac: pairing))
        }
        guard !list.isEmpty else {
            if !body.isEmpty { log("agent push held: no iPhone registered yet") }
            return
        }
        guard let bearer = bearer(key) else { log("agent push failed: token signing"); return }
        startSends(list, body: body, key: key, bearer: bearer, collapse: raised.collapse, tokens: tokens, label: "agent push")
    }

    public func sendDecision(_ item: DecisionPingItem) {
        guard !SecretText.isSecret(item.title), !SecretText.isSecret(item.body) else { log("decision push: skipped, secret-looking text"); return }
        guard let key = readyKey() else { return }
        let list = lock.withLock { decisionTokens.all(pairing: pairing) }
        guard !list.isEmpty else { return }
        guard let body = DecisionPingPush.payload(item) else { log("decision push: payload too big"); return }
        guard let bearer = bearer(key) else { log("decision push failed: token signing"); return }
        startSends(list, body: body, key: key, bearer: bearer, collapse: item.id, tokens: decisionTokens, label: "decision push", chained: true)
    }

    private func startSends(_ list: [AgentPushTokens.Entry], body: Data, key: AgentPushKey, bearer: String, collapse: String?,
                            tokens: AgentPushTokens, label: String, chained: Bool = false) {
        let send = send, log = log
        let id = UUID()
        lock.lock()
        defer { lock.unlock() }
        let before = chained ? decisionChain : nil
        let task = Task { [weak self] in
            defer { if let self { _ = self.lock.withLock { self.tasks.removeValue(forKey: id) } } }
            await before?.value
            for (index, entry) in list.enumerated() {
                guard let url = URL(string: "https://\(Self.host(environment: entry.environment))/3/device/\(entry.token)") else { continue }
                var request = URLRequest(url: url, timeoutInterval: 15)
                request.httpMethod = "POST"
                request.setValue("bearer \(bearer)", forHTTPHeaderField: "authorization")
                request.setValue(key.topic, forHTTPHeaderField: "apns-topic")
                request.setValue("alert", forHTTPHeaderField: "apns-push-type")
                request.setValue("10", forHTTPHeaderField: "apns-priority")
                if let collapse { request.setValue(collapse, forHTTPHeaderField: "apns-collapse-id") }
                do {
                    let result = try await send(request, body)
                    log("\(label) \(index + 1)/\(list.count): \(result.status)\(result.reason.map { " \($0)" } ?? "")")
                    if result.status == 410 || ["BadDeviceToken", "Unregistered"].contains(result.reason ?? "") {
                        try? tokens.remove(hex: entry.token)
                    }
                } catch {
                    log("\(label) \(index + 1)/\(list.count): failed")
                }
            }
        }
        tasks[id] = task
        if chained { decisionChain = task }
    }

    package func bearer(_ key: AgentPushKey) -> String? {
        let time = now()
        if let jwt = lock.withLock({ jwt }), jwt.keyID == key.keyID, time.timeIntervalSince(jwt.at) < 2_400, time >= jwt.at {
            return jwt.token
        }
        guard let made = try? key.jwt(now: time) else { return nil }
        lock.withLock { jwt = (made, key.keyID, time) }
        return made
    }

    public func settle() async {
        while case let pending = lock.withLock({ Array(tasks.values) }), !pending.isEmpty {
            for task in pending { await task.value }
        }
    }

    public static let urlSession: Send = { request, body in
        var request = request
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reason = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["reason"] as? String
        return (status, reason.map { String($0.prefix(40)).filter { $0.isLetter } })
    }
}
