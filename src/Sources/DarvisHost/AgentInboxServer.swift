import Foundation
import Darwin
import Security
import DarvisCore

public actor AgentInboxStore {
    public let file: URL
    public private(set) var snapshot: AgentInbox.Snapshot
    public nonisolated let loaded: AgentInbox.Snapshot

    public nonisolated let saveDelay: Duration
    private var dirty = false
    private var pendingSave: Task<Void, Never>?
    private var closed = false
    public private(set) var saveCount = 0

    public init(file: URL, saveDelay: Duration = .seconds(1)) {
        self.file = file
        self.saveDelay = saveDelay
        var sessions: [AgentInbox.Session] = []
        let extendedFile = Self.extendedFile(for: file)
        if let extData = try? Data(contentsOf: extendedFile), extData.count <= 4_000_000,
           let extSaved = try? JSONDecoder.inbox.decode(AgentInbox.Snapshot.self, from: extData) {
            sessions.append(contentsOf: extSaved.sessions)
        }
        if let data = try? Data(contentsOf: file), data.count <= 4_000_000,
           let saved = try? JSONDecoder.inbox.decode(AgentInbox.Snapshot.self, from: data) {
            let existingIDs = Set(sessions.map(\.id))
            sessions.append(contentsOf: saved.sessions.filter { !existingIDs.contains($0.id) })
        }
        loaded = AgentInbox.Snapshot(sessions: sessions)
        snapshot = loaded
    }

    public static func extendedFile(for file: URL) -> URL {
        let base = file.deletingPathExtension().lastPathComponent
        let ext = file.pathExtension.isEmpty ? "json" : file.pathExtension
        return file.deletingLastPathComponent().appendingPathComponent("\(base)-v2.\(ext)")
    }

    public static func defaultFile(support: URL = DarvisProfile.supportDirectory) -> URL {
        support.appendingPathComponent("agent-inbox", isDirectory: true).appendingPathComponent("sessions.json")
    }

    private var marks: [String: Int] = [:]
    private var lastMark = 0
    private struct Hold {
        let key: String
        let prior: AgentInbox.Session?
        let priorHold: Int?
        var ended = false
    }
    private var holds: [Int: Hold] = [:]

    @discardableResult
    public func apply(_ event: AgentInbox.Event, now: Date = Date()) -> AgentInbox.Snapshot {
        let key = Self.key(event)
        holds = holds.filter { $0.value.key != key }
        mark(key)
        return commit(snapshot.applying(event, now: now))
    }

    public func hold(_ event: AgentInbox.Event, now: Date = Date()) -> Int {
        let key = Self.key(event)
        let prior = snapshot.sessions.first { $0.id == key }
        let priorHold = marks[key].flatMap { holds[$0] == nil ? nil : $0 }
        let mark = mark(key)
        holds[mark] = Hold(key: key, prior: prior, priorHold: priorHold)
        commit(snapshot.applying(event, now: now))
        return mark
    }

    @discardableResult
    public func endHold(_ mark: Int) -> AgentInbox.Snapshot {
        guard var hold = holds[mark] else { return snapshot }
        hold.ended = true
        holds[mark] = hold
        guard marks[hold.key] == mark, let index = snapshot.sessions.firstIndex(where: { $0.id == hold.key }) else { return snapshot }
        var restored = hold.prior, under = hold.priorHold
        while let next = under, let below = holds[next], below.ended {
            restored = below.prior
            under = below.priorHold
        }
        if let under, holds[under] != nil {
            marks[hold.key] = under
        } else {
            holds = holds.filter { $0.value.key != hold.key }
            self.mark(hold.key)
        }
        var next = snapshot
        if let restored { next.sessions[index] = restored } else { next.sessions.remove(at: index) }
        return commit(next)
    }

    var saved: AgentInbox.Snapshot {
        var next = snapshot
        next.sessions = snapshot.sessions.compactMap { session in
            guard let mark = marks[session.id], var hold = holds[mark] else { return session }
            while let under = hold.priorHold, let below = holds[under] { hold = below }
            return hold.prior
        }
        return next
    }

    private static func key(_ event: AgentInbox.Event) -> String { "\(event.agent.rawValue):\(event.sessionID)" }

    @discardableResult
    private func mark(_ key: String) -> Int {
        lastMark += 1
        marks[key] = lastMark
        return lastMark
    }

    @discardableResult
    private func commit(_ next: AgentInbox.Snapshot) -> AgentInbox.Snapshot {
        guard next != snapshot else { return snapshot }
        snapshot = next
        dirty = true
        if closed { flush() }
        else if pendingSave == nil {
            let delay = saveDelay
            pendingSave = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await self?.flush()
            }
        }
        return snapshot
    }

    public func close() {
        closed = true
        flush()
    }

    public func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard dirty else { return }
        do { try save(); dirty = false } catch {}
    }

    func save() throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let current = saved
        let legacySnapshot = AgentInbox.Snapshot(sessions: current.sessions.filter { $0.agent != .agy })
        let extendedSnapshot = AgentInbox.Snapshot(sessions: current.sessions.filter { $0.agent == .agy })
        let extFile = Self.extendedFile(for: file)
        if !extendedSnapshot.sessions.isEmpty {
            let extData = try JSONEncoder.inbox.encode(extendedSnapshot)
            try ProtectedFile.replace(extFile, with: extData, protectionClass: ProtectedFile.untilFirstUnlock)
        }
        let data = try JSONEncoder.inbox.encode(legacySnapshot)
        try ProtectedFile.replace(file, with: data, protectionClass: ProtectedFile.untilFirstUnlock)
        if extendedSnapshot.sessions.isEmpty, FileManager.default.fileExists(atPath: extFile.path) {
            try? FileManager.default.removeItem(at: extFile)
        }
        saveCount += 1
    }
}

private final class SyncResult<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?
    func set(_ value: Value) { lock.withLock { stored = value } }
    var value: Value? { lock.withLock { stored } }
}

enum AgentInboxFiles {
    static func writeTemporary(_ data: Data, beside file: URL, mode: mode_t) throws -> URL {
        let temporary = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).tmp-\(UUID().uuidString.prefix(8))")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else { throw DarvisError.transport("에이전트 세션 저장 실패") }
        let wrote = data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let count = write(fd, raw.baseAddress! + offset, raw.count - offset)
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        let synced = fchmod(fd, mode) == 0 && fsync(fd) == 0
        close(fd)
        guard wrote, synced else {
            unlink(temporary.path)
            throw DarvisError.transport("에이전트 세션 저장 실패")
        }
        return temporary
    }

    enum Swap {
        case swapped
        case created
        case collided
    }

    static func swap(_ temporary: URL, into file: URL) throws -> Swap {
        if renamex_np(temporary.path, file.path, UInt32(RENAME_SWAP)) == 0 { return .swapped }
        guard errno == ENOENT else { throw DarvisError.transport("설정 파일 바꾸기 실패") }
        if renamex_np(temporary.path, file.path, UInt32(RENAME_EXCL)) == 0 { return .created }
        if errno == EEXIST { return .collided }
        throw DarvisError.transport("설정 파일 바꾸기 실패")
    }
}

extension JSONEncoder {
    static var inbox: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var inbox: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

public final class AgentInboxServer: @unchecked Sendable {
    private let support: URL
    private let store: AgentInboxStore
    private let onChange: @Sendable (AgentInbox.Snapshot) -> Void
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var endpoint: AgentInbox.Endpoint?
    private var open = 0
    private let desk: AgentPermissionDesk
    private let courier: CourierDesk
    private let askWait: TimeInterval
    private let decisionWait: TimeInterval
    package static let maxOpen = AgentPermissionDesk.maxOpen + CourierDesk.maxOpen + 4
    static let maxHeadBytes = 8 * 1024
    static let readTimeout: TimeInterval = 2

    public init(support: URL = DarvisProfile.supportDirectory, store: AgentInboxStore,
                desk: AgentPermissionDesk = .shared, courier: CourierDesk = .shared, askWait: TimeInterval = AgentInbox.askWait,
                decisionWait: TimeInterval = AgentInbox.decisionWait,
                now: @escaping @Sendable () -> Date = { Date() },
                onChange: @escaping @Sendable (AgentInbox.Snapshot) -> Void) {
        self.support = support; self.store = store; self.desk = desk; self.courier = courier; self.askWait = askWait; self.now = now
        self.decisionWait = decisionWait
        self.onChange = onChange
    }

    deinit { stop() }

    public var currentEndpoint: AgentInbox.Endpoint? { lock.withLock { endpoint } }
    public var endpointURL: URL { AgentInbox.endpointURL(support: support) }

    @discardableResult
    public func start() throws -> AgentInbox.Endpoint {
        if let endpoint = currentEndpoint { return endpoint }
        let token = try Self.token(support: support)
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw DarvisError.transport("에이전트 세션 받기 열기 실패") }
        var on: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) }
        }
        guard bound == 0, named == 0, listen(listener, 16) == 0 else {
            close(listener)
            throw DarvisError.transport("에이전트 세션 받기 열기 실패")
        }
        _ = fcntl(listener, F_SETFL, O_NONBLOCK)
        let next = AgentInbox.Endpoint(port: UInt16(bigEndian: actual.sin_port), token: token, pid: getpid())
        do {
            try Self.writeEndpoint(next, to: endpointURL)
        } catch {
            close(listener)
            throw error
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .global())
        source.setEventHandler { [weak self] in self?.acceptAll(listener) }
        source.setCancelHandler { close(listener) }
        lock.withLock { self.source = source; self.endpoint = next }
        source.resume()
        return next
    }

    public func stop() {
        let (source, endpoint) = lock.withLock { () -> (DispatchSourceRead?, AgentInbox.Endpoint?) in
            defer { self.source = nil; self.endpoint = nil }
            return (self.source, self.endpoint)
        }
        guard let source else { return }
        source.cancel()
        if let endpoint, AgentInbox.readEndpoint(endpointURL) == endpoint { unlink(endpointURL.path) }
    }

    static func token(support: URL) throws -> String {
        let folder = support.appendingPathComponent("agent-inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("token")
        var info = stat()
        if lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(), (info.st_mode & 0o077) == 0,
           let text = try? String(contentsOf: file, encoding: .utf8),
           text.count == 64, text.allSatisfy({ $0.isHexDigit }) {
            return text
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw DarvisError.transport("에이전트 세션 받기 열기 실패")
        }
        let token = Data(bytes).hex
        unlink(file.path)
        try ProtectedFile.replace(file, with: Data(token.utf8), protectionClass: ProtectedFile.untilFirstUnlock)
        return token
    }

    static func writeEndpoint(_ endpoint: AgentInbox.Endpoint, to url: URL) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(folder.path, 0o700) == 0 else { throw DarvisError.transport("에이전트 세션 받기 폴더 권한 실패") }
        try ProtectedFile.replace(url, with: try JSONEncoder().encode(endpoint), protectionClass: ProtectedFile.untilFirstUnlock)
    }

    private func acceptAll(_ listener: Int32) {
        while true {
            let connection = accept(listener, nil, nil)
            guard connection >= 0 else { return }
            let admitted = lock.withLock { () -> Bool in
                guard open < Self.maxOpen else { return false }
                open += 1
                return true
            }
            guard admitted else { close(connection); continue }
            _ = fcntl(connection, F_SETFL, 0)
            var on: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var limit = timeval(tv_sec: Int(Self.readTimeout), tv_usec: 0)
            setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            DispatchQueue.global().async { [self] in
                defer { close(connection); lock.withLock { open -= 1 } }
                serve(connection)
            }
        }
    }

    private func serve(_ connection: Int32) {
        let deadline = Deadline(seconds: Self.readTimeout)
        var status: Int
        var body = Data()
        var delivery: AgentPermissionDesk.DecisionDelivery?
        switch Self.readRequest(connection, token: currentEndpoint?.token ?? "", deadline: deadline) {
        case .failure(let refusal): status = refusal.code
        case .success(.event(let event)):
            apply(event)
            status = 204
        case .success(.ask(let request)):
            (status, body) = holdAsk(request, connection: connection, delivery: &delivery)
        case .success(.courierAsk(let ask)):
            status = [.opened: 202, .invalid: 400, .duplicate: 409, .full: 503][courier.open(ask)] ?? 400
        case .success(.courierWait(let id)):
            switch courier.wait(id, deadline: Deadline(seconds: CourierDesk.maxWait)) {
            case .answer(let answer): (status, body) = (200, answer)
            case .none: status = 204
            case .gone: status = 410
            }
        case .success(.courierResult(let id, let outcome)):
            status = courier.result(id, outcome: outcome) ? 204 : 410
        case .success(.decisionAck(let wire)):
            status = desk.acknowledge(wire) ? 204 : 410
        }
        let reason = [200: "OK", 202: "Accepted", 204: "No Content", 409: "Conflict", 410: "Gone", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
                      405: "Method Not Allowed", 408: "Request Timeout", 411: "Length Required", 413: "Content Too Large",
                      503: "Service Unavailable"][status] ?? "Error"
        var reply = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\n".utf8)
        if !body.isEmpty { reply.append(Data("Content-Type: application/json\r\n".utf8)) }
        reply.append(Data("Connection: close\r\n\r\n".utf8))
        reply.append(body)
        Self.deliver(reply, to: connection, delivery: delivery, desk: desk)
    }

    @discardableResult
    package static func deliver(_ reply: Data, to connection: Int32, delivery: AgentPermissionDesk.DecisionDelivery?,
                                desk: AgentPermissionDesk) -> Bool {
        let written = (delivery == nil || peerOpen(connection)) && reply.withUnsafeBytes { bytes -> Bool in
            var sent = 0
            while sent < bytes.count {
                let count = send(connection, bytes.baseAddress! + sent, bytes.count - sent, 0)
                if count <= 0 { return false }
                sent += count
            }
            return true
        }
        if let delivery, !written { desk.releaseDelivery(delivery) }
        return written
    }

    private func holdAsk(_ request: AgentInbox.AskRequest, connection: Int32,
                         delivery: inout AgentPermissionDesk.DecisionDelivery?) -> (Int, Data) {
        if request.isDecision, request.withdraw == true {
            desk.withdrawDecision(request)
            return (204, Data())
        }
        if !request.isDecision { apply(request.event) }
        let start = now()
        let wait = request.hold(permissionWait: askWait, decisionWait: decisionWait)
        if request.isDecision { return holdDecision(request, now: start, wait: wait, connection: connection, delivery: &delivery) }
        guard let ask = desk.openAsk(request, now: start, wait: wait) else { return (503, Data()) }
        let decision = desk.waitForDecision(ask.id, deadline: Date().addingTimeInterval(wait)) { Self.peerOpen(connection) }
        guard let decision else { return (204, Data()) }
        if decision == .allow {
            apply(AgentInbox.Event(agent: request.agent, sessionID: request.sessionID, cwd: request.cwd, state: .working, hook: "PermissionRequest"))
        }
        let reply = AgentInbox.AskReply(decision: decision, inputSHA256: ask.input.map(AgentInbox.inputSHA256))
        return (200, (try? JSONEncoder().encode(reply)) ?? Data())
    }

    private func holdDecision(_ request: AgentInbox.AskRequest, now start: Date, wait: TimeInterval, connection: Int32,
                              delivery: inout AgentPermissionDesk.DecisionDelivery?) -> (Int, Data) {
        func reply(_ decision: AgentInbox.Decision, _ handedOut: AgentPermissionDesk.DecisionDelivery?) -> (Int, Data) {
            let answer = handedOut.flatMap { desk.answerText(for: $0) }
            return (200, (try? JSONEncoder().encode(AgentInbox.AskReply(decision: decision, delivery: handedOut?.wire, answer: answer))) ?? Data())
        }
        switch desk.openDecision(request, now: start) {
        case nil: return (503, Data())
        case .answered(let decision, let handedOut)?:
            delivery = handedOut
            return reply(decision, handedOut)
        case .waiting(let ask)?:
            let store = self.store, event = request.event
            let marking = Task.detached { await store.hold(event, now: start) }
            _ = sync { _ in await marking.value }
            let taken = desk.waitForAnswer(ask.id, deadline: Date().addingTimeInterval(wait), alive: { Self.peerOpen(connection) }) // pattern-ok:
            if taken?.0 == .allow {
                let working = AgentInbox.Event(agent: request.agent, sessionID: request.sessionID, cwd: request.cwd, state: .working, hook: "PermissionRequest")
                let at = now()
                _ = sync { store in
                    _ = await marking.value
                    return await store.apply(working, now: at)
                }
            } else {
                _ = sync { await $0.endHold(await marking.value) }
            }
            guard let taken else { return (202, Data()) }
            delivery = taken.1
            return reply(taken.0, taken.1)
        }
    }

    private func apply(_ event: AgentInbox.Event) {
        let at = now()
        _ = sync { await $0.apply(event, now: at) }
    }

    private func sync<Value: Sendable>(_ body: @escaping @Sendable (AgentInboxStore) async -> Value) -> Value? {
        let store = self.store, onChange = self.onChange
        let semaphore = DispatchSemaphore(value: 0)
        let result = SyncResult<Value>()
        Task.detached {
            let value = await body(store)
            onChange(await store.snapshot)
            result.set(value)
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 2)
        return result.value
    }

    static func peerOpen(_ connection: Int32) -> Bool {
        var poller = pollfd(fd: connection, events: Int16(POLLIN), revents: 0)
        guard poll(&poller, 1, 0) == 1 else { return true }
        if poller.revents & Int16(POLLHUP | POLLERR) != 0 { return false }
        var byte: UInt8 = 0
        return recv(connection, &byte, 1, MSG_PEEK | MSG_DONTWAIT) != 0
    }

    enum Request {
        case event(AgentInbox.Event)
        case ask(AgentInbox.AskRequest)
        case courierAsk(Data)
        case courierWait(String)
        case courierResult(String, String)
        case decisionAck(String)
    }

    private struct CourierID: Decodable { var id: String }
    private struct CourierOutcome: Decodable { var id: String; var outcome: String }

    static func readRequest(_ connection: Int32, token: String, deadline: Deadline) -> Result<Request, RefusalCode> {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var headEnd: Range<Data.Index>?
        while headEnd == nil {
            guard !deadline.expired else { return .failure(408) }
            let got = recv(connection, &chunk, chunk.count, 0)
            guard got > 0 else { return .failure(408) }
            buffer.append(contentsOf: chunk[0..<got])
            headEnd = buffer.range(of: Data("\r\n\r\n".utf8))
            if headEnd == nil, buffer.count > maxHeadBytes { return .failure(413) }
        }
        guard let headEnd, headEnd.lowerBound <= maxHeadBytes else { return .failure(413) }
        let head = String(decoding: buffer[buffer.startIndex..<headEnd.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return .failure(400) }
        guard requestLine[0] == "POST" else { return .failure(405) }
        let path = String(requestLine[1])
        let isAsk = path == AgentInbox.askPath
        let courierPaths = [CourierPhone.askPath, CourierPhone.waitPath, CourierPhone.resultPath]
        guard isAsk || path == AgentInbox.eventPath || path == AgentInbox.decisionAckPath || courierPaths.contains(path) else {
            return .failure(404)
        }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .failure(400) }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard headers[name] == nil else { return .failure(400) }
            headers[name] = value
        }
        guard headers["origin"] == nil else { return .failure(403) }
        guard !token.isEmpty, let given = headers[AgentInbox.tokenHeader.lowercased()], constantTimeEqual(given, token) else {
            return .failure(401)
        }
        guard headers["transfer-encoding"] == nil else { return .failure(400) }
        guard let lengthText = headers["content-length"], let length = Int(lengthText), length >= 0 else { return .failure(411) }
        guard length <= AgentInbox.maxBodyBytes else { return .failure(413) }
        var body = Data(buffer[headEnd.upperBound...])
        guard body.count <= length else { return .failure(400) }
        while body.count < length {
            guard !deadline.expired else { return .failure(408) }
            let got = recv(connection, &chunk, min(chunk.count, length - body.count), 0)
            guard got > 0 else { return .failure(408) }
            body.append(contentsOf: chunk[0..<got])
        }
        switch path {
        case CourierPhone.askPath: return .success(.courierAsk(body))
        case CourierPhone.waitPath:
            guard let row = try? JSONDecoder().decode(CourierID.self, from: body), CourierPhone.isID(row.id) else { return .failure(400) }
            return .success(.courierWait(row.id))
        case CourierPhone.resultPath:
            guard let row = try? JSONDecoder().decode(CourierOutcome.self, from: body), CourierPhone.isID(row.id) else { return .failure(400) }
            return .success(.courierResult(row.id, row.outcome))
        case AgentInbox.decisionAckPath:
            guard let ack = try? JSONDecoder().decode(AgentInbox.DecisionAck.self, from: body), UUID(uuidString: ack.delivery) != nil else {
                return .failure(400)
            }
            return .success(.decisionAck(ack.delivery))
        default: break
        }
        if isAsk {
            guard let request = try? JSONDecoder().decode(AgentInbox.AskRequest.self, from: body), let valid = request.validated() else {
                return .failure(400)
            }
            return .success(.ask(valid))
        }
        guard let event = try? JSONDecoder().decode(AgentInbox.Event.self, from: body), let valid = event.validated() else {
            return .failure(400)
        }
        return .success(.event(valid))
    }

    struct RefusalCode: Error, ExpressibleByIntegerLiteral {
        let code: Int
        init(integerLiteral value: Int) { code = value }
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let left = Array(a.utf8), right = Array(b.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices { difference |= left[index] ^ right[index] }
        return difference == 0
    }
}
