import Foundation

public struct ComputerDeadlines: Sendable {
    public let input: Duration
    public let look: Duration
    public let sleep: @Sendable (Duration) async throws -> Void

    public init(input: Duration = .seconds(10), look: Duration = .seconds(15),
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.input = input; self.look = look; self.sleep = sleep
    }

    public static let standard = ComputerDeadlines()
}

extension ComputerControl {
    public static let unknownResult = "결과를 몰라요. 화면을 다시 보고 확인할게요."

    func bounded<T: Sendable>(_ limit: Duration, owner: ScreenWorkOwner, gate: (@Sendable () -> (any Error)?)?,
                              _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let race = DeadlineRace<T>()
        let lease = screenLease, sleep = deadlines.sleep
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                race.begin(continuation)
                let work = Task {
                    do {
                        let value = try await ScreenPostGate.$check.withValue(gate) { try await body() }
                        race.finish(.success(value))
                    } catch { race.finish(.failure(error)) }
                }
                let timer = Task {
                    do { try await sleep(limit) } catch { return }
                    guard !Task.isCancelled else { return }
                    if race.finish(.failure(ScreenHalt(Self.unknownResult)), before: { lease.invalidate(owner.id) }) { work.cancel() }
                }
                race.attach(work: work, timer: timer)
            }
        } onCancel: {
            race.finish(.failure(CancellationError()))
        }
    }
}

final class DeadlineRace<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?
    private var outcome: Result<T, any Error>?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    func begin(_ continuation: CheckedContinuation<T, any Error>) {
        let done = lock.withLock { () -> Result<T, any Error>? in
            if let outcome { return outcome }
            self.continuation = continuation
            return nil
        }
        if let done { continuation.resume(with: done) }
    }

    func attach(work: Task<Void, Never>, timer: Task<Void, Never>) {
        let finished = lock.withLock { () -> Bool in
            self.work = work; self.timer = timer
            return outcome != nil
        }
        if finished { work.cancel(); timer.cancel() }
    }

    @discardableResult
    func finish(_ result: Result<T, any Error>, before: () -> Void = {}) -> Bool {
        let (won, waiting, tasks) = lock.withLock { () -> (Bool, CheckedContinuation<T, any Error>?, [Task<Void, Never>]) in
            guard outcome == nil else { return (false, nil, []) }
            outcome = result
            defer { continuation = nil }
            return (true, continuation, [work, timer].compactMap { $0 })
        }
        guard won else { return false }
        before()
        for task in tasks { task.cancel() }
        waiting?.resume(with: result)
        return true
    }
}
