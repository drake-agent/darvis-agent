import Foundation
import CryptoKit
import Network
import DarvisCore

public struct WebhookSignatureConfig: Codable, Sendable, Equatable {
    public enum Encoding: String, Codable, Sendable, Equatable { case hex, base64 }

    public let header: String
    public let prefix: String
    public let encoding: Encoding
    public let signTimestamp: Bool

    public init(header: String = "x-hub-signature-256", prefix: String = "sha256=",
                encoding: Encoding = .hex, signTimestamp: Bool = true) {
        self.header = header.lowercased()
        self.prefix = prefix
        self.encoding = encoding
        self.signTimestamp = signTimestamp
    }
}

public struct WebhookFilter: Codable, Sendable, Equatable {
    public let path: String
    public let equals: String?
    public let notEquals: String?
    public let exists: Bool?

    public init(path: String, equals: String? = nil, notEquals: String? = nil, exists: Bool? = nil) {
        self.path = path
        self.equals = equals
        self.notEquals = notEquals
        self.exists = exists
    }
}

public struct WebhookSubscription: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let secretAccount: String
    public let signature: WebhookSignatureConfig
    public let deliveryIDHeader: String
    public let timestampHeader: String
    public let maxDeliveryAgeMinutes: Int?
    public let filters: [WebhookFilter]

    public init(id: String, secretAccount: String, signature: WebhookSignatureConfig = .init(),
                deliveryIDHeader: String = "x-delivery-id", timestampHeader: String = "x-webhook-timestamp",
                maxDeliveryAgeMinutes: Int? = 10, filters: [WebhookFilter] = []) {
        self.id = id
        self.secretAccount = secretAccount
        self.signature = signature
        self.deliveryIDHeader = deliveryIDHeader.lowercased()
        self.timestampHeader = timestampHeader.lowercased()
        self.maxDeliveryAgeMinutes = maxDeliveryAgeMinutes
        self.filters = Array(filters.prefix(16))
    }
}

public struct WebhookDelivery: Sendable, Equatable {
    public let subscriptionID: String
    public let headers: [String: String]
    public let body: Data
    public let receivedAt: Date

    public init(subscriptionID: String, headers: [String: String], body: Data, receivedAt: Date = Date()) {
        self.subscriptionID = subscriptionID
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { _, last in last })
        self.body = body
        self.receivedAt = receivedAt
    }
}

public enum WebhookVerification: Sendable, Equatable {
    case accepted(ExternalConnectorEvent)
    case filteredOut
    case rejected(status: Int, reason: EventReason, message: String)
}

public enum WebhookVerifier {
    public static let maxBodyBytes = 65_536

    public static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= (x ^ y) }
        return diff == 0
    }

    public static func sign(body: Data, secret: String, config: WebhookSignatureConfig = .init(), timestamp: String? = nil) -> String {
        let signedData = signedPayload(body: body, config: config, timestamp: timestamp)
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = Data(HMAC<SHA256>.authenticationCode(for: signedData, using: key))
        let encoded: String
        switch config.encoding {
        case .hex:
            encoded = mac.map { String(format: "%02x", $0) }.joined() // pattern-ok:
        case .base64:
            encoded = mac.base64EncodedString()
        }
        return config.prefix + encoded
    }

    private static func signedPayload(body: Data, config: WebhookSignatureConfig, timestamp: String?) -> Data {
        guard config.signTimestamp, let ts = timestamp, !ts.isEmpty else { return body }
        var combined = Data("\(ts).".utf8)
        combined.append(body)
        return combined
    }

    private static func decodeMAC(_ headerValue: String, config: WebhookSignatureConfig) -> Data? {
        guard headerValue.hasPrefix(config.prefix) else { return nil }
        let raw = String(headerValue.dropFirst(config.prefix.count)).trimmingCharacters(in: .whitespaces)
        switch config.encoding {
        case .hex:
            guard raw.count == 64 else { return nil }
            var bytes = Data(capacity: 32)
            var idx = raw.startIndex
            while idx < raw.endIndex {
                let next = raw.index(idx, offsetBy: 2)
                guard let byte = UInt8(raw[idx..<next], radix: 16) else { return nil }
                bytes.append(byte)
                idx = next
            }
            return bytes
        case .base64:
            guard let decoded = Data(base64Encoded: raw), decoded.count == 32 else { return nil }
            return decoded
        }
    }

    public static func verify(_ delivery: WebhookDelivery, subscription: WebhookSubscription, secret: String?) -> WebhookVerification {
        guard delivery.body.count <= maxBodyBytes else {
            return .rejected(status: 413, reason: .tooLarge, message: "payload exceeds 64 KB cap")
        }
        guard let secret, !secret.isEmpty else {
            return .rejected(status: 401, reason: .badSignature, message: "missing webhook secret")
        }
        guard let provided = delivery.headers[subscription.signature.header], !provided.isEmpty else {
            return .rejected(status: 401, reason: .badSignature, message: "missing signature header")
        }

        let rawTS = delivery.headers[subscription.timestampHeader]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if subscription.maxDeliveryAgeMinutes != nil && !subscription.signature.signTimestamp {
            return .rejected(status: 400, reason: .stale, message: "maxDeliveryAgeMinutes requires signed timestamp")
        }
        if subscription.signature.signTimestamp {
            guard let rawTS, !rawTS.isEmpty else {
                return .rejected(status: 400, reason: .stale, message: "missing signed timestamp header")
            }
        }
        if let maxAgeMin = subscription.maxDeliveryAgeMinutes {
            guard let rawTS, !rawTS.isEmpty, let sentAt = parseTimestamp(rawTS) else {
                return .rejected(status: 400, reason: .stale, message: "missing or unreadable signed webhook timestamp")
            }
            let age = abs(delivery.receivedAt.timeIntervalSince(sentAt))
            if !age.isFinite || age > Double(maxAgeMin) * 60.0 {
                return .rejected(status: 400, reason: .stale, message: "webhook delivery outside replay window")
            }
        }

        guard let providedMAC = decodeMAC(provided, config: subscription.signature) else {
            return .rejected(status: 401, reason: .badSignature, message: "malformed signature encoding")
        }
        let payloadToVerify = signedPayload(body: delivery.body, config: subscription.signature, timestamp: rawTS)
        let key = SymmetricKey(data: Data(secret.utf8))
        let expectedMAC = Data(HMAC<SHA256>.authenticationCode(for: payloadToVerify, using: key))
        guard constantTimeEquals(providedMAC, expectedMAC) else {
            return .rejected(status: 401, reason: .badSignature, message: "signature mismatch")
        }

        let jsonBody = try? JSONSerialization.jsonObject(with: delivery.body)
        if !subscription.filters.isEmpty {
            for filter in subscription.filters where !matches(filter, headers: delivery.headers, jsonBody: jsonBody) {
                return .filteredOut
            }
        }

        let bodyDigest = delivery.body.sha256Hex
        let eventKey = (subscription.signature.signTimestamp && !(rawTS ?? "").isEmpty)
            ? "\(rawTS!):\(bodyDigest)"
            : bodyDigest

        let rawText = String(decoding: delivery.body, as: UTF8.self)
        let eventName = delivery.headers["x-event"] ?? delivery.headers["x-github-event"] ?? "webhook"
        let summary = SecretText.scrub("\(subscription.id) · \(eventName)")
        let event = ExternalConnectorEvent(
            kind: .webhook,
            subscriptionID: subscription.id,
            eventKey: eventKey,
            actorID: nil,
            isSelf: false,
            summary: summary,
            untrustedBody: rawText,
            receivedAt: delivery.receivedAt
        )
        return .accepted(event)
    }

    private static func parseTimestamp(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let epoch = Double(trimmed), epoch.isFinite, epoch > 0, epoch < 10_000_000_000 {
            return Date(timeIntervalSince1970: epoch)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: trimmed)
    }

    private static func matches(_ filter: WebhookFilter, headers: [String: String], jsonBody: Any?) -> Bool {
        let parts = filter.path.split(separator: ".").map(String.init)
        guard let root = parts.first else { return false }
        let resolved: Any?
        if root == "headers", parts.count == 2 {
            resolved = headers[parts[1].lowercased()]
        } else if root == "body", parts.count >= 2 {
            var current: Any? = jsonBody
            for segment in parts.dropFirst() {
                if let dict = current as? [String: Any] {
                    current = dict[segment]
                } else {
                    current = nil
                    break
                }
            }
            resolved = current
        } else {
            resolved = nil
        }

        if let wantExists = filter.exists {
            if wantExists && resolved == nil { return false }
            if !wantExists && resolved != nil { return false }
        }
        if let eq = filter.equals {
            guard let str = stringifyScalar(resolved), str == eq else { return false }
        }
        if let neq = filter.notEquals {
            guard let str = stringifyScalar(resolved), str != neq else { return false }
        }
        return true
    }

    private static func stringifyScalar(_ value: Any?) -> String? {
        switch value {
        case let s as String:
            return s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return n.boolValue ? "true" : "false"
            }
            return n.stringValue
        default:
            return nil
        }
    }
}

public actor WebhookConnector: ExternalConnector {
    public nonisolated let kind: ExternalConnectorKind = .webhook

    private let bindPort: UInt16
    private let secrets: ConnectorSecretStore
    private var subscriptions: [String: WebhookSubscription]
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "app.darvis.connector.webhook")
    private var emit: (@Sendable (ExternalConnectorEvent) async -> Void)?
    private var state: ConnectorHealth.State = .stopped
    private var lastEventAt: Date?
    public private(set) var listeningPort: UInt16 = 0

    public init(port: UInt16 = 0, subscriptions: [WebhookSubscription] = [],
                secrets: ConnectorSecretStore = ConnectorSecretStore(kind: .webhook)) {
        self.bindPort = port
        self.secrets = secrets
        self.subscriptions = Dictionary(uniqueKeysWithValues: subscriptions.map { ($0.id, $0) })
    }

    public func upsert(_ subscription: WebhookSubscription) {
        subscriptions[subscription.id] = subscription
    }

    public func start(emit: @escaping @Sendable (ExternalConnectorEvent) async -> Void) async throws {
        self.emit = emit
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: bindPort) ?? .any)
        params.acceptLocalOnly = true
        let listener = try NWListener(using: params)
        self.listener = listener
        self.state = .connecting

        let actualPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = OnceFlag()
            listener.stateUpdateHandler = { [weak self] newState in
                switch newState {
                case .ready:
                    let port = listener.port?.rawValue ?? 0
                    Task { await self?.markReady(port: port) }
                    if once.claim() { continuation.resume(returning: port) }
                case .failed(let error):
                    Task { await self?.markDegraded(error.localizedDescription) }
                    if once.claim() { continuation.resume(throwing: error) }
                case .waiting(let error):
                    Task { await self?.markDegraded(error.localizedDescription) }
                    if once.claim() {
                        listener.cancel()
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if once.claim() {
                        continuation.resume(throwing: ExternalConnectorError.invalidConfiguration("webhook listener cancelled before ready"))
                    }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                Task { await self.handleConnection(connection) }
            }
            listener.start(queue: queue)
        }
        markReady(port: actualPort)
    }

    public func stop() async {
        listener?.cancel()
        listener = nil
        listeningPort = 0
        state = .stopped
    }

    public func health() async -> ConnectorHealth {
        ConnectorHealth(kind: .webhook, state: state, lastEventAt: lastEventAt,
                        detail: listeningPort > 0 ? "127.0.0.1:\(listeningPort)" : "")
    }

    private func markReady(port: UInt16) {
        listeningPort = port
        state = .connected
    }

    private func markDegraded(_ message: String) {
        state = .degraded(message)
    }

    public func handleDelivery(_ delivery: WebhookDelivery) async -> (status: Int, body: String) {
        guard let sub = subscriptions[delivery.subscriptionID] else {
            return (404, #"{"error":"unknown_subscription"}"#)
        }
        let secret: String?
        switch secrets.readStatus(sub.secretAccount) {
        case .found(let s): secret = s
        case .unavailable: return (503, #"{"error":"keychain_unavailable"}"#)
        case .missing, .failed: secret = nil
        }
        switch WebhookVerifier.verify(delivery, subscription: sub, secret: secret) {
        case .accepted(let event):
            lastEventAt = event.receivedAt
            if let emit { await emit(event) }
            return (202, #"{"status":"accepted"}"#)
        case .filteredOut:
            return (200, #"{"status":"filtered"}"#)
        case .rejected(let status, let reason, _):
            return (status, #"{"error":"\#(reason.rawValue)"}"#)
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTP(connection: connection, buffer: Data())
    }

    private nonisolated func receiveHTTP(connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] chunk, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var next = buffer
            if let chunk { next.append(chunk) }
            if next.count > WebhookVerifier.maxBodyBytes + 16_384 {
                Self.sendHTTP(connection: connection, status: 413, body: #"{"error":"too_large"}"#)
                return
            }
            switch Self.tryParseHTTP(next) {
            case .incomplete:
                if isComplete || error != nil {
                    Self.sendHTTP(connection: connection, status: 400, body: #"{"error":"bad_request"}"#)
                } else {
                    self.receiveHTTP(connection: connection, buffer: next)
                }
            case .invalid(let status, let err):
                Self.sendHTTP(connection: connection, status: status, body: #"{"error":"\#(err)"}"#)
            case .complete(let parsed):
                Task {
                    let (status, body): (Int, String)
                    if parsed.method == "POST", parsed.path.hasPrefix("/v1/webhook/") {
                        let subID = String(parsed.path.dropFirst("/v1/webhook/".count)).split(separator: "?").first.map(String.init) ?? ""
                        (status, body) = await self.handleDelivery(WebhookDelivery(subscriptionID: subID, headers: parsed.headers, body: parsed.body))
                    } else {
                        (status, body) = (404, #"{"error":"not_found"}"#)
                    }
                    Self.sendHTTP(connection: connection, status: status, body: body)
                }
            }
        }
    }

    package enum HTTPParseResult: Equatable {
        case incomplete
        case invalid(status: Int, error: String)
        case complete(HTTPParsedRequest)
    }

    package struct HTTPParsedRequest: Equatable {
        package let method: String
        package let path: String
        package let headers: [String: String]
        package let body: Data
    }

    package nonisolated static func tryParseHTTP(_ data: Data) -> HTTPParseResult {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = data.range(of: separator) else {
            return data.count > 16_384 ? .invalid(status: 431, error: "headers_too_large") : .incomplete
        }
        let headText = String(decoding: data[..<headerEnd.lowerBound], as: UTF8.self)
        let lines = headText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .invalid(status: 400, error: "bad_request") }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return .invalid(status: 400, error: "bad_request") }
        let method = String(parts[0]), path = String(parts[1])

        var headers: [String: String] = [:]
        var seenContentLength = false
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .invalid(status: 400, error: "malformed_header") }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "transfer-encoding" {
                return .invalid(status: 411, error: "transfer_encoding_unsupported")
            }
            if name == "content-length" {
                if seenContentLength { return .invalid(status: 400, error: "duplicate_content_length") }
                seenContentLength = true
            }
            headers[name] = value
        }

        let contentLength: Int
        if let rawLength = headers["content-length"] {
            guard !rawLength.isEmpty,
                  rawLength.unicodeScalars.allSatisfy({ $0.value >= 0x30 && $0.value <= 0x39 }),
                  let parsed = Int(rawLength), parsed >= 0 else {
                return .invalid(status: 400, error: "invalid_content_length")
            }
            guard parsed <= WebhookVerifier.maxBodyBytes else {
                return .invalid(status: 413, error: "too_large")
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        let bodyStart = headerEnd.upperBound
        let available = data.count - bodyStart
        guard available >= contentLength else { return .incomplete }
        let body = Data(data[bodyStart..<(bodyStart + contentLength)])
        return .complete(HTTPParsedRequest(method: method, path: path, headers: headers, body: body))
    }

    private nonisolated static func sendHTTP(connection: NWConnection, status: Int, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status) OK\r\nContent-Type: application/json\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(bodyData)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.withLock {
            guard !done else { return false }
            done = true
            return true
        }
    }
}
