import Foundation
import DarvisCore

public final class AgentPermissionDesk: @unchecked Sendable {
    public static let shared = AgentPermissionDesk()
    public static let maxPermissions = 6
    public static let maxDecisions = 20
    public static let maxOpen = maxPermissions + maxDecisions
    public static let defaultHandOutLife: TimeInterval = 30
    private let handOutLife: TimeInterval

    private struct Open {
        var ask: AgentInbox.Ask
        let signal = DispatchSemaphore(value: 0)
        var decision: AgentInbox.Decision?
        var answeredAt: Date?
        var alive: @Sendable () -> Bool = { true }
        var handedOut: UUID?
        var handOutEnds: Deadline?
    }

    package struct DecisionDelivery: Equatable, Sendable {
        let id: String
        let token: UUID
        package var wire: String { token.uuidString }
    }

    private let notifyLock = NSLock()

    private let lock = NSLock()
    private var open: [String: Open] = [:]
    private var listeners: [UUID: @Sendable ([AgentInbox.Ask]) -> Void] = [:]
    private var decisionFile: URL?
    private var saveFailure: String?

    public init(handOutLife: TimeInterval = AgentPermissionDesk.defaultHandOutLife) { self.handOutLife = handOutLife }

    private func free(_ entry: Open) -> Bool {
        guard entry.handedOut != nil, let ends = entry.handOutEnds else { return true }
        return ends.expired
    }

    private func handOut(_ id: String) -> DecisionDelivery {
        let token = UUID()
        open[id]?.handedOut = token
        open[id]?.handOutEnds = Deadline(seconds: handOutLife)
        return DecisionDelivery(id: id, token: token)
    }

    public var asks: [AgentInbox.Ask] { lock.withLock { shown() } }

    private func shown() -> [AgentInbox.Ask] {
        Self.ordered(open.values.filter { $0.decision == nil || !$0.ask.isDecision }.map(\.ask))
    }

    static func ordered(_ asks: [AgentInbox.Ask]) -> [AgentInbox.Ask] {
        asks.sorted { ($0.isDecision ? 1 : 0, $0.createdAt) < ($1.isDecision ? 1 : 0, $1.createdAt) }
    }

    package func hasOpenAsk(agent: AgentInbox.Agent, sessionID: String) -> Bool {
        lock.withLock { open.values.contains { $0.ask.agent == agent && $0.ask.sessionID == sessionID } }
    }

    public func persist(to url: URL) {
        let saved = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([Kept].self, from: $0) } ?? []
        lock.withLock {
            decisionFile = url
            for kept in saved where kept.ask.isDecision && open[kept.ask.id] == nil {
                var entry = Open(ask: kept.ask)
                entry.decision = kept.decision
                entry.answeredAt = kept.answeredAt
                entry.alive = { false }
                open[kept.ask.id] = entry
            }
        }
        changed()
    }

    struct Kept: Codable {
        var ask: AgentInbox.Ask
        var decision: AgentInbox.Decision?
        var answeredAt: Date?
    }

    private static func same(_ ask: AgentInbox.Ask, _ request: AgentInbox.AskRequest) -> Bool {
        ask.isDecision && ask.agent == request.agent && ask.cwd == request.cwd && ask.tool == request.tool
            && ask.title == request.title && ask.detail == request.detail
    }

    package enum DecisionOpen: Equatable {
        case answered(AgentInbox.Decision, DecisionDelivery), waiting(AgentInbox.Ask)

        package var answer: AgentInbox.Decision? {
            if case .answered(let decision, _) = self { return decision }
            return nil
        }
    }

    @discardableResult
    package func withdrawDecision(_ request: AgentInbox.AskRequest) -> Bool {
        let removed = lock.withLock { () -> Bool in
            let ids = open.filter { $0.value.ask.isDecision && $0.value.ask.agent == request.agent
                                    && $0.value.ask.cwd == request.cwd && $0.value.ask.tool == request.tool }.map(\.key)
            for id in ids {
                open[id]?.signal.signal()
                open.removeValue(forKey: id)
            }
            return !ids.isEmpty
        }
        if removed { changed() }
        return removed
    }

    package func openDecision(_ request: AgentInbox.AskRequest, now: Date) -> DecisionOpen? {
        let result = lock.withLock { () -> DecisionOpen? in
            if let entry = open.values.first(where: { Self.same($0.ask, request) }) {
                if let decision = entry.decision, free(entry) {
                    return .answered(decision, handOut(entry.ask.id))
                }
                return .waiting(entry.ask)
            }
            guard open.values.filter({ $0.ask.isDecision && $0.decision == nil }).count < Self.maxDecisions else { return nil }
            let ask = AgentInbox.Ask(id: UUID().uuidString, request: request, createdAt: now, expiresAt: .distantFuture)
            var entry = Open(ask: ask)
            entry.alive = { false }
            open[ask.id] = entry
            return .waiting(ask)
        }
        changed()
        return result
    }

    @discardableResult
    public func listen(_ body: @escaping @Sendable ([AgentInbox.Ask]) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { listeners[id] = body }
        return id
    }

    public func stopListening(_ id: UUID) { _ = lock.withLock { listeners.removeValue(forKey: id) } }

    package func openAsk(_ request: AgentInbox.AskRequest, now: Date, wait: TimeInterval) -> AgentInbox.Ask? {
        let ask = AgentInbox.Ask(id: UUID().uuidString, request: request, createdAt: now, expiresAt: now.addingTimeInterval(wait))
        let added = lock.withLock { () -> Bool in
            guard open.values.count(where: { !$0.ask.isDecision }) < Self.maxPermissions else { return false }
            open[ask.id] = Open(ask: ask)
            return true
        }
        guard added else { return nil }
        changed()
        return ask
    }

    package func waitForDecision(_ id: String, deadline: Date, alive: @escaping @Sendable () -> Bool) -> AgentInbox.Decision? {
        guard let taken = waitForAnswer(id, deadline: deadline, alive: alive) else { return nil }
        if let delivery = taken.1 { confirmDelivery(delivery) }
        return taken.0
    }

    package func waitForAnswer(_ id: String, deadline: Date,
                               alive: @escaping @Sendable () -> Bool) -> (AgentInbox.Decision, DecisionDelivery?)? {
        guard let signal = lock.withLock({ () -> DispatchSemaphore? in
            open[id]?.alive = alive
            return open[id]?.signal
        }) else { return nil }
        while Date() < deadline {
            let left = deadline.timeIntervalSinceNow
            let woke = signal.wait(timeout: .now() + max(0, min(0.25, left))) == .success
            if lock.withLock({ () -> Bool in
                guard let entry = open[id] else { return true }
                return free(entry) && (woke || (entry.decision != nil && entry.handedOut != nil))
            }) { break }
            if !alive() { break }
        }
        let taken = lock.withLock { () -> (AgentInbox.Decision, DecisionDelivery?)? in
            guard let entry = open[id] else { return nil }
            if entry.ask.isDecision {
                guard let decision = entry.decision, free(entry), alive() else {
                    open[id]?.alive = { false }
                    return nil
                }
                return (decision, handOut(id))
            }
            return open.removeValue(forKey: id)?.decision.map { ($0, nil) }
        }
        changed()
        guard let taken else { return nil }
        guard alive() else {
            if let delivery = taken.1 { releaseDelivery(delivery) }
            return nil
        }
        return taken
    }

    package func acknowledge(_ wire: String) -> Bool {
        guard let token = UUID(uuidString: wire),
              let id = lock.withLock({ open.first { $0.value.handedOut == token }?.key }) else { return false }
        return confirmDelivery(DecisionDelivery(id: id, token: token))
    }

    @discardableResult
    package func confirmDelivery(_ delivery: DecisionDelivery) -> Bool {
        let removed = lock.withLock { () -> Open? in
            guard open[delivery.id]?.handedOut == delivery.token else { return nil }
            return open.removeValue(forKey: delivery.id)
        }
        guard var removed else { return false }
        let failed = changed() != nil
        if failed {
            removed.handedOut = nil
            removed.handOutEnds = nil
            lock.withLock { if open[delivery.id] == nil { open[delivery.id] = removed } }
        }
        removed.signal.signal()
        return !failed
    }

    package func releaseDelivery(_ delivery: DecisionDelivery) {
        let signal = lock.withLock { () -> DispatchSemaphore? in
            guard open[delivery.id]?.handedOut == delivery.token else { return nil }
            open[delivery.id]?.handedOut = nil
            open[delivery.id]?.handOutEnds = nil
            return open[delivery.id]?.signal
        }
        signal?.signal()
    }

    @discardableResult
    public func decide(_ id: String, digest: String, decision: AgentInbox.Decision, now: Date = Date(),
                       fromPhone: Bool = false) -> Bool {
        let signal = lock.withLock { () -> DispatchSemaphore? in
            guard var entry = open[id], entry.decision == nil, entry.ask.digest == digest,
                  !(fromPhone && entry.ask.macOnly == true),
                  now < entry.ask.expiresAt, entry.ask.isDecision || entry.alive() else { return nil }
            entry.decision = decision
            entry.answeredAt = now
            open[id] = entry
            return entry.signal
        }
        guard let signal else { return false }
        if changed() != nil, lock.withLock({ open[id]?.ask.isDecision == true }) {
            lock.withLock {
                open[id]?.decision = nil
                open[id]?.answeredAt = nil
            }
            changed()
            return false
        }
        signal.signal()
        return true
    }

    @discardableResult
    private func changed() -> String? {
        notifyLock.withLock {
            let (asks, listeners, file, kept) = lock.withLock {
                (shown(), Array(self.listeners.values), decisionFile,
                 open.values.filter(\.ask.isDecision).sorted { $0.ask.createdAt < $1.ask.createdAt }
                    .map { Kept(ask: $0.ask, decision: $0.decision, answeredAt: $0.answeredAt) })
            }
            var failure: String?
            if let file {
                failure = Self.save(kept, to: file)
                lock.withLock { saveFailure = failure }
            }
            for listener in listeners { listener(asks) }
            return failure
        }
    }

    private static func save(_ kept: [Kept], to file: URL) -> String? {
        do {
            let data = try JSONEncoder().encode(kept)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return nil
        } catch {
            return "\(error)"
        }
    }

    public var lastSaveFailure: String? { lock.withLock { saveFailure } }

    public static func defaultDecisionFile(support: URL = DarvisProfile.supportDirectory) -> URL {
        support.appendingPathComponent("agent-decisions.json")
    }
}
