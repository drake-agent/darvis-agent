import Foundation
import DarvisCore

public enum GuestConversation {
    public typealias Engine = @Sendable (@escaping @Sendable (String) async -> Void) async throws -> String

    public static let installHint = "대화하려면 ChatGPT 앱(로그인 후 Codex 사용) 또는 Claude Code 중 하나가 필요해요. ChatGPT 앱은 chatgpt.com/download, Claude Code는 claude.ai/download에서 설치한 뒤 로그인하고 Darvis를 다시 열어 주세요."
    public static let loginHint = "ChatGPT(Codex)나 Claude Code에 로그인돼 있지 않아요. 터미널에서 codex login 또는 claude 를 실행해 로그인한 뒤 다시 물어봐 주세요."

    public static func unavailableMessage(_ availability: AgentAvailability) -> String? {
        availability.codexInstalled || availability.claudeInstalled ? nil : installHint
    }

    public typealias SessionEngine = @Sendable (_ key: UUID, _ prompt: String, _ history: [ConversationMessage],
                                                _ catchUp: ConversationCatchUp.Block, _ accepted: @escaping @Sendable () -> Void,
                                                _ onDelta: @escaping @Sendable (String) async -> Void) async throws -> String

    public static func chainTurn(chain: UUID, turnID: UUID = ConversationTurn.id ?? UUID(), prompt: String, history: [ConversationMessage],
                                 preferred: [ModelPreferences.Conversation], explicitChoice: Bool,
                                 engines: [ModelPreferences.Conversation: SessionEngine], availability: AgentAvailability,
                                 onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        let ledger = ConversationChainLedger.shared
        let order = ledger.order(chain: chain, preferred: preferred, explicitChoice: explicitChoice)
        var wrapped: [ModelPreferences.Conversation: Engine] = [:]
        for (name, engine) in engines {
            wrapped[name] = { onDelta in
                try await ledger.run(engine, name, chain: chain, turnID: turnID, prompt: prompt, history: history, onDelta: onDelta)
            }
        }
        return try await respond(order: order, engines: wrapped, availability: availability, onDelta: onDelta)
    }

    public static func respond(order: [ModelPreferences.Conversation], engines: [ModelPreferences.Conversation: Engine],
                               availability: AgentAvailability,
                               onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        let runnable = order.filter { engines[$0] != nil }
        guard !runnable.isEmpty else { throw DarvisError.unsupported(installHint) }
        do {
            return try await chain(runnable, engines: engines, onDelta: onDelta)
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            if availability.codexLoggedIn == false, availability.claudeLoggedIn == false { throw DarvisError.unsupported(loginHint) }
            throw error
        }
    }

    private static func chain(_ order: [ModelPreferences.Conversation], engines: [ModelPreferences.Conversation: Engine],
                              onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        guard let first = order.first, let engine = engines[first] else { throw DarvisError.unsupported(installHint) }
        let rest = Array(order.dropFirst())
        guard !rest.isEmpty else { return try await engine(onDelta) }
        return try await ConversationFallback.primaryFirst(onDelta: onDelta, primary: engine) { onDelta in
            try await chain(rest, engines: engines, onDelta: onDelta)
        }
    }
}

public struct EstateServices: Sendable {
    public let proposer: EstateMemoryProposer?
    public let search: EstateMemorySearch?
    public let hotSet: EstateHotSetSync?
    public let work: OneMemorySearch?
    public let hasStudio: Bool

    public static func make(guest: Bool = DarvisProfile.isGuest, directory: URL, run: ChildProcess.Run? = nil,
                            machines: [Machine] = MachineRegistry.load()) -> EstateServices {
        guard !guest else { return EstateServices(proposer: nil, search: nil, hotSet: nil, work: nil, hasStudio: false) }
        let memory = MachineRegistry.machine(for: .memoryServer, in: machines)?.sshHost
        let studio = MachineRegistry.machine(for: .localModel, in: machines)?.sshHost
        return EstateServices(
            proposer: memory.map { EstateMemoryProposer(sshHost: $0, log: ProcessLog(directory: directory, name: "estate-memory-proposals"), run: run) },
            search: memory.map { EstateMemorySearch(sshHost: $0, log: ProcessLog(directory: directory, name: "estate-memory-recall"), run: run) },
            hotSet: memory.map { EstateHotSetSync(sshHost: $0, log: ProcessLog(directory: directory, name: "estate-memory-hot"), run: run) },
            work: studio.map { OneMemorySearch(sshHost: $0, log: ProcessLog(directory: directory, name: "one-memory-recall"), run: run) },
            hasStudio: studio != nil)
    }

    public func start(memory: ConversationMemory) { hotSet?.start(into: memory) }

    public func recall(_ query: String) async -> [EstateRecallHit] { await search?.search(query) ?? [] }

    public func workRecall(_ query: String) async -> [WorkRecallHit] { await work?.search(query) ?? [] }
}

public final class ConversationChainLedger: @unchecked Sendable {
    public static let shared = ConversationChainLedger()
    private struct Chain {
        var started: ModelPreferences.Conversation?
        var answeredBy: [UUID: ModelPreferences.Conversation] = [:]
        var seen: [ModelPreferences.Conversation: Set<UUID>] = [:]
        var answeredOutside: Set<UUID> = []
    }
    public struct Request: Sendable {
        public let catchUp: ConversationCatchUp.Block
        let seen: Set<UUID>
    }
    private let lock = NSLock()
    private var chains: [UUID: Chain] = [:]

    public init() {}

    public func order(chain: UUID, preferred: [ModelPreferences.Conversation], explicitChoice: Bool) -> [ModelPreferences.Conversation] {
        guard !explicitChoice, let started = lock.withLock({ chains[chain]?.started }), preferred.contains(started) else { return preferred }
        return [started] + preferred.filter { $0 != started }
    }

    static func turns(_ history: [ConversationMessage]) -> [(id: UUID, user: String, answer: String)] {
        stride(from: 0, to: history.count - 1, by: 2).compactMap { index in
            history[index].role == .user && history[index + 1].role == .assistant
                ? (history[index + 1].id, history[index].text, history[index + 1].text) : nil
        }
    }

    public func begin(chain: UUID, engine: ModelPreferences.Conversation, history: [ConversationMessage]) -> Request {
        let turns = Self.turns(history)
        return lock.withLock {
            let entry = chains[chain] ?? Chain()
            guard let seen = entry.seen[engine] else {
                return Request(catchUp: .empty, seen: Set(turns.map(\.id)))
            }
            let missed = turns.filter { (entry.answeredBy[$0.id] != nil || entry.answeredOutside.contains($0.id)) && !seen.contains($0.id) }
            return Request(catchUp: ConversationCatchUp.capped(missed.map { ($0.user, $0.answer) }), seen: seen.union(missed.map(\.id)))
        }
    }

    public func accepted(chain: UUID, engine: ModelPreferences.Conversation, request: Request) {
        lock.withLock {
            var entry = chains[chain] ?? Chain()
            entry.seen[engine, default: []].formUnion(request.seen)
            chains[chain] = entry
        }
    }

    public func finished(chain: UUID, engine: ModelPreferences.Conversation, request: Request, turnID: UUID) {
        lock.withLock {
            var entry = chains[chain] ?? Chain()
            entry.seen[engine, default: []].formUnion(request.seen.union([turnID]))
            entry.answeredBy[turnID] = engine
            if entry.started == nil { entry.started = engine }
            chains[chain] = entry
        }
    }

    public func answeredWithoutSession(chain: UUID, engine: ModelPreferences.Conversation, turnID: UUID) {
        lock.withLock {
            var entry = chains[chain] ?? Chain()
            entry.answeredBy[turnID] = engine
            if entry.started == nil { entry.started = engine }
            chains[chain] = entry
        }
    }

    public func answeredOutsideSessions(chain: UUID, turnID: UUID) {
        lock.withLock {
            var entry = chains[chain] ?? Chain()
            entry.answeredOutside.insert(turnID)
            chains[chain] = entry
        }
    }

    public func engine(answered turnID: UUID) -> ModelPreferences.Conversation? {
        lock.withLock { chains.values.lazy.compactMap { $0.answeredBy[turnID] }.first }
    }

    public func run(_ engine: GuestConversation.SessionEngine, _ name: ModelPreferences.Conversation, chain: UUID, turnID: UUID,
                    prompt: String, history: [ConversationMessage], onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        let request = begin(chain: chain, engine: name, history: history)
        let answer = try await engine(chain, prompt, history, request.catchUp, { [self] in accepted(chain: chain, engine: name, request: request) }, onDelta)
        finished(chain: chain, engine: name, request: request, turnID: turnID)
        return answer
    }
}
