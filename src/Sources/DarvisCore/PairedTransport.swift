import Foundation
import Network
import Security
import os

private enum PairedTLS {
    static let suite = tls_ciphersuite_t(rawValue: 0xCCAC)!
    static func parameters(_ endpoint: PairingEndpoint) throws -> NWParameters {
        try endpoint.validate()
        let tls = NWProtocolTLS.Options()
        let key = endpoint.secret.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data(endpoint.identity.uuidString.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, key as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions, suite)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_tls_tickets_enabled(tls.securityProtocolOptions, false)
        sec_protocol_options_set_tls_resumption_enabled(tls.securityProtocolOptions, false)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        return NWParameters(tls: tls, tcp: tcp)
    }
    static func authenticated(_ connection: NWConnection) -> Bool {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return false }
        return sec_protocol_metadata_get_negotiated_tls_protocol_version(metadata.securityProtocolMetadata) == .TLSv12 &&
            sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata.securityProtocolMetadata) == suite
    }
    static let localAddressRetry: TimeInterval = 0.05
    static let serverIdleSeconds: TimeInterval = 45
    static let clientIdleSeconds: TimeInterval = 30
    static let maxClientPoolPerEndpoint = 4
    static var failure: DarvisError { .transport("Mac과의 연결을 확인하지 못했어요. 네트워크와 연결 코드를 확인해 주세요.") }
}

private struct PoolKey: Hashable, Sendable {
    let host: String
    let port: UInt16
    let identity: UUID
    let secret: Data
    init(_ endpoint: PairingEndpoint) {
        self.host = endpoint.host
        self.port = endpoint.port
        self.identity = endpoint.identity
        self.secret = endpoint.secret
    }
}

private final class ClientChannel: @unchecked Sendable {
    let key: PoolKey
    let connection: NWConnection
    let queue: DispatchQueue
    var ready = false
    var closed = false
    var lastUsed = DispatchTime.now()
    private var activeCompletion: ((Result<Data, Error>) -> Void)?
    private var activeDeadline: DispatchWorkItem?
    private var pendingPayload: Data?
    private var waitingToSend = false
    private var onClose: ((ClientChannel) -> Void)?

    init(key: PoolKey, connection: NWConnection, queue: DispatchQueue) {
        self.key = key
        self.connection = connection
        self.queue = queue
    }

    func setOnClose(_ handler: @escaping (ClientChannel) -> Void) {
        self.onClose = handler
    }

    func run(payload: Data, timeout: TimeInterval, completion: @escaping (Result<Data, Error>) -> Void) {
        queue.async { [self] in
            guard !closed, activeCompletion == nil else {
                completion(.failure(PairedTLS.failure))
                return
            }
            activeCompletion = completion
            let timer = DispatchWorkItem { [weak self] in
                self?.failAndClose(PairedTLS.failure)
            }
            activeDeadline = timer
            queue.asyncAfter(deadline: .now() + timeout, execute: timer)

            if ready {
                sendAndReceive(payload)
            } else {
                pendingPayload = payload
                waitingToSend = true
                startConnection()
            }
        }
    }

    func cancelActive() {
        queue.async { [self] in
            failAndClose(CancellationError())
        }
    }

    func closeIdle() {
        queue.async { [self] in
            guard activeCompletion == nil else { return }
            closeNow()
        }
    }

    private func startConnection() {
        connection.stateUpdateHandler = { [weak self] state in
            self?.queue.async {
                guard let self, !self.closed else { return }
                switch state {
                case .ready:
                    guard !self.ready else { return }
                    guard PairedTLS.authenticated(self.connection) else {
                        self.failAndClose(PairedTLS.failure)
                        return
                    }
                    self.ready = true
                    if self.waitingToSend, let payload = self.pendingPayload {
                        self.waitingToSend = false
                        self.pendingPayload = nil
                        self.sendAndReceive(payload)
                    }
                case .failed, .cancelled:
                    self.failAndClose(PairedTLS.failure)
                case .waiting(.posix(.EADDRINUSE)) where !self.ready:
                    self.queue.asyncAfter(deadline: .now() + PairedTLS.localAddressRetry) { [weak self] in
                        guard let self, !self.closed, !self.ready else { return }
                        self.connection.restart()
                    }
                default:
                    break
                }
            }
        }
        connection.start(queue: queue)
    }

    private func sendAndReceive(_ data: Data) {
        guard !closed, !data.isEmpty, data.count <= PairedTransport.maxRequestBytes else {
            failAndClose(PairedTLS.failure)
            return
        }
        var length = UInt32(data.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(data)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            self?.queue.async {
                guard let self, !self.closed else { return }
                if error != nil {
                    self.failAndClose(PairedTLS.failure)
                } else {
                    self.readFrame(limit: PairedTransport.maxReplyBytes) { reply in
                        self.completeSuccess(reply)
                    }
                }
            }
        })
    }

    private func readFrame(limit: Int, then: @escaping (Data) -> Void) {
        read(count: 4, buffer: Data()) { header in
            let count = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard count > 0, count <= limit else { self.failAndClose(PairedTLS.failure); return }
            self.read(count: Int(count), buffer: Data(), then: then)
        }
    }

    private func read(count: Int, buffer: Data, then: @escaping (Data) -> Void) {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: count - buffer.count) { [weak self] data, _, eof, error in
            self?.queue.async {
                guard let self, !self.closed else { return }
                var next = buffer
                if let data { next.append(data) }
                if error != nil { self.failAndClose(PairedTLS.failure) }
                else if next.count == count { then(next) }
                else if eof || data?.isEmpty != false { self.failAndClose(PairedTLS.failure) }
                else { self.read(count: count, buffer: next, then: then) }
            }
        }
    }

    private func completeSuccess(_ data: Data) {
        activeDeadline?.cancel(); activeDeadline = nil
        lastUsed = DispatchTime.now()
        let callback = activeCompletion; activeCompletion = nil
        callback?(.success(data))
    }

    private func failAndClose(_ error: Error) {
        activeDeadline?.cancel(); activeDeadline = nil
        pendingPayload = nil; waitingToSend = false
        let callback = activeCompletion; activeCompletion = nil
        closeNow()
        callback?(.failure(error))
    }

    private func closeNow() {
        guard !closed else { return }
        closed = true
        ready = false
        connection.stateUpdateHandler = nil
        connection.cancel()
        let notify = onClose; onClose = nil
        notify?(self)
    }
}

private final class PairedConnectionPool: @unchecked Sendable {
    static let shared = PairedConnectionPool()
    private let queue = DispatchQueue(label: "darvis.request.pool")
    private let lock = OSAllocatedUnfairLock(initialState: [PoolKey: [ClientChannel]]())

    func checkout(_ endpoint: PairingEndpoint) -> ClientChannel? {
        let key = PoolKey(endpoint)
        let cutoff = DispatchTime.now() - PairedTLS.clientIdleSeconds
        let result: (picked: ClientChannel?, expired: [ClientChannel]) = lock.withLock { buckets in
            guard let list = buckets[key], !list.isEmpty else { return (nil, []) }
            var live: [ClientChannel] = []
            var stale: [ClientChannel] = []
            for ch in list {
                if ch.closed || ch.lastUsed < cutoff {
                    stale.append(ch)
                } else {
                    live.append(ch)
                }
            }
            let chosen = live.popLast()
            if live.isEmpty { buckets.removeValue(forKey: key) } else { buckets[key] = live }
            return (chosen, stale)
        }
        for ch in result.expired { ch.closeIdle() }
        return result.picked
    }

    func checkin(_ channel: ClientChannel) {
        guard !channel.closed, channel.ready else { channel.closeIdle(); return }
        let evicted: ClientChannel? = lock.withLock { buckets in
            var list = buckets[channel.key] ?? []
            list.removeAll { $0 === channel || $0.closed }
            let dropped: ClientChannel? = list.count >= PairedTLS.maxClientPoolPerEndpoint ? list.removeFirst() : nil
            list.append(channel)
            buckets[channel.key] = list
            return dropped
        }
        evicted?.closeIdle()
    }

    func remove(_ channel: ClientChannel) {
        lock.withLock { buckets in
            guard var list = buckets[channel.key] else { return }
            list.removeAll { $0 === channel }
            if list.isEmpty { buckets.removeValue(forKey: channel.key) } else { buckets[channel.key] = list }
        }
    }

    func makeChannel(_ endpoint: PairingEndpoint) throws -> ClientChannel {
        let parameters = try PairedTLS.parameters(endpoint)
        let connection = NWConnection(host: .init(endpoint.host), port: .init(rawValue: endpoint.port)!, using: parameters)
        let channel = ClientChannel(key: PoolKey(endpoint), connection: connection, queue: queue)
        channel.setOnClose { [weak self] ch in self?.remove(ch) }
        return channel
    }

    func drop(for endpoint: PairingEndpoint) {
        let key = PoolKey(endpoint)
        let stale: [ClientChannel] = lock.withLock { buckets in
            buckets.removeValue(forKey: key) ?? []
        }
        for ch in stale { ch.closeIdle() }
    }
}

private final class Exchange: @unchecked Sendable {
    let id = UUID()
    let created = DispatchTime.now()
    var lastActivity = DispatchTime.now()
    var isIdle = false
    let connection: NWConnection
    let queue: DispatchQueue
    let timeout: TimeInterval
    let handler: (@Sendable (Data) async throws -> Data)
    var completion: ((Result<Data, Error>) -> Void)?
    var terminal: Result<Data, Error>?
    var deadline: DispatchWorkItem?
    var work: Task<Void, Never>?
    var started = false

    init(connection: NWConnection, queue: DispatchQueue, timeout: TimeInterval,
         handler: @escaping @Sendable (Data) async throws -> Data) {
        self.connection = connection; self.queue = queue; self.timeout = timeout
        self.handler = handler
    }
    func begin(admit: (() -> Bool)? = nil, _ completion: @escaping (Result<Data, Error>) -> Void) {
        if let terminal { completion(terminal); return }
        self.completion = completion
        armDeadline(timeout)
        connection.stateUpdateHandler = { [weak self] state in
            self?.queue.async {
                guard let self, self.terminal == nil else { return }
                switch state {
                case .ready:
                    guard !self.started else { return }
                    guard PairedTLS.authenticated(self.connection) else { self.finish(.failure(PairedTLS.failure)); return }
                    if let admit, !admit() { self.finish(.failure(PairedTLS.failure)); return }
                    self.started = true
                    self.readNextRequest(initial: true)
                case .failed, .cancelled: self.finish(.failure(PairedTLS.failure))
                default: break
                }
            }
        }
        connection.start(queue: queue)
    }
    func finish(_ result: Result<Data, Error>) {
        guard terminal == nil else { return }
        terminal = result
        isIdle = false
        deadline?.cancel(); deadline = nil
        work?.cancel(); work = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        let callback = completion; completion = nil
        callback?(result)
    }
    private func armDeadline(_ seconds: TimeInterval) {
        deadline?.cancel()
        let timer = DispatchWorkItem { [weak self] in self?.finish(.failure(PairedTLS.failure)) }
        deadline = timer
        queue.asyncAfter(deadline: .now() + seconds, execute: timer)
    }
    private func readNextRequest(initial: Bool) {
        guard terminal == nil else { return }
        isIdle = !initial
        lastActivity = DispatchTime.now()
        armDeadline(initial ? timeout : PairedTLS.serverIdleSeconds)
        read(count: 4, buffer: Data(), allowCleanEOF: !initial) { header in
            self.isIdle = false
            self.armDeadline(self.timeout)
            let count = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard count > 0, count <= PairedTransport.maxRequestBytes else { self.finish(.failure(PairedTLS.failure)); return }
            self.read(count: Int(count), buffer: Data(), allowCleanEOF: false) { payload in
                self.dispatch(payload)
            }
        }
    }
    private func send(_ data: Data, then: @escaping () -> Void) {
        guard terminal == nil, !data.isEmpty, data.count <= PairedTransport.maxReplyBytes else { finish(.failure(PairedTLS.failure)); return }
        var length = UInt32(data.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(data)
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            self?.queue.async {
                guard let self, self.terminal == nil else { return }
                if error != nil { self.finish(.failure(PairedTLS.failure)) } else { then() }
            }
        })
    }
    private func read(count: Int, buffer: Data, allowCleanEOF: Bool, then: @escaping (Data) -> Void) {
        guard terminal == nil else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: count - buffer.count) { [weak self] data, _, eof, error in
            self?.queue.async {
                guard let self, self.terminal == nil else { return }
                var next = buffer
                if let data { next.append(data) }
                if error != nil { self.finish(.failure(PairedTLS.failure)) }
                else if next.count == count { then(next) }
                else if eof || data?.isEmpty != false {
                    if allowCleanEOF && next.isEmpty { self.finish(.success(Data())) }
                    else { self.finish(.failure(PairedTLS.failure)) }
                }
                else { self.read(count: count, buffer: next, allowCleanEOF: false, then: then) }
            }
        }
    }
    private func dispatch(_ data: Data) {
        guard terminal == nil else { finish(.failure(PairedTLS.failure)); return }
        work = Task { [weak self, handler = self.handler] in
            do {
                try Task.checkCancellation()
                let result = try await handler(data)
                guard let self else { return }
                self.queue.async { [self] in
                    guard self.terminal == nil else { return }
                    self.send(result) {
                        self.readNextRequest(initial: false)
                    }
                }
            } catch {
                guard let self else { return }
                self.queue.async { self.finish(.failure(PairedTLS.failure)) }
            }
        }
    }
}

public enum PairedTransport {
    public static let maxRequestBytes = 65_536
    public static let maxReplyBytes = 4_000_000
    public static let exchangeSeconds: TimeInterval = 15
    static let listenerStartupSeconds: TimeInterval = 15

    public static func dropPool(for endpoint: PairingEndpoint) {
        PairedConnectionPool.shared.drop(for: endpoint)
    }

    public static func request(_ payload: Data, endpoint: PairingEndpoint, timeout: TimeInterval = exchangeSeconds) async throws -> Data {
        try Task.checkCancellation()
        guard !payload.isEmpty, payload.count <= maxRequestBytes, timeout.isFinite, timeout > 0 else { throw DarvisError.invalidRequest }
        let clamped = min(timeout, exchangeSeconds)
        let deadline = ContinuousClock.now.advanced(by: .seconds(clamped))

        if let pooled = PairedConnectionPool.shared.checkout(endpoint) {
            do {
                let data = try await runChannel(pooled, payload: payload, timeout: clamped)
                PairedConnectionPool.shared.checkin(pooled)
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                let remaining = remainingSeconds(until: deadline)
                guard remaining > 0.02 else { throw PairedTLS.failure }
                return try await requestFresh(payload, endpoint: endpoint, timeout: remaining)
            }
        }

        return try await requestFresh(payload, endpoint: endpoint, timeout: clamped)
    }

    private static func requestFresh(_ payload: Data, endpoint: PairingEndpoint, timeout: TimeInterval) async throws -> Data {
        let channel = try PairedConnectionPool.shared.makeChannel(endpoint)
        let data = try await runChannel(channel, payload: payload, timeout: timeout)
        PairedConnectionPool.shared.checkin(channel)
        return data
    }

    private static func runChannel(_ channel: ClientChannel, payload: Data, timeout: TimeInterval) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                channel.run(payload: payload, timeout: timeout) { continuation.resume(with: $0) }
            }
        } onCancel: {
            channel.cancelActive()
        }
    }

    private static func remainingSeconds(until deadline: ContinuousClock.Instant) -> TimeInterval {
        let diff = deadline - ContinuousClock.now
        return Double(diff.components.seconds) + Double(diff.components.attoseconds) / 1e18
    }
}

public final class PairedListener: @unchecked Sendable {
    private let queue = DispatchQueue(label: "darvis.listener")
    private var listener: NWListener?
    private var ready = false
    private var connections: [UUID: Exchange] = [:]
    private var pending: [UUID: Exchange] = [:]
    private var handshakes: [UUID: DispatchWorkItem] = [:]
    private var generation = UUID()
    private var startup: CheckedContinuation<Void, Error>?
    private var startupTimer: DispatchWorkItem?
    private let closing = DispatchGroup()
    public init() {}

    public func start(endpoint: PairingEndpoint, bindHost: String,
                      handler: @escaping @Sendable (Data) async throws -> Data) async throws {
        try endpoint.validate()
        _ = try PairingEndpoint(host: bindHost, port: endpoint.port, name: endpoint.name, identity: endpoint.identity, secret: endpoint.secret)
        guard bindHost == endpoint.host else { throw DarvisError.invalidRequest }
        let parameters = try PairedTLS.parameters(endpoint)
        parameters.requiredLocalEndpoint = .hostPort(host: .init(bindHost), port: .init(rawValue: endpoint.port)!)
        let candidate = try NWListener(using: parameters)
        let attempt = StartAttempt()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                afterClosing {
                    guard !attempt.cancelled else { continuation.resume(throwing: CancellationError()); return }
                    guard self.listener == nil else { continuation.resume(throwing: DarvisError.invalidTransition); return }
                    let token = UUID()
                    self.generation = token
                    self.listener = candidate
                    self.startup = continuation
                    let timer = DispatchWorkItem { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.stopOnQueue()
                    }
                    self.startupTimer = timer
                    self.queue.asyncAfter(deadline: .now() + PairedTransport.listenerStartupSeconds, execute: timer)
                    candidate.stateUpdateHandler = { [weak self] state in
                        self?.queue.async {
                            guard let self, self.generation == token else { return }
                            switch state {
                            case .ready:
                                self.ready = true
                                self.startupTimer?.cancel(); self.startupTimer = nil
                                self.finishStartup(.success(()))
                            case .waiting: self.ready = false
                            case .failed, .cancelled: self.stopOnQueue()
                            default: break
                            }
                        }
                    }
                    candidate.newConnectionHandler = { [weak self] connection in
                        guard let self else { connection.cancel(); return }
                        self.queue.async {
                            guard self.generation == token, self.listener != nil else { connection.cancel(); return }
                            if self.pending.count >= ConnectionSlots.pendingLimit {
                                guard let victim = self.evictionCandidate() else { connection.cancel(); return }
                                self.handshakes.removeValue(forKey: victim)?.cancel()
                                self.pending.removeValue(forKey: victim)?.finish(.failure(PairedTLS.failure))
                            }
                            let exchange = Exchange(connection: connection, queue: self.queue, timeout: PairedTransport.exchangeSeconds, handler: handler)
                            let id = exchange.id
                            self.pending[id] = exchange
                            let handshake = DispatchWorkItem { [weak self] in
                                guard let self, self.pending.removeValue(forKey: id) != nil else { return }
                                self.handshakes.removeValue(forKey: id)
                                exchange.finish(.failure(PairedTLS.failure))
                            }
                            self.handshakes[id] = handshake
                            self.queue.asyncAfter(deadline: .now() + ConnectionSlots.handshakeSeconds, execute: handshake)
                            exchange.begin(admit: { [weak self] in
                                guard let self, self.generation == token, self.listener != nil else { return false }
                                self.handshakes.removeValue(forKey: id)?.cancel()
                                guard self.pending.removeValue(forKey: id) != nil else { return false }
                                if self.connections.count >= ConnectionSlots.authenticatedLimit {
                                    if let idleVictim = self.connections.values.filter(\.isIdle).min(by: { $0.lastActivity < $1.lastActivity }) {
                                        self.connections.removeValue(forKey: idleVictim.id)?.finish(.success(Data()))
                                    } else {
                                        return false
                                    }
                                }
                                self.connections[id] = exchange
                                return true
                            }) { [weak self] _ in
                                self?.handshakes.removeValue(forKey: id)?.cancel()
                                self?.pending.removeValue(forKey: id)
                                self?.connections.removeValue(forKey: id)
                            }
                        }
                    }
                    candidate.start(queue: self.queue)
                }
            }
        } onCancel: {
            self.queue.async {
                attempt.cancelled = true
                if self.listener === candidate { self.stopOnQueue() }
            }
        }
    }
    public func stop() async {
        await withCheckedContinuation { continuation in
            queue.async {
                self.stopOnQueue()
                self.afterClosing { continuation.resume() }
            }
        }
    }
    private func afterClosing(_ body: @escaping () -> Void) {
        var ran = false
        let once = { if !ran { ran = true; body() } }
        closing.notify(queue: queue, execute: once)
        queue.asyncAfter(deadline: .now() + 2, execute: once)
    }
    public func isListening() async -> Bool {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: self.ready) } }
    }
    private func stopOnQueue() {
        ready = false
        generation = UUID()
        if let old = listener {
            old.newConnectionHandler = nil
            closing.enter()
            var released = false
            old.stateUpdateHandler = { [closing] state in
                switch state {
                case .cancelled, .failed: if !released { released = true; closing.leave() }
                default: break
                }
            }
            old.cancel()
        }
        listener = nil
        startupTimer?.cancel(); startupTimer = nil
        finishStartup(.failure(PairedTLS.failure))
        for item in handshakes.values { item.cancel() }
        handshakes.removeAll()
        for exchange in Array(pending.values) { exchange.finish(.failure(CancellationError())) }
        pending.removeAll()
        for exchange in Array(connections.values) { exchange.finish(.failure(CancellationError())) }
        connections.removeAll()
    }
    private func evictionCandidate() -> UUID? {
        let byPeer = Dictionary(grouping: pending.values) { exchange -> String in
            if case let .hostPort(host, _) = exchange.connection.endpoint { return "\(host)" }
            return "\(exchange.connection.endpoint)"
        }
        return byPeer.values.max { $0.count < $1.count }?.min { $0.created < $1.created }?.id
    }
    private func finishStartup(_ result: Result<Void, Error>) {
        let pending = startup
        startup = nil
        pending?.resume(with: result)
    }
}

private enum ConnectionSlots {
    static let authenticatedLimit = 16
    static let pendingLimit = 32
    static let handshakeSeconds: TimeInterval = 2
}

private final class StartAttempt: @unchecked Sendable { var cancelled = false }
