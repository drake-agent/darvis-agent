import Foundation
import DarvisHost

extension SelfTest {
    static func routineChangeFlagCases() async throws {
        func ms(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }
        let clock = ContinuousClock()

        let quiet = RoutineChangeFlag()
        let before = quiet.checks
        let w1 = await clock.measure { await quiet.wait(upTo: .seconds(2)) }
        let reads = quiet.checks - before
        print("W1 flag reads during a 2 s wait: \(reads), lasted \(Int(ms(w1))) ms")
        try require(ms(w1) >= 1900 && ms(w1) < 2500, "W1: a wait with no raise lasts its interval (\(Int(ms(w1))) ms)")
        try require(reads <= 2, "W1: a wait with no raise reads the flag at most twice (\(reads))")

        var lags: [Double] = []
        for _ in 0..<5 {
            let flag = RoutineChangeFlag()
            let raisedAt = RaiseTime()
            let raiser = Task {
                try? await Task.sleep(for: .milliseconds(300))
                raisedAt.set(clock.now)
                flag.raise()
            }
            await flag.wait(upTo: .seconds(5))
            let returned = clock.now
            await raiser.value
            guard let at = raisedAt.get() else { throw CheckError.failed("W2: the raise never happened") }
            lags.append(ms(returned - at))
        }
        let sorted = lags.sorted()
        print("W2 raise-to-return lag ms: median \(String(format: "%.2f", sorted[2])), max \(String(format: "%.2f", sorted[4]))")
        try require(sorted[2] <= 10 && sorted[4] <= 20, "W2: a raise wakes a parked wait within 10 ms (median) and 20 ms (max)")

        let early = RoutineChangeFlag()
        early.raise()
        let w3a = await clock.measure { await early.wait(upTo: .seconds(5)) }
        let w3b = await clock.measure { await early.wait(upTo: .milliseconds(200)) }
        try require(ms(w3a) <= 20, "W3: a raise before the wait returns it at once (\(Int(ms(w3a))) ms)")
        try require(ms(w3b) >= 180, "W3: the next wait lasts its interval, the raise was used up (\(Int(ms(w3b))) ms)")

        let cancelled = RoutineChangeFlag()
        let waiter = Task { await cancelled.wait(upTo: .seconds(5)); return clock.now }
        try await Task.sleep(for: .milliseconds(100))
        let cancelAt = clock.now
        waiter.cancel()
        let ended = await waiter.value
        try require(ms(ended - cancelAt) <= 50, "W4: a cancelled wait returns within 50 ms (\(Int(ms(ended - cancelAt))) ms)")

        let storm = RoutineChangeFlag()
        let w5 = await clock.measure {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await storm.wait(upTo: .seconds(5)) }
                for _ in 0..<8 { group.addTask { for _ in 0..<200 { storm.raise() } } }
            }
        }
        try require(ms(w5) < 1000, "W5: a raise storm around one wait ends in under 1 s (\(Int(ms(w5))) ms)")
        print("DARVIS_ROUTINE_CHANGE_FLAG_OK")
    }
}

private final class RaiseTime: @unchecked Sendable {
    private let lock = NSLock()
    private var value: ContinuousClock.Instant?
    func set(_ instant: ContinuousClock.Instant) { lock.withLock { value = instant } }
    func get() -> ContinuousClock.Instant? { lock.withLock { value } }
}
