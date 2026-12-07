import Foundation
import CryptoKit
import DarvisCore

public struct EmberBridgeConfig: Codable, Sendable, Equatable {
    public let subscriptionID: String
    public let origin: URL
    public let socketPath: String
    public let namespace: String
    public let bindingID: String
    public let doctrineVersion: String

    public init(subscriptionID: String = "ember-bridge",
                origin: URL,
                socketPath: String = "/api/agent-bridge/socket.io/",
                namespace: String = "/external-agents",
                bindingID: String,
                doctrineVersion: String = "v1") {
        self.subscriptionID = subscriptionID
        self.origin = origin
        self.socketPath = socketPath.hasSuffix("/") ? socketPath : socketPath + "/"
        self.namespace = namespace
        self.bindingID = bindingID
        self.doctrineVersion = doctrineVersion
    }

    public var webSocketURL: URL? {
        var comps = URLComponents(url: origin, resolvingAgainstBaseURL: false)
        comps?.scheme = origin.scheme == "http" ? "ws" : "wss"
        comps?.path = socketPath
        comps?.queryItems = [
            URLQueryItem(name: "EIO", value: "4"),
            URLQueryItem(name: "transport", value: "websocket"),
        ]
        return comps?.url
    }
}

public struct EmberHistoryTurn: Codable, Sendable, Equatable {
    public let role: String
    public let text: String
    public init(role: String, text: String) { self.role = role; self.text = text }
}

public struct EmberBridgeRequest: Codable, Sendable, Equatable {
    public let protocolVersion: Int
    public let requestId: String
    public let bindingId: String
    public let companyKey: String
    public let agentKey: String
    public let requesterId: String
    public let roomKey: String
    public let doctrineVersion: String
    public let prompt: String
    public let history: [EmberHistoryTurn]
    public let expiresAt: Date

    public init(protocolVersion: Int = 1, requestId: String, bindingId: String, companyKey: String,
                agentKey: String, requesterId: String, roomKey: String, doctrineVersion: String,
                prompt: String, history: [EmberHistoryTurn] = [], expiresAt: Date) {
        self.protocolVersion = protocolVersion
        self.requestId = requestId
        self.bindingId = bindingId
        self.companyKey = companyKey
        self.agentKey = agentKey
        self.requesterId = requesterId
        self.roomKey = roomKey
        self.doctrineVersion = doctrineVersion
        self.prompt = prompt
        self.history = Array(history.prefix(12))
        self.expiresAt = expiresAt
    }

    public var sanitizedForHandler: EmberBridgeRequest {
        EmberBridgeRequest(
            protocolVersion: protocolVersion,
            requestId: requestId,
            bindingId: bindingId,
            companyKey: companyKey,
            agentKey: agentKey,
            requesterId: requesterId,
            roomKey: roomKey,
            doctrineVersion: doctrineVersion,
            prompt: ExternalConnectorEvent.sanitizeUntrustedText(prompt, maxCharacters: 16_000),
            history: history.map { EmberHistoryTurn(role: $0.role, text: ExternalConnectorEvent.sanitizeUntrustedText($0.text, maxCharacters: 16_000)) },
            expiresAt: expiresAt
        )
    }
}

public struct EmberUsage: Codable, Sendable, Equatable {
    public let inputTokens: Int
    public let outputTokens: Int
    public let cacheCreationInputTokens: Int?
    public let cacheReadInputTokens: Int?

    public init(inputTokens: Int, outputTokens: Int, cacheCreationInputTokens: Int? = nil, cacheReadInputTokens: Int? = nil) {
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.cacheCreationInputTokens = cacheCreationInputTokens.map { max(0, $0) }
        self.cacheReadInputTokens = cacheReadInputTokens.map { max(0, $0) }
    }

    var dictionary: [String: Any] {
        var dict: [String: Any] = ["input_tokens": inputTokens, "output_tokens": outputTokens]
        if let v = cacheCreationInputTokens { dict["cache_creation_input_tokens"] = v }
        if let v = cacheReadInputTokens { dict["cache_read_input_tokens"] = v }
        return dict
    }
}

public enum EmberBridgeFailureCode: String, Codable, Sendable, Equatable {
    case cancelled
    case expired
    case versionMismatch = "version_mismatch"
    case requestConflict = "request_conflict"
    case executionUncertain = "execution_uncertain"
    case runtimeUnavailable = "runtime_unavailable"
    case capacityExceeded = "capacity_exceeded"
}

public enum EmberBridgeReply: Codable, Sendable, Equatable {
    case result(text: String, model: String, usage: EmberUsage)
    case failure(code: EmberBridgeFailureCode)
}

public enum EmberSocketIO {
    public enum Decoded: Sendable, Equatable {
        case engineOpen
        case ping
        case namespaceConnected(String)
        case event(namespace: String, name: String, payload: Data)
        case ignored
    }

    public static func decode(_ frame: String) -> Decoded {
        if frame == "2" { return .ping }
        if frame.hasPrefix("0") { return .engineOpen }
        if frame.hasPrefix("40") {
            let ns = String(frame.dropFirst(2).split(separator: ",", maxSplits: 1).first ?? "/")
            return .namespaceConnected(ns)
        }
        guard frame.hasPrefix("42") else { return .ignored }
        let rest = String(frame.dropFirst(2))
        let namespace: String
        let jsonPart: String
        if rest.hasPrefix("/") {
            guard let comma = rest.firstIndex(of: ",") else { return .ignored }
            namespace = String(rest[..<comma])
            jsonPart = String(rest[rest.index(after: comma)...])
        } else {
            namespace = "/"
            jsonPart = rest
        }
        guard let arr = try? JSONSerialization.jsonObject(with: Data(jsonPart.utf8)) as? [Any],
              let name = arr.first as? String else { return .ignored }
        let bodyObj = arr.count > 1 ? arr[1] : [String: Any]()
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj, options: [.sortedKeys]) else { return .ignored }
        return .event(namespace: namespace, name: name, payload: bodyData)
    }

    public static func encodeConnect(namespace: String, auth: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: auth, options: [.sortedKeys])) ?? Data("{}".utf8)
        let json = String(decoding: data, as: UTF8.self)
        return "40\(namespace),\(json)"
    }

    public static func encodeEvent(namespace: String, name: String, payload: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [name, payload], options: [.sortedKeys])) ?? Data("[]".utf8)
        let json = String(decoding: data, as: UTF8.self)
        return "42\(namespace),\(json)"
    }
}

public actor EmberBridgeConnector: ExternalConnector {
    public nonisolated let kind: ExternalConnectorKind = .ember
    public static let bridgeTokenAccount = "bridge-token"
    public static let ingressTokenAccount = "bridge-ingress-token"
    public typealias RequestHandler = @Sendable (EmberBridgeRequest, @escaping @Sendable (String) async -> Void) async -> EmberBridgeReply
    public typealias VerdictGate = @Sendable (ExternalConnectorEvent, Date) async -> EventVerdict
    public typealias FinishHook = @Sendable (String, Bool, Date) async -> Void

    private struct JournalEntry: Codable {
        let payloadDigest: String
        let reply: EmberBridgeReply
    }

    private struct JournalSnapshot: Codable {
        var order: [String]
        var entries: [String: JournalEntry]
    }

    private struct InFlightEntry {
        let payloadDigest: String
        let task: Task<EmberBridgeReply, Never>
        let deadlineTask: Task<Void, Never>
        let wakeCancelled: @Sendable () -> Void
    }

    private let config: EmberBridgeConfig
    private let secrets: ConnectorSecretStore
    private let gate: VerdictGate
    private let onFinish: FinishHook?
    private let journalURL: URL?
    private let handler: RequestHandler
    private var emit: (@Sendable (ExternalConnectorEvent) async -> Void)?
    private var socketTask: URLSessionWebSocketTask?
    private var receiveLoop: Task<Void, Never>?
    private var state: ConnectorHealth.State = .stopped
    private var lastEventAt: Date?
    private var journal: [String: JournalEntry] = [:]
    private var journalOrder: [String] = []
    private var lastJournalError: String?
    private var inFlight: [String: InFlightEntry] = [:]
    private static let maxJournal = 200
    private static let maxJournalBytes = 1_048_576
    private static let maxJournalReplyTextBytes = 64 * 1024

    public init(config: EmberBridgeConfig,
                secrets: ConnectorSecretStore = ConnectorSecretStore(kind: .ember),
                gate: @escaping VerdictGate,
                onFinish: FinishHook? = nil,
                journalURL: URL? = nil,
                handler: @escaping RequestHandler) {
        self.config = config
        self.secrets = secrets
        self.gate = gate
        self.onFinish = onFinish
        self.journalURL = journalURL
        self.handler = handler
        if let journalURL, let data = try? Data(contentsOf: journalURL), data.count <= Self.maxJournalBytes,
           let saved = try? JSONDecoder().decode(JournalSnapshot.self, from: data) {
            self.journalOrder = Array(saved.order.suffix(Self.maxJournal))
            let allowed = Set(self.journalOrder)
            self.journal = saved.entries.filter { allowed.contains($0.key) }
        }
    }

    public init(config: EmberBridgeConfig,
                hub: ExternalConnectorHub,
                secrets: ConnectorSecretStore = ConnectorSecretStore(kind: .ember),
                journalURL: URL? = nil,
                handler: @escaping RequestHandler) {
        self.init(
            config: config,
            secrets: secrets,
            gate: { event, at in await hub.admit(event, now: at) },
            onFinish: { triggerID, succeeded, at in
                _ = await hub.finish(triggerID: triggerID, succeeded: succeeded, now: at)
            },
            journalURL: journalURL,
            handler: handler
        )
    }

    public func start(emit: @escaping @Sendable (ExternalConnectorEvent) async -> Void) async throws {
        guard let url = config.webSocketURL else {
            throw ExternalConnectorError.invalidConfiguration("invalid Ember bridge WebSocket URL")
        }
        let token: String
        switch secrets.readStatus(Self.bridgeTokenAccount) {
        case .found(let t) where !t.isEmpty: token = t
        case .unavailable: throw ExternalConnectorError.keychainUnavailable("ember:\(Self.bridgeTokenAccount)")
        case .found, .missing, .failed: throw ExternalConnectorError.missingCredential("ember:\(Self.bridgeTokenAccount)")
        }
        self.emit = emit
        self.state = .connecting
        var req = URLRequest(url: url)
        if let ingress = secrets.read(Self.ingressTokenAccount), !ingress.isEmpty {
            req.setValue("Bearer \(ingress)", forHTTPHeaderField: "Authorization")
        }
        let task = URLSession.shared.webSocketTask(with: req)
        self.socketTask = task
        task.resume()
        receiveLoop = Task { [weak self] in
            await self?.runReceiveLoop(task, bridgeToken: token)
        }
    }

    public func stop() async {
        receiveLoop?.cancel()
        receiveLoop = nil
        for (_, entry) in inFlight {
            entry.deadlineTask.cancel()
            entry.task.cancel()
            entry.wakeCancelled()
        }
        inFlight.removeAll()
        socketTask?.cancel(with: .goingAway, reason: nil)
        socketTask = nil
        state = .stopped
    }

    public func health() async -> ConnectorHealth {
        ConnectorHealth(kind: .ember, state: state, lastEventAt: lastEventAt, detail: config.bindingID)
    }

    public func handleFrame(_ frame: String, now: Date = Date(),
                            emit overrideEmit: (@Sendable (ExternalConnectorEvent) async -> Void)? = nil) async -> [String] {
        switch EmberSocketIO.decode(frame) {
        case .ping:
            return ["3"]
        case .engineOpen:
            let token = secrets.read(Self.bridgeTokenAccount) ?? ""
            return [EmberSocketIO.encodeConnect(namespace: config.namespace, auth: [
                "bindingId": config.bindingID,
                "doctrineVersion": config.doctrineVersion,
                "token": token,
            ])]
        case .namespaceConnected:
            state = .connected
            return []
        case .event(let ns, let name, let payload) where ns == config.namespace && name == "external:cancel":
            return cancelRequest(payload: payload)
        case .event(let ns, let name, let payload) where ns == config.namespace && name == "external:request":
            return await handleExternalRequest(payload, now: now, emit: overrideEmit ?? self.emit)
        default:
            return []
        }
    }

    private func cancelRequest(payload: Data) -> [String] {
        guard let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let requestID = obj["requestId"] as? String, !requestID.isEmpty else { return [] }
        if let active = inFlight.removeValue(forKey: requestID) {
            active.deadlineTask.cancel()
            active.task.cancel()
            active.wakeCancelled()
            let reply = EmberBridgeReply.failure(code: .cancelled)
            remember(requestID, digest: active.payloadDigest, reply: reply)
            return [encodeReply(requestID: requestID, reply: reply)]
        }
        return []
    }

    private func handleExternalRequest(_ payload: Data, now: Date,
                                       emit: (@Sendable (ExternalConnectorEvent) async -> Void)?) async -> [String] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let req = try? decoder.decode(EmberBridgeRequest.self, from: payload) else {
            return []
        }
        let digest = payload.sha256Hex

        if req.protocolVersion != 1 || req.bindingId != config.bindingID || req.doctrineVersion != config.doctrineVersion {
            return [encodeFailure(requestID: req.requestId, code: .versionMismatch)]
        }
        if let existing = journal[req.requestId] {
            if existing.payloadDigest != digest {
                return [encodeFailure(requestID: req.requestId, code: .requestConflict)]
            }
            return [encodeReply(requestID: req.requestId, reply: existing.reply)]
        }
        if let active = inFlight[req.requestId] {
            if active.payloadDigest != digest {
                return [encodeFailure(requestID: req.requestId, code: .requestConflict)]
            }
            return []
        }
        let remainingSeconds = req.expiresAt.timeIntervalSince(now)
        if remainingSeconds <= 0 {
            let reply = EmberBridgeReply.failure(code: .expired)
            remember(req.requestId, digest: digest, reply: reply)
            return [encodeReply(requestID: req.requestId, reply: reply)]
        }

        let event = ExternalConnectorEvent(
            kind: .ember,
            subscriptionID: config.subscriptionID,
            eventKey: "bridge:\(req.requestId)",
            actorID: req.requesterId,
            isSelf: false,
            summary: "Ember \(req.roomKey) · \(req.requesterId): \(String(SecretText.scrub(req.prompt).prefix(120)))",
            untrustedBody: req.prompt,
            receivedAt: now
        )
        lastEventAt = now

        final class StageBox: @unchecked Sendable {
            let lock = NSLock()
            var stages: [String] = []
            func add(_ stage: String) { lock.withLock { stages.append(stage) } }
            var all: [String] { lock.withLock { stages } }
        }
        final class OnceReply: @unchecked Sendable {
            private let lock = NSLock()
            private var resolved = false
            private var pendingValue: EmberBridgeReply?
            private var continuation: CheckedContinuation<EmberBridgeReply, Never>?

            func resolve(_ value: EmberBridgeReply) {
                let cont: CheckedContinuation<EmberBridgeReply, Never>? = lock.withLock {
                    guard !resolved else { return nil }
                    resolved = true
                    if let c = continuation {
                        continuation = nil
                        return c
                    }
                    pendingValue = value
                    return nil
                }
                cont?.resume(returning: value)
            }

            func wait() async -> EmberBridgeReply {
                await withCheckedContinuation { cont in
                    let immediate: EmberBridgeReply? = lock.withLock {
                        if let v = pendingValue {
                            pendingValue = nil
                            return v
                        }
                        continuation = cont
                        return nil
                    }
                    if let immediate { cont.resume(returning: immediate) }
                }
            }
        }

        final class OnceFinish: @unchecked Sendable {
            private let lock = NSLock()
            private var triggerID: String?
            private var outcome: (succeeded: Bool, at: Date)?
            private var fired = false
            private let hook: FinishHook?

            init(_ hook: FinishHook?) { self.hook = hook }

            func bind(triggerID: String) async {
                let toFire: (String, Bool, Date)? = lock.withLock {
                    self.triggerID = triggerID
                    guard !fired, let outcome else { return nil }
                    fired = true
                    return (triggerID, outcome.succeeded, outcome.at)
                }
                if let (id, ok, at) = toFire, let hook { await hook(id, ok, at) }
            }

            func finish(succeeded: Bool, at: Date) async {
                let toFire: (String, Bool, Date)? = lock.withLock {
                    if outcome == nil { outcome = (succeeded, at) }
                    guard !fired, let id = triggerID, let recorded = outcome else { return nil }
                    fired = true
                    return (id, recorded.succeeded, recorded.at)
                }
                if let (id, ok, when) = toFire, let hook { await hook(id, ok, when) }
            }
        }

        let stages = StageBox()
        let onceReply = OnceReply()
        let onceFinish = OnceFinish(self.onFinish)
        let startInstant = ContinuousClock.now
        let sanitizedReq = req.sanitizedForHandler
        let gate = self.gate
        let handler = self.handler

        let executionTask = Task<EmberBridgeReply, Never> {
            let verdict = await gate(event, now)
            if verdict.reason == .accepted, let triggerID = verdict.triggerID {
                await onceFinish.bind(triggerID: triggerID)
            }
            if Task.isCancelled {
                onceReply.resolve(.failure(code: .cancelled))
                return .failure(code: .cancelled)
            }
            guard verdict.reason == .accepted else {
                onceReply.resolve(.failure(code: .runtimeUnavailable))
                return .failure(code: .runtimeUnavailable)
            }
            let reply = await handler(sanitizedReq) { stage in stages.add(stage) }
            onceReply.resolve(reply)
            return reply
        }
        let deadlineTask = Task<Void, Never> {
            let clamped = min(max(remainingSeconds, 0), 3_600)
            let nanos = UInt64(clamped * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            if !Task.isCancelled {
                executionTask.cancel()
                onceReply.resolve(.failure(code: .expired))
            }
        }
        inFlight[req.requestId] = InFlightEntry(
            payloadDigest: digest,
            task: executionTask,
            deadlineTask: deadlineTask,
            wakeCancelled: { onceReply.resolve(.failure(code: .cancelled)) }
        )

        let rawReply = await onceReply.wait()
        deadlineTask.cancel()
        let elapsedDuration = ContinuousClock.now - startInstant
        let elapsedSeconds = Double(elapsedDuration.components.seconds) + Double(elapsedDuration.components.attoseconds) / 1e18
        let finishAt = now.addingTimeInterval(max(0, elapsedSeconds))

        let wasRemovedByCancel = inFlight.removeValue(forKey: req.requestId) == nil
        let reply = Self.boundedReply(wasRemovedByCancel ? .failure(code: .cancelled) : rawReply)
        if !wasRemovedByCancel {
            remember(req.requestId, digest: digest, reply: reply)
        }
        let succeeded: Bool
        if case .result = reply { succeeded = true } else { succeeded = false }
        await onceFinish.finish(succeeded: succeeded, at: finishAt)

        guard !wasRemovedByCancel else {
            return []
        }

        var frames = stages.all.map { stage in
            EmberSocketIO.encodeEvent(namespace: config.namespace, name: "external:progress", payload: [
                "requestId": req.requestId,
                "stage": SecretText.scrub(stage),
            ])
        }
        frames.append(encodeReply(requestID: req.requestId, reply: reply))
        return frames
    }

    private static func boundedReply(_ reply: EmberBridgeReply) -> EmberBridgeReply {
        switch reply {
        case .result(let text, let model, let usage):
            guard text.utf8.count > Self.maxJournalReplyTextBytes else { return reply }
            var clipped = ""
            clipped.reserveCapacity(Self.maxJournalReplyTextBytes)
            var bytes = 0
            for scalar in text.unicodeScalars {
                let len = scalar.utf8.count
                if bytes + len > Self.maxJournalReplyTextBytes { break }
                clipped.unicodeScalars.append(scalar)
                bytes += len
            }
            return .result(text: clipped, model: model, usage: usage)
        case .failure:
            return reply
        }
    }

    private func remember(_ requestID: String, digest: String, reply: EmberBridgeReply) {
        let bounded = Self.boundedReply(reply)
        if journal[requestID] == nil {
            journalOrder.append(requestID)
        }
        journal[requestID] = JournalEntry(payloadDigest: digest, reply: bounded)
        while journalOrder.count > Self.maxJournal {
            let dropped = journalOrder.removeFirst()
            journal.removeValue(forKey: dropped)
        }
        persistJournal()
    }

    private func persistJournal() {
        guard let journalURL else { return }
        do {
            try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let encoder = JSONEncoder()
            var data = try encoder.encode(JournalSnapshot(order: journalOrder, entries: journal))
            while data.count > Self.maxJournalBytes && journalOrder.count > 1 {
                let dropped = journalOrder.removeFirst()
                journal.removeValue(forKey: dropped)
                data = try encoder.encode(JournalSnapshot(order: journalOrder, entries: journal))
            }
            guard data.count <= Self.maxJournalBytes else {
                lastJournalError = "ember journal exceeds \(Self.maxJournalBytes) bytes"
                return
            }
            try ProtectedFile.replace(journalURL, with: data, protectionClass: ProtectedFile.untilFirstUnlock)
            lastJournalError = nil
        } catch {
            lastJournalError = error.localizedDescription
        }
    }

    private func encodeReply(requestID: String, reply: EmberBridgeReply) -> String {
        switch reply {
        case .result(let text, let model, let usage):
            let payload: [String: Any] = [
                "requestId": requestID,
                "doctrineVersion": config.doctrineVersion,
                "text": SecretText.scrub(text),
                "model": model,
                "usage": usage.dictionary,
            ]
            return EmberSocketIO.encodeEvent(namespace: config.namespace, name: "external:result", payload: payload)
        case .failure(let code):
            return encodeFailure(requestID: requestID, code: code)
        }
    }

    private func encodeFailure(requestID: String, code: EmberBridgeFailureCode) -> String {
        EmberSocketIO.encodeEvent(namespace: config.namespace, name: "external:failure", payload: [
            "requestId": requestID,
            "code": code.rawValue,
        ])
    }

    private func runReceiveLoop(_ task: URLSessionWebSocketTask, bridgeToken: String) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                let text: String
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(decoding: d, as: UTF8.self)
                @unknown default: continue
                }
                let decoded = EmberSocketIO.decode(text)
                if case .event(let ns, let name, _) = decoded, ns == config.namespace, name == "external:request" {
                    Task { [weak self] in
                        guard let self else { return }
                        let frames = await self.handleFrame(text)
                        for frame in frames { try? await task.send(.string(frame)) }
                    }
                } else {
                    let frames = await handleFrame(text)
                    for frame in frames { try? await task.send(.string(frame)) }
                }
            } catch {
                if !Task.isCancelled { state = .degraded(error.localizedDescription) }
                break
            }
        }
    }
}

public struct EmberDocsConnector: Sendable {
    public static let apiKeyAccount = "docs-mcp-key"
    public let endpoint: URL
    private let secrets: ConnectorSecretStore
    private let transport: ConnectorHTTPTransport

    public init(endpoint: URL,
                secrets: ConnectorSecretStore = ConnectorSecretStore(kind: .ember),
                transport: @escaping ConnectorHTTPTransport = ConnectorTransport.urlSession) {
        self.endpoint = endpoint
        self.secrets = secrets
        self.transport = transport
    }

    public func listRooms() async throws -> [String: Any] {
        try await callMCP(tool: "ember_list_rooms", arguments: [:])
    }

    public func listDocs(room: String) async throws -> [String: Any] {
        try await callMCP(tool: "ember_list_docs", arguments: ["room": room])
    }

    public func publishDoc(room: String, title: String, markdown: String, docID: String? = nil,
                           note: String? = nil, approved: Bool) async throws -> [String: Any] {
        guard room == "~me" || approved else {
            throw ExternalConnectorError.approvalRequired("ember_publish_doc:\(room)")
        }
        guard !SecretText.containsCredentials(title + "\n" + markdown) else {
            throw ExternalConnectorError.secretBlocked
        }
        var args: [String: Any] = ["room": room, "title": title, "markdown": markdown]
        if let docID, !docID.isEmpty { args["docId"] = docID }
        if let note, !note.isEmpty { args["note"] = note }
        return try await callMCP(tool: "ember_publish_doc", arguments: args)
    }

    private func callMCP(tool: String, arguments: [String: Any]) async throws -> [String: Any] {
        let key: String
        switch secrets.readStatus(Self.apiKeyAccount) {
        case .found(let k) where !k.isEmpty: key = k
        case .unavailable: throw ExternalConnectorError.keychainUnavailable("ember:\(Self.apiKeyAccount)")
        case .found, .missing, .failed: throw ExternalConnectorError.missingCredential("ember:\(Self.apiKeyAccount)")
        }
        let body: [String: Any] = [
            "jsonrpc": "2.0",
            "id": UUID().uuidString,
            "method": "tools/call",
            "params": ["name": tool, "arguments": arguments],
        ]
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let (data, http) = try await transport(req)
        guard (200...299).contains(http.statusCode) else {
            throw ExternalConnectorError.httpStatus(http.statusCode, tool)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExternalConnectorError.invalidResponse("MCP JSON-RPC response for \(tool)")
        }
        if let error = obj["error"] as? [String: Any] {
            let msg = error["message"] as? String ?? "mcp_error"
            throw ExternalConnectorError.invalidResponse(msg)
        }
        guard let result = obj["result"] as? [String: Any] else {
            throw ExternalConnectorError.invalidResponse("missing MCP result for \(tool)")
        }
        let contentText = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        if (result["isError"] as? Bool) == true {
            throw ExternalConnectorError.invalidResponse(contentText.isEmpty ? "mcp_tool_error" : contentText)
        }
        if !contentText.isEmpty,
           let parsed = try? JSONSerialization.jsonObject(with: Data(contentText.utf8)) as? [String: Any] {
            return parsed
        }
        return result
    }
}

public struct EmberTriggerConnector: Sendable {
    public static let triggerSecretAccount = "trigger-token"
    public let endpoint: URL
    private let secrets: ConnectorSecretStore
    private let transport: ConnectorHTTPTransport

    public init(origin: URL,
                secrets: ConnectorSecretStore = ConnectorSecretStore(kind: .ember),
                transport: @escaping ConnectorHTTPTransport = ConnectorTransport.urlSession) {
        self.endpoint = origin.appendingPathComponent("api/triggers/fire")
        self.secrets = secrets
        self.transport = transport
    }

    public init(endpoint: URL,
                secrets: ConnectorSecretStore = ConnectorSecretStore(kind: .ember),
                transport: @escaping ConnectorHTTPTransport = ConnectorTransport.urlSession) {
        self.endpoint = endpoint
        self.secrets = secrets
        self.transport = transport
    }

    public func fire(now: Date = Date(), jti: String = UUID().uuidString) async throws -> [String: Any] {
        let token: String
        switch secrets.readStatus(Self.triggerSecretAccount) {
        case .found(let t) where !t.isEmpty: token = t
        case .unavailable: throw ExternalConnectorError.keychainUnavailable("ember:\(Self.triggerSecretAccount)")
        case .found, .missing, .failed: throw ExternalConnectorError.missingCredential("ember:\(Self.triggerSecretAccount)")
        }
        let body: [String: Any] = [
            "jti": jti,
            "ts": Int(now.timeIntervalSince1970),
        ]
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        let headerValue = token.lowercased().hasPrefix("bearer ") ? token : "Bearer \(token)"
        req.setValue(headerValue, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let (data, http) = try await transport(req)
        guard (200...299).contains(http.statusCode) else {
            throw ExternalConnectorError.httpStatus(http.statusCode, "ember_trigger_fire")
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? ["status": http.statusCode]
    }
}
