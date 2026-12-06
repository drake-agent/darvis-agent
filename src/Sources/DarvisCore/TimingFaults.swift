import Foundation

public final class TimingFaults: @unchecked Sendable {
    public static let shared = TimingFaults()

    private let lock = NSLock()
    private var seed: UInt64?
    private var maximum: Int = 0
    private var visits: [String: UInt64] = [:]
    private var draws: [String: Int64] = [:]
    private var taskVisits: [String: UInt64] = [:]
    private var holdHook: (@Sendable (String, UUID) async -> Void)?
    private var noteHook: (@Sendable (String, UUID) -> Void)?

    public init() {}

    public func configure(seed: UInt64?, maximumMilliseconds: Int = 25) {
        lock.withLock { self.seed = seed; maximum = max(0, maximumMilliseconds); visits.removeAll(); draws.removeAll(); taskVisits.removeAll() }
    }

    public var isOn: Bool { lock.withLock { seed != nil } }

    public func visits(_ point: String) -> UInt64 { lock.withLock { visits[point, default: 0] } }

    public func drawLog() -> [String: Int64] { lock.withLock { draws } }

    public func delay(_ point: String) -> Duration? {
        lock.lock(); defer { lock.unlock() }
        guard seed != nil else { return nil }
        let visit = visits[point, default: 0]
        visits[point] = visit + 1
        return draw(point, visit)
    }

    public func delay(_ point: String, ordinal: UInt64) -> Duration? {
        lock.lock(); defer { lock.unlock() }
        guard seed != nil else { return nil }
        visits[point, default: 0] += 1
        return draw(point, ordinal)
    }

    public func delay(_ point: String, task: UUID) -> Duration? {
        lock.lock(); defer { lock.unlock() }
        guard seed != nil else { return nil }
        visits[point, default: 0] += 1
        let key = point + "\u{1F}" + task.uuidString
        let visit = taskVisits[key, default: 0]
        taskVisits[key] = visit + 1
        return draw(point, visit)
    }

    private func draw(_ point: String, _ visit: UInt64) -> Duration? {
        guard let seed else { return nil }
        let draw = Self.mix(seed ^ StableHash.fnv1a(point) ^ (visit &* 0x9E37_79B9_7F4A_7C15))
        guard draw & 1 == 1, maximum > 0 else { draws["\(point)#\(visit)"] = 0; return nil }
        let micros = Int64((draw >> 1) % UInt64(maximum * 1000))
        draws["\(point)#\(visit)"] = micros
        return .microseconds(micros)
    }

    public func pause(_ point: String) async {
        if let delay = delay(point) { try? await Task.sleep(for: delay) }
    }

    public func setHooks(hold: (@Sendable (String, UUID) async -> Void)?, note: (@Sendable (String, UUID) -> Void)?) {
        lock.withLock { holdHook = hold; noteHook = note }
    }

    public func hold(_ point: String) -> (@Sendable (UUID) async -> Void)? {
        guard let hook = lock.withLock({ holdHook }) else { return nil }
        return { id in await hook(point, id) }
    }

    public func note(_ point: String, _ id: UUID) {
        lock.withLock { noteHook }?(point, id)
    }

    public static func mix(_ value: UInt64) -> UInt64 {
        var z = value &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
