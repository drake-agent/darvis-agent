import Foundation
import DarvisCore

public final class PhoneAddressee: @unchecked Sendable {
    public static let idleLimit: TimeInterval = 600

    public static var bound: PhoneAddressee? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: PhoneAddressee?

    public typealias Judge = @Sendable (_ line: String, _ context: AddresseeContext) async -> AddresseeVerdict

    private let judgeLine: Judge
    private let warmJudge: @Sendable () async -> Void
    private let stopJudge: @Sendable () async -> Void
    private let idleLimit: TimeInterval
    private let state = NSLock()
    private var lastUse: ContinuousClock.Instant?
    private var idleTimer: Task<Void, Never>?

    public init(judge: @escaping Judge, warm: @escaping @Sendable () async -> Void = {}, stop: @escaping @Sendable () async -> Void = {},
                idleLimit: TimeInterval = PhoneAddressee.idleLimit) {
        judgeLine = judge; warmJudge = warm; stopJudge = stop; self.idleLimit = idleLimit
    }

    public static func luna(executable: URL, logDirectory: URL) -> PhoneAddressee {
        let holder = LunaHolder(make: { AddresseeLuna(executable: executable, logDirectory: logDirectory) })
        return PhoneAddressee(judge: { line, context in
            let luna = holder.get()
            return await AddresseeJudge.judge(line, context: context, writer: luna.writer)
        }, warm: { await holder.get().warmUp() }, stop: { await holder.take()?.stop() })
    }

    public func judge(_ line: String, context: AddresseeContext) async -> AddresseeVerdict {
        touch()
        let verdict = await judgeLine(line, context)
        touch()
        return verdict
    }

    public func warm() async {
        touch()
        await warmJudge()
    }

    private func touch() {
        let limit = idleLimit
        state.withLock {
            lastUse = ContinuousClock.now
            idleTimer?.cancel()
            idleTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(limit))
                guard !Task.isCancelled, let self else { return }
                let idle = self.state.withLock { self.lastUse.map { ContinuousClock.now - $0 >= .seconds(limit) } ?? true }
                if idle { await self.stopJudge() }
            }
        }
    }
}

private final class LunaHolder: @unchecked Sendable {
    private let lock = NSLock()
    private let make: () -> AddresseeLuna
    private var luna: AddresseeLuna?
    init(make: @escaping () -> AddresseeLuna) { self.make = make }
    func get() -> AddresseeLuna {
        lock.withLock {
            if let luna { return luna }
            let made = make()
            luna = made
            return made
        }
    }
    func take() -> AddresseeLuna? { lock.withLock { defer { luna = nil }; return luna } }
}
