import Foundation
import Network

public enum MacWakeResult: Equatable, Sendable {
    case awake(probes: Int)
    case asleep(probes: Int)
}

public protocol MacWaking: Sendable {
    func wake() async -> MacWakeResult
}

public struct MacWaker: MacWaking {
    public static let port: UInt16 = 9
    public let mac: String?
    public let host: String
    public let probeEvery: Duration
    public let limit: Duration
    private let send: @Sendable (Data, String, UInt16) async -> Void
    private let probe: @Sendable () async -> Bool

    public init(mac: String?, host: String,
                send: @escaping @Sendable (Data, String, UInt16) async -> Void = MacWaker.sendDatagram,
                probe: @escaping @Sendable () async -> Bool,
                probeEvery: Duration = .seconds(2), limit: Duration = .seconds(30)) {
        self.mac = mac; self.host = host; self.send = send; self.probe = probe
        self.probeEvery = probeEvery; self.limit = limit
    }

    public static func magicPacket(mac: String) -> Data? {
        let parts = mac.split(separator: ":", omittingEmptySubsequences: false).count == 6
            ? mac.split(separator: ":", omittingEmptySubsequences: false)
            : mac.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 6 else { return nil }
        var bytes: [UInt8] = []
        for part in parts {
            guard part.count == 2, part.allSatisfy(\.isHexDigit), let byte = UInt8(part, radix: 16) else { return nil }
            bytes.append(byte)
        }
        var packet = Data(repeating: 0xFF, count: 6)
        for _ in 0..<16 { packet.append(contentsOf: bytes) }
        return packet
    }

    public static func sendsPacket(to host: String) -> Bool {
        guard let octets = IPv4.octets(host) else { return false }
        return !IPv4.isCGNAT(octets) && !IPv4.isLoopback(octets)
    }

    public func wake() async -> MacWakeResult {
        let clock = ContinuousClock()
        if let mac, let packet = Self.magicPacket(mac: mac), Self.sendsPacket(to: host) {
            for index in 0..<3 {
                if index > 0 { try? await clock.sleep(for: .milliseconds(100)) }
                if Task.isCancelled { return .asleep(probes: 0) }
                await send(packet, host, Self.port)
            }
        }
        let deadline = clock.now + limit
        var probes = 0
        while !Task.isCancelled {
            let started = clock.now
            probes += 1
            let answered = await Self.bounded(probe, within: probeEvery)
            if Task.isCancelled { break }
            if answered { return .awake(probes: probes) }
            if clock.now >= deadline { break }
            await Self.sleep(until: min(started + probeEvery, deadline), clock: clock)
        }
        return .asleep(probes: probes)
    }

    private static func sleep(until deadline: ContinuousClock.Instant, clock: ContinuousClock) async {
        await waitBetweenProbes(until: deadline, now: { clock.now })
    }

    @_spi(SelfTest)
    public static func waitBetweenProbes(until deadline: ContinuousClock.Instant,
                                         now: @escaping @Sendable () -> ContinuousClock.Instant,
                                         step: Duration? = nil, wallClockTimer: Bool = true) async {
        guard now() < deadline, !Task.isCancelled else { return }
        let timer = StrictTimer(until: deadline, now: now, step: step ?? StrictTimer.step, wallClockTimer: wallClockTimer)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                timer.start(continuation)
            }
        } onCancel: {
            timer.fire()
        }
    }

    private static func bounded(_ probe: @escaping @Sendable () async -> Bool, within: Duration) async -> Bool {
        await withTaskGroup(of: Bool?.self) { group in
            group.addTask { await probe() }
            group.addTask { try? await Task.sleep(for: within); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? false
        }
    }

    public static func sendDatagram(_ data: Data, to host: String, port: UInt16) async {
        guard !Task.isCancelled, let port = NWEndpoint.Port(rawValue: port) else { return }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .udp)
        let queue = DispatchQueue(label: "darvis.wake")
        let datagram = Datagram(connection: connection)
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard datagram.wait(continuation) else { return }
                connection.stateUpdateHandler = { state in
                    if case .failed = state { datagram.finish() }
                }
                connection.start(queue: queue)
                connection.send(content: data, completion: .contentProcessed { _ in datagram.finish() })
                queue.asyncAfter(deadline: .now() + 1) { datagram.finish() }
            }
        } onCancel: {
            datagram.finish()
        }
    }
}

private final class StrictTimer: @unchecked Sendable {
    static let step: Duration = .milliseconds(100)
    private let lock = NSLock()
    private let deadline: ContinuousClock.Instant
    private let now: @Sendable () -> ContinuousClock.Instant
    private let step: Duration
    private let wallClockTimer: Bool
    private var wall: DispatchSourceTimer?
    private var uptime: DispatchSourceTimer?
    private var clockChange: NSObjectProtocol?
    private var continuation: CheckedContinuation<Void, Never>?
    private var fired = false

    init(until deadline: ContinuousClock.Instant, now: @escaping @Sendable () -> ContinuousClock.Instant,
         step: Duration, wallClockTimer: Bool) {
        self.deadline = deadline; self.now = now; self.step = step; self.wallClockTimer = wallClockTimer
    }

    func start(_ continuation: CheckedContinuation<Void, Never>) {
        let observer = NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: nil) {
            [weak self] _ in self?.tick(wallClock: nil)
        }
        let sources = lock.withLock { () -> (DispatchSourceTimer?, DispatchSourceTimer)? in
            if fired { return nil }
            let wall = wallClockTimer ? DispatchSource.makeTimerSource(flags: .strict, queue: .global()) : nil
            let uptime = DispatchSource.makeTimerSource(flags: .strict, queue: .global())
            self.wall = wall; self.uptime = uptime; self.clockChange = observer
            self.continuation = continuation
            if let wall { arm(wall: wall) }
            arm(uptime: uptime)
            return (wall, uptime)
        }
        guard let (wall, uptime) = sources else {
            NotificationCenter.default.removeObserver(observer)
            continuation.resume()
            return
        }
        wall?.setEventHandler { [weak self] in self?.tick(wallClock: true) }
        uptime.setEventHandler { [weak self] in self?.tick(wallClock: false) }
        wall?.resume(); uptime.resume()
    }

    private func tick(wallClock: Bool?) {
        let due = lock.withLock { () -> Bool in
            guard !fired, let uptime else { return false }
            if now() >= deadline { return true }
            if wallClock != true { arm(uptime: uptime) }
            if wallClock != false, let wall { arm(wall: wall) }
            return false
        }
        if due { fire() }
    }

    private func nextStep() -> Int {
        let (seconds, attoseconds) = min(now().duration(to: deadline), step).components
        return Int(max(0, seconds * 1_000_000_000 + attoseconds / 1_000_000_000))
    }

    private func arm(wall source: DispatchSourceTimer) {
        source.schedule(wallDeadline: .now() + .nanoseconds(nextStep()), leeway: .nanoseconds(0))
    }

    private func arm(uptime source: DispatchSourceTimer) {
        source.schedule(deadline: .now() + .nanoseconds(nextStep()), leeway: .nanoseconds(0))
    }

    func fire() {
        let (sources, observer, waiter) = lock.withLock {
            () -> ([DispatchSourceTimer], NSObjectProtocol?, CheckedContinuation<Void, Never>?) in
            if fired { return ([], nil, nil) }
            fired = true
            defer { wall = nil; uptime = nil; clockChange = nil; continuation = nil }
            return ([wall, uptime].compactMap { $0 }, clockChange, continuation)
        }
        sources.forEach { $0.cancel() }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        waiter?.resume()
    }
}

private final class Datagram: @unchecked Sendable {
    private let lock = NSLock()
    private let connection: NWConnection
    private var continuation: CheckedContinuation<Void, Never>?
    private var finished = false
    init(connection: NWConnection) { self.connection = connection }

    func wait(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
        let done = lock.withLock { () -> Bool in
            if finished { return true }
            self.continuation = continuation
            return false
        }
        if done { continuation.resume() }
        return !done
    }

    func finish() {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>?? in
            if finished { return nil }
            finished = true
            defer { continuation = nil }
            return .some(continuation)
        }
        guard let waiter else { return }
        connection.cancel()
        waiter?.resume()
    }
}
