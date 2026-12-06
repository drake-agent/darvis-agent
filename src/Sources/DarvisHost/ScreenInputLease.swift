import Foundation

public struct ScreenWorkOwner: Sendable, Hashable {
    public let id: String
    public let parentID: String?
    public let label: String

    public init(id: String, parentID: String?, label: String) { self.id = id; self.parentID = parentID; self.label = label }

    public static func oneShot(label: String) -> ScreenWorkOwner {
        ScreenWorkOwner(id: "one-shot:\(UUID().uuidString)", parentID: nil, label: label)
    }
}

public enum ScreenLeaseResult: Sendable, Equatable {
    case granted(epoch: Int)
    case busy(holderLabel: String)
    case cancelled
    case refused(String)
}

public enum HumanBlock: Sendable, Hashable { case locked, sessionInactive, displaysAsleep }

public enum ScreenPostBlock: Sendable, Equatable { case stopped, held, unwatched }

public struct ScreenHalt: Error, Sendable, Equatable {
    public let text: String
    public init(_ text: String) { self.text = text }
}

public enum ScreenPostGate {
    @TaskLocal public static var check: (@Sendable () -> (any Error)?)? = nil
    public static func allow() throws { if let error = check?() { throw error } }
}

public final class ScreenInputLease: @unchecked Sendable {
    public static let cancelledText = "멈춘 작업이라 화면을 더 쓰지 않아요."
    public static let humanStopText = "사람이 Mac을 쓰고 있어 멈췄어요. 화면을 다시 본 뒤 이어서 할게요."
    public static let unwatchedText = "사람 입력을 감시할 수 없어 화면 조작을 하지 않아요."
    public static func busyText(_ holderLabel: String) -> String { "다른 작업(\(holderLabel))이 화면을 쓰고 있어 기다리다 멈췄어요." }

    private final class Waiter {
        let owner: ScreenWorkOwner
        let deadline: ContinuousClock.Instant
        let exempt: Bool
        var result: ScreenLeaseResult?
        var continuation: CheckedContinuation<ScreenLeaseResult, Never>?
        init(owner: ScreenWorkOwner, deadline: ContinuousClock.Instant, exempt: Bool) {
            self.owner = owner; self.deadline = deadline; self.exempt = exempt
        }
    }

    private enum Watch { case unknown, failed, working }
    private enum HoldCause { case humanInput, explicitStop, systemBlock }
    private struct Holder {
        let owner: ScreenWorkOwner
        var touched: ContinuousClock.Instant
        let granted: ContinuousClock.Instant
        let exempt: Bool
    }

    private let waitLimit: Duration
    private let idleRelease: Duration
    private let quietPeriod: Duration
    private let humanQuietPeriod: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let lock = NSLock()
    private var holder: Holder?
    private var queue: [Waiter] = []
    private var parents: [String: String] = [:]
    private var known: Set<String> = []
    private var ended: Set<String> = []
    private var currentEpoch = 0
    private var blocks: Set<HumanBlock> = []
    private var quietSince: ContinuousClock.Instant?
    private var holdCause: HoldCause?
    private var activeQuietPeriod: Duration
    private var watch: Watch

    public init(waitLimit: Duration = .seconds(45), idleRelease: Duration = .seconds(15), quietPeriod: Duration = .seconds(120),
                humanQuietPeriod: Duration? = nil,
                requiresWatch: Bool = false, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.waitLimit = waitLimit
        self.idleRelease = idleRelease
        self.quietPeriod = quietPeriod
        self.humanQuietPeriod = humanQuietPeriod ?? quietPeriod
        self.activeQuietPeriod = quietPeriod
        self.now = now
        self.watch = requiresWatch ? .unknown : .working
    }

    public var epoch: Int { lock.withLock { settleHold(); return currentEpoch } }
    public var holderLabel: String? { lock.withLock { holder?.owner.label } }

    public var isHeld: Bool { lock.withLock { settleHold(); return quietSince != nil } }

    public func inputRefusal(exempt: Bool = false) -> String? {
        guard !exempt else { return nil }
        return lock.withLock { settleHold(); return refusalText() }
    }

    @discardableResult
    public func humanInput(pointerMove: Bool, moveGrace: Duration) -> Bool {
        lock.withLock {
            settleHold()
            let at = now()
            if quietSince != nil { quietSince = at; return false }
            let waiting = queue.contains { !$0.exempt }
            let droppedIdle: Bool
            if let held = holder, !held.exempt, holderIdle(at: .now) {
                holder = nil
                droppedIdle = true
            } else {
                droppedIdle = false
            }
            guard let held = holder, !held.exempt else {
                if waiting { startHold(at: at, duration: humanQuietPeriod, cause: .humanInput); return true }
                currentEpoch += 1
                if droppedIdle { pump() }
                return false
            }
            if pointerMove, at - held.granted <= moveGrace { return false }
            startHold(at: at, duration: humanQuietPeriod, cause: .humanInput)
            return true
        }
    }

    public func humanStop() {
        lock.withLock {
            settleHold()
            if quietSince == nil { startHold(at: now(), duration: quietPeriod, cause: .explicitStop) }
            else {
                quietSince = now()
                activeQuietPeriod = max(activeQuietPeriod, quietPeriod)
                if holdCause != .systemBlock { holdCause = .explicitStop }
            }
        }
    }

    public func clearHumanHold(submittedAt: ContinuousClock.Instant? = nil) {
        lock.withLock {
            settleHold()
            guard let since = quietSince, holdCause == .humanInput, blocks.isEmpty else { return }
            let commandAt = submittedAt ?? now()
            guard commandAt > since else { return }
            quietSince = nil
            holdCause = nil
            currentEpoch += 1
        }
    }

    public func setBlocked(_ block: HumanBlock, _ on: Bool) {
        lock.withLock {
            settleHold()
            let at = now()
            if on { blocks.insert(block) } else { blocks.remove(block) }
            if quietSince != nil {
                quietSince = at
                activeQuietPeriod = max(activeQuietPeriod, quietPeriod)
                holdCause = .systemBlock
            } else if on {
                startHold(at: at, duration: quietPeriod, cause: .systemBlock)
            }
        }
    }

    public func setWatching(_ working: Bool) {
        lock.withLock {
            if working {
                if watch == .failed { currentEpoch += 1 }
                watch = .working
            } else {
                watch = .failed
                if let held = holder, !held.exempt { holder = nil }
                for waiter in queue where !waiter.exempt { resolve(waiter, .refused(Self.unwatchedText)) }
                pump()
            }
        }
    }

    public func invalidate(_ ownerID: String) {
        lock.withLock {
            currentEpoch += 1
            if holder?.owner.id == ownerID { holder = nil }
            pump()
        }
    }

    public func postBlock(_ owner: ScreenWorkOwner, epoch: Int) -> ScreenPostBlock? {
        lock.withLock {
            settleHold()
            if endedChain(owner.id) { return .stopped }
            guard let held = holder, held.owner.id == owner.id else { return quietSince != nil ? .held : .stopped }
            if held.exempt { return nil }
            if quietSince != nil { return .held }
            if watch != .working { return .unwatched }
            return currentEpoch == epoch ? nil : .stopped
        }
    }

    public func register(_ owner: ScreenWorkOwner) { lock.withLock { learn(owner); dropEnded() } }

    public func isEnded(_ ownerID: String) -> Bool { lock.withLock { endedChain(ownerID) } }

    public func acquire(_ owner: ScreenWorkOwner, exempt: Bool = false) async -> ScreenLeaseResult {
        let waiter = Waiter(owner: owner, deadline: .now + waitLimit, exempt: exempt)
        let decided = lock.withLock { () -> ScreenLeaseResult? in
            learn(owner)
            dropEnded()
            settleHold()
            if endedChain(owner.id) { return .cancelled }
            if !exempt, let text = refusalText() { return .refused(text) }
            if holder?.owner.id == owner.id { return .granted(epoch: currentEpoch) }
            if queue.isEmpty, holder == nil || holderIdle(at: .now) {
                holder = Holder(owner: owner, touched: .now, granted: now(), exempt: exempt)
                return .granted(epoch: currentEpoch)
            }
            queue.append(waiter)
            pump()
            return nil
        }
        if let decided { return decided }
        let timer = Task { [weak self] in await self?.watch(waiter) }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    if let result = waiter.result { continuation.resume(returning: result) } else { waiter.continuation = continuation }
                }
            }
        } onCancel: {
            lock.withLock { resolve(waiter, .cancelled); pump() }
        }
    }

    public func isCurrent(_ owner: ScreenWorkOwner, epoch: Int) -> Bool { postBlock(owner, epoch: epoch) == nil }

    public func touch(_ owner: ScreenWorkOwner) {
        lock.withLock { if holder?.owner.id == owner.id { holder?.touched = .now } }
    }

    public func release(_ ownerID: String) {
        lock.withLock {
            guard holder?.owner.id == ownerID else { return }
            holder = nil
            pump()
        }
    }

    public func end(_ ownerID: String) {
        lock.withLock {
            ended.insert(ownerID)
            dropEnded()
        }
    }

    public func revokeAll() {
        lock.withLock {
            currentEpoch += 1
            ended.formUnion(known)
            holder = nil
            for waiter in queue { resolve(waiter, .cancelled) }
            queue.removeAll()
        }
    }

    private func refusalText() -> String? {
        if quietSince != nil { return Self.humanStopText }
        if watch != .working { return Self.unwatchedText }
        return nil
    }

    private func startHold(at instant: ContinuousClock.Instant, duration: Duration, cause: HoldCause) {
        currentEpoch += 1
        quietSince = instant
        activeQuietPeriod = duration
        holdCause = cause
        if let held = holder, !held.exempt { holder = nil }
        for waiter in queue where !waiter.exempt { resolve(waiter, .refused(Self.humanStopText)) }
        pump()
    }

    private func settleHold() {
        guard let since = quietSince, blocks.isEmpty, now() - since >= activeQuietPeriod else { return }
        quietSince = nil
        holdCause = nil
        currentEpoch += 1
    }

    private func learn(_ owner: ScreenWorkOwner) {
        known.insert(owner.id)
        if let parent = owner.parentID, parent != owner.id, parents[owner.id] == nil { parents[owner.id] = parent }
    }

    private func endedChain(_ ownerID: String) -> Bool {
        var id: String? = ownerID
        var seen = Set<String>()
        while let current = id, seen.insert(current).inserted {
            if ended.contains(current) { return true }
            id = parents[current]
        }
        return false
    }

    private func holderIdle(at now: ContinuousClock.Instant) -> Bool {
        guard let holder else { return false }
        return now - holder.touched >= idleRelease
    }

    private func dropEnded() {
        if let held = holder?.owner.id, endedChain(held) { holder = nil }
        for waiter in queue where endedChain(waiter.owner.id) { resolve(waiter, .cancelled) }
        pump()
    }

    private func pump() {
        queue.removeAll { $0.result != nil }
        guard holder == nil || holderIdle(at: .now) else { return }
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if endedChain(next.owner.id) { resolve(next, .cancelled); continue }
            holder = Holder(owner: next.owner, touched: .now, granted: now(), exempt: next.exempt)
            for waiter in queue + [next] where waiter.owner.id == next.owner.id { resolve(waiter, .granted(epoch: currentEpoch)) }
            return
        }
    }

    private func resolve(_ waiter: Waiter, _ result: ScreenLeaseResult) {
        guard waiter.result == nil else { return }
        waiter.result = result
        queue.removeAll { $0 === waiter }
        waiter.continuation?.resume(returning: result)
        waiter.continuation = nil
    }

    private func watch(_ waiter: Waiter) async {
        while !Task.isCancelled {
            let wake: ContinuousClock.Instant? = lock.withLock {
                guard waiter.result == nil else { return nil }
                let idleAt = holder.map { $0.touched + idleRelease }
                return min(waiter.deadline, idleAt ?? waiter.deadline)
            }
            guard let wake else { return }
            try? await Task.sleep(until: wake, clock: .continuous)
            guard !Task.isCancelled else { return }
            lock.withLock {
                pump()
                if waiter.result == nil, ContinuousClock.now >= waiter.deadline {
                    resolve(waiter, .busy(holderLabel: holder?.owner.label ?? "다른 작업"))
                }
            }
        }
    }
}
