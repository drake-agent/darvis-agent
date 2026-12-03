#if os(macOS)
import Foundation
import Network
import Darwin
import Security

public final class AmbientProvider: @unchecked Sendable {
    public static let protocolVersion = "0.2.4"
    static let mcpRevision = "2026-07-28"
    static let olderRevisions: Set<String> = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
    static let extensionID = "io.github.ambientcontextprotocol/context"
    static let path = "/mcp"
    static let headerLimit = 16_384, bodyLimit = 65_536

    public let appID: String
    public let appName: String
    public let appVersion: String
    let folder: URL
    let helperFor: HelperTarget?
    let current: @Sendable () async -> AmbientSnapshot
    let locate: (@Sendable (String) async -> AmbientLocation?)?

    private let queue = DispatchQueue(label: "ambient-context-kit.provider")
    private let lock = NSLock()
    private var run: Run?
    private static let fileLock = NSLock()
    private var generation = 0

    final class Run {
        let generation: Int
        let instance: String
        let token: String
        var listener: NWListener?
        var connections: [ObjectIdentifier: NWConnection] = [:]
        var issued: Set<String> = []
        var descriptor: URL?
        init(generation: Int) throws {
            self.generation = generation
            instance = try AmbientProvider.random(12)
            token = try AmbientProvider.random(32)
        }
    }

    public struct HelperTarget: Sendable, Equatable {
        public let id: String
        public let pid: Int32
        public init(id: String, pid: Int32) { self.id = id; self.pid = pid }
    }

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AmbientContext", isDirectory: true).appendingPathComponent("providers", isDirectory: true)
    }

    public init(appID: String = Bundle.main.bundleIdentifier ?? "", appName: String, appVersion: String,
                folder: URL = AmbientProvider.defaultFolder, helperFor: HelperTarget? = nil,
                locate: (@Sendable (String) async -> AmbientLocation?)? = nil,
                current: @escaping @Sendable () async -> AmbientSnapshot) {
        self.appID = appID; self.appName = appName; self.appVersion = appVersion; self.folder = folder
        self.helperFor = helperFor; self.current = current; self.locate = locate
    }

    public var isRunning: Bool { lock.withLock { run?.descriptor != nil } }
    public var instance: String? { lock.withLock { run?.instance } }

    public func start() async throws {
        guard !appID.isEmpty, helperFor.map({ !$0.id.isEmpty && $0.pid > 0 && $0.pid != getpid() }) ?? true else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let mine: Run?
        do {
            mine = try lock.withLock {
                guard run == nil else { return nil }
                let fresh = try Run(generation: generation + 1)
                generation += 1
                fresh.listener = listener
                run = fresh
                return fresh
            }
        } catch {
            listener.cancel()
            throw error
        }
        guard let mine else { listener.cancel(); return }
        do {
            let port: UInt16 = try await withCheckedThrowingContinuation { done in
                let once = Once()
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: if once.take() { done.resume(returning: listener.port?.rawValue ?? 0) }
                    case .failed(let error): if once.take() { done.resume(throwing: error) }
                    case .cancelled: if once.take() { done.resume(throwing: CancellationError()) }
                    case .waiting(let error): if once.take() { done.resume(throwing: error) }
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in self?.accept(connection, run: mine) }
                listener.start(queue: queue)
            }
            try writeDescriptor(port: port, run: mine)
        } catch {
            end(mine)
            throw error
        }
    }

    public func stop() {
        guard let current = lock.withLock({ run }) else { return }
        end(current)
    }

    deinit { stop() }

    private func end(_ ended: Run) {
        let (listener, connections, file): (NWListener?, [NWConnection], URL?) = lock.withLock {
            if run === ended { run = nil; generation += 1 }
            defer { ended.listener = nil; ended.connections = [:]; ended.issued = []; ended.descriptor = nil }
            return (ended.listener, Array(ended.connections.values), ended.descriptor)
        }
        listener?.cancel()
        connections.forEach { $0.cancel() }
        if let file {
            Self.fileLock.withLock {
                if Self.descriptorInstance(at: file) == ended.instance { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    private func live(_ candidate: Run) -> Bool { lock.withLock { run === candidate && generation == candidate.generation } }

    func writeDescriptor(port: UInt16, run current: Run) throws {
        let fm = FileManager.default
        let pid = getpid()
        let base = helperFor.map { "\($0.id).\($0.pid).for.\(pid)" } ?? "\(appID).\(pid)"
        let temp = folder.appendingPathComponent(".\(base).\(try Self.random(6)).tmp")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let gone = { (text: Substring) -> Bool in
            guard let old = Int32(text), old > 0, old != pid else { return false }
            return kill(old, 0) != 0 && errno == ESRCH
        }
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".json") {
            let file = folder.appendingPathComponent(name)
            if let helperFor {
                guard name.hasPrefix(helperFor.id + "."), let marker = name.range(of: ".for.", options: .backwards),
                      gone(name[marker.upperBound...].dropLast(5)), Self.descriptorAppID(at: file) == appID else { continue }
                try? fm.removeItem(at: file)
            } else if name.hasPrefix(appID + "."), !name.contains(".for."), gone(name.dropFirst(appID.count + 1).dropLast(5)) {
                try? fm.removeItem(at: file)
            }
        }
        var descriptor: [String: Any] = [
            "protocol": Self.protocolVersion, "app": ["id": appID, "name": appName, "version": appVersion], "pid": Int(pid),
            "instance": current.instance, "endpoint": "http://127.0.0.1:\(port)\(Self.path)", "token": current.token,
            "started": ISO8601DateFormatter().string(from: Date())]
        if let helperFor { descriptor["for"] = ["id": helperFor.id, "pid": Int(helperFor.pid)] }
        let data = try JSONSerialization.data(withJSONObject: descriptor, options: [.sortedKeys])
        let final = folder.appendingPathComponent("\(base).json")
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        let published: Bool = Self.fileLock.withLock {
            lock.withLock {
                guard run === current, generation == current.generation, rename(temp.path, final.path) == 0 else { return false } // pattern-ok:
                current.descriptor = final
                return true
            }
        }
        guard published else { try? fm.removeItem(at: temp); throw CancellationError() }
    }

    static func descriptorInstance(at url: URL) -> String? { descriptorObject(at: url)?["instance"] as? String }

    static func descriptorAppID(at url: URL) -> String? { (descriptorObject(at: url)?["app"] as? [String: Any])?["id"] as? String }

    private static func descriptorObject(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url), data.count <= 16_384 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func accept(_ connection: NWConnection, run current: Run) {
        let key = ObjectIdentifier(connection)
        let kept: Bool = lock.withLock {
            guard run === current else { return false }
            current.connections[key] = connection
            return true
        }
        guard kept else { connection.cancel(); return }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed: self?.lock.withLock { _ = current.connections.removeValue(forKey: key) }
            default: break
            }
        }
        connection.start(queue: queue)
        read(connection, buffer: Data(), run: current)
    }

    private func read(_ connection: NWConnection, buffer: Data, run current: Run) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self, self.live(current) else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch HTTPRequest.parse(buffer, headerLimit: Self.headerLimit, bodyLimit: Self.bodyLimit,
                                     early: { self.refusal(method: $0, header: $1, token: current.token) }) {
            case .incomplete:
                if complete || error != nil { connection.cancel() } else { self.read(connection, buffer: buffer, run: current) }
            case .refused(let status):
                self.send(connection, HTTPResponse(status: status))
            case .request(let request):
                Task {
                    let response = await self.respond(to: request, run: current)
                    guard self.live(current) else { connection.cancel(); return }
                    self.send(connection, response)
                }
            }
        }
    }

    private func send(_ connection: NWConnection, _ response: HTTPResponse) {
        connection.send(content: response.data, completion: .contentProcessed { _ in connection.cancel() })
    }

    func refusal(method: String, header: (String) -> String?, token: String) -> Int? {
        if header("origin") != nil { return 403 }
        guard let auth = header("authorization"), Self.same(auth, "Bearer \(token)") else { return 401 }
        guard method == "POST" else { return 405 }
        return nil
    }

    func respond(to request: HTTPRequest, run current: Run) async -> HTTPResponse {
        if let status = refusal(method: request.method, header: request.header, token: current.token) { return HTTPResponse(status: status) }
        guard request.path == Self.path else { return HTTPResponse(status: 404) }
        let headerVersion = request.header("mcp-protocol-version")
        var headerModern = headerVersion == Self.mcpRevision
        guard let object = try? JSONSerialization.jsonObject(with: request.body) else { return .rpcError(nil, -32700, "Parse error", status: 400, modern: headerModern) }
        guard let call = object as? [String: Any], call["jsonrpc"] as? String == "2.0", let method = call["method"] as? String else {
            return .rpcError(nil, -32600, "Invalid Request", status: 400, modern: headerModern)
        }
        let params = call["params"] as? [String: Any] ?? [:]
        let meta = params["_meta"] as? [String: Any]
        let bodyVersion = meta?["io.modelcontextprotocol/protocolVersion"] as? String
        if bodyVersion == Self.mcpRevision { headerModern = true }
        let id = call["id"]
        if let id, !Self.validID(id) { return .rpcError(nil, -32600, "Invalid Request", status: 400, modern: headerModern) }
        let older = bodyVersion == nil && (headerVersion == nil || Self.olderRevisions.contains(headerVersion!))
        if !older {
            let requested = headerVersion.flatMap { $0 == Self.mcpRevision ? nil : $0 } ?? bodyVersion ?? ""
            guard requested == Self.mcpRevision, headerVersion == nil || headerVersion == Self.mcpRevision else {
                return .rpcError(id, -32022, "Unsupported protocol version", status: 400, modern: true,
                                 data: ["supported": [Self.mcpRevision], "requested": requested])
            }
            guard bodyVersion != nil, meta?["io.modelcontextprotocol/clientCapabilities"] is [String: Any] else {
                return .rpcError(id, -32602, "Missing _meta", status: 400, modern: true)
            }
            guard headerVersion == Self.mcpRevision, request.header("mcp-method") == method,
                  method != "resources/read" || Self.headerName(request.header("mcp-name")) == params["uri"] as? String else {
                return .rpcError(id, -32020, "Header mismatch", status: 400, modern: true)
            }
        }
        let modern = !older
        if id == nil { return HTTPResponse(status: 202) }
        let notFound = { (message: String) in HTTPResponse.rpcError(id, modern ? -32602 : -32002, message, status: modern ? 400 : 200, modern: modern) }
        switch method {
        case "ping": return .result(id, [:])
        case "initialize" where !modern:
            return .result(id, ["protocolVersion": params["protocolVersion"] as? String ?? "2025-11-25",
                                "capabilities": ["resources": [String: Any](), "experimental": [Self.extensionID: ["version": Self.protocolVersion]]],
                                "serverInfo": ["name": appName, "version": appVersion]])
        case "server/discover":
            return .result(id, ["resultType": "complete", "supportedVersions": [Self.mcpRevision],
                                "capabilities": ["resources": [String: Any](), "extensions": [Self.extensionID: ["version": Self.protocolVersion]]],
                                "_meta": ["io.modelcontextprotocol/serverInfo": ["name": appName, "version": appVersion]]])
        case "resources/list":
            return .result(id, complete(modern, ["resources": [["uri": "ambient://current", "name": "current", "title": "Current context",
                "description": "What the user has open and selected in this app, right now.", "mimeType": "application/json"]]]))
        case "resources/templates/list":
            let templates: [[String: Any]] = locate == nil ? [] : [["uriTemplate": "ambient://location/{id}", "name": "location",
                "title": "Location of an element", "description": "Where an element from the current context is on screen.", "mimeType": "application/json"]]
            return .result(id, complete(modern, ["resourceTemplates": templates]))
        case "resources/read":
            guard let uri = params["uri"] as? String else { return .rpcError(id, -32602, "Missing uri", status: modern ? 400 : 200, modern: modern) }
            if uri == "ambient://current" { return .result(id, complete(modern, contents(uri, await currentJSON(run: current)))) }
            if uri.hasPrefix("ambient://location/"), let locate {
                let element = String(uri.dropFirst("ambient://location/".count))
                guard lock.withLock({ current.issued.contains(element) }), let place = await locate(element) else { return notFound("Resource not found") }
                return .result(id, complete(modern, contents(uri, place.json(id: element))))
            }
            return notFound("Resource not found")
        default:
            return .rpcError(id, -32601, "Method not found", status: modern ? 404 : 200, modern: modern)
        }
    }

    func currentJSON(run current: Run) async -> [String: Any] {
        let snapshot = await self.current()
        var seen: Set<String> = ["app"]
        var root: [String: Any] = ["id": "app", "role": "Application", "title": snapshot.rootTitle ?? appName]
        if !snapshot.rootAttributes.isEmpty { root["attributes"] = snapshot.rootAttributes }
        let windows = snapshot.windows.compactMap { $0.json(seen: &seen) }
        if !windows.isEmpty { root["children"] = windows }
        lock.withLock { current.issued.formUnion(seen) }
        var answer: [String: Any] = ["protocol": Self.protocolVersion, "instance": current.instance, "root": root]
        var display: [String: Any] = [:]
        if let title = snapshot.displayTitle { display["title"] = String(title.prefix(80)) }
        if let detail = snapshot.displayDetail { display["detail"] = String(detail.prefix(80)) }
        if !display.isEmpty { answer["display"] = display }
        if snapshot.sensitive { answer["sensitive"] = true }
        return answer
    }

    private func contents(_ uri: String, _ json: [String: Any]) -> [String: Any] {
        let text = String(decoding: (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data(), as: UTF8.self)
        return ["contents": [["uri": uri, "mimeType": "application/json", "text": text]]]
    }

    private func complete(_ modern: Bool, _ result: [String: Any]) -> [String: Any] {
        modern ? result.merging(["resultType": "complete", "ttlMs": 0, "cacheScope": "private"]) { a, _ in a } : result
    }

    static func validID(_ id: Any) -> Bool {
        if id is String { return true }
        guard let number = id as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return Double(number.int64Value) == number.doubleValue
    }

    static func headerName(_ value: String?) -> String? {
        guard let value, value.hasPrefix("=?base64?"), value.hasSuffix("?="), value.count >= 11 else { return value }
        let inner = String(value.dropFirst(9).dropLast(2))
        return Data(base64Encoded: inner).map { String(decoding: $0, as: UTF8.self) }
    }

    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static let sourceLock = NSLock()
    private static var source: @Sendable (Int, UnsafeMutableRawPointer) -> OSStatus = { SecRandomCopyBytes(kSecRandomDefault, $0, $1) }
    package static var randomSource: @Sendable (Int, UnsafeMutableRawPointer) -> OSStatus {
        get { sourceLock.withLock { source } }
        set { sourceLock.withLock { source = newValue } }
    }

    static func random(_ bytes: Int) throws -> String {
        var data = [UInt8](repeating: 0, count: bytes)
        let fill = randomSource
        let status = data.withUnsafeMutableBytes { fill(bytes, $0.baseAddress!) }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return data.map { String(format: "%02x", $0) }.joined() // pattern-ok:
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func take() -> Bool { lock.withLock { defer { used = true }; return !used } }
}

struct HTTPRequest: Sendable {
    enum Parse { case incomplete, refused(Int), request(HTTPRequest) }
    let method: String
    let path: String
    let headers: [(String, String)]
    let body: Data

    func header(_ name: String) -> String? { headers.first { $0.0 == name }?.1 }

    static func parse(_ data: Data, headerLimit: Int, bodyLimit: Int, early: ((String, (String) -> String?) -> Int?)? = nil) -> Parse {
        let terminator = Data("\r\n\r\n".utf8)
        guard let end = data.range(of: terminator) else { return data.count > headerLimit + terminator.count - 1 ? .refused(431) : .incomplete }
        guard end.lowerBound <= headerLimit else { return .refused(431) }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3 else { return .refused(400) }
        var headers: [(String, String)] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .refused(400) }
            headers.append((line[..<colon].lowercased().trimmingCharacters(in: .whitespaces), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
        }
        let lookup = { (name: String) in headers.first { $0.0 == name }?.1 }
        if let status = early?(String(first[0]), lookup) { return .refused(status) }
        if headers.contains(where: { $0.0 == "transfer-encoding" }) { return .refused(411) }
        let lengths = Set(headers.filter { $0.0 == "content-length" }.map(\.1))
        guard lengths.count <= 1 else { return .refused(400) }
        let length: Int
        if let text = lengths.first {
            guard !text.isEmpty, text.allSatisfy({ ("0"..."9").contains($0) }), let value = Int(text) else { return .refused(400) }
            length = value
        } else { length = 0 }
        guard length <= bodyLimit else { return .refused(413) }
        guard data.count - end.upperBound >= length else { return .incomplete }
        return .request(HTTPRequest(method: String(first[0]), path: String(first[1]), headers: headers,
                                    body: Data(data[end.upperBound..<(end.upperBound + length)])))
    }
}

struct HTTPResponse: Sendable {
    let status: Int
    var body = Data()

    static func result(_ id: Any?, _ result: [String: Any]) -> HTTPResponse { rpc(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result], status: 200) }
    static func rpcError(_ id: Any?, _ code: Int, _ message: String, status: Int, modern: Bool, data: [String: Any]? = nil) -> HTTPResponse {
        var error: [String: Any] = ["code": code, "message": message]
        if let data { error["data"] = data }
        var object: [String: Any] = ["jsonrpc": "2.0", "error": error]
        if let id { object["id"] = id } else if !modern { object["id"] = NSNull() }
        return rpc(object, status: status)
    }
    private static func rpc(_ object: [String: Any], status: Int) -> HTTPResponse {
        HTTPResponse(status: status, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    var data: Data {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
                      405: "Method Not Allowed", 411: "Length Required", 413: "Content Too Large", 431: "Request Header Fields Too Large"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if !body.isEmpty { head += "Content-Type: application/json\r\n" }
        return Data((head + "\r\n").utf8) + body
    }
}
#endif
