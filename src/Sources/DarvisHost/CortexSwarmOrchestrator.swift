import Foundation
import DarvisCore

public struct CortexSwarmOrchestrator: Sendable {
    public typealias ModelRunner = @Sendable (
        _ model: String?,
        _ effort: String,
        _ onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> String

    public typealias LocalRunner = @Sendable (
        _ onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> String

    public struct Connectors: Sendable {
        public var local: LocalRunner
        public var claude: ModelRunner?
        public var codex: ModelRunner?
        public var antigravity: ModelRunner?

        public init(local: @escaping LocalRunner,
                    claude: ModelRunner? = nil,
                    codex: ModelRunner? = nil,
                    antigravity: ModelRunner? = nil) {
            self.local = local
            self.claude = claude
            self.codex = codex
            self.antigravity = antigravity
        }
    }

    private let router: CortexRouterClient
    private let connectors: Connectors

    public init(router: CortexRouterClient = .shared, connectors: Connectors) {
        self.router = router
        self.connectors = connectors
    }

    public func turn(prompt: String, hasImages: Bool, voice: Bool,
                     onRoute: (@Sendable (AutoModelRoute) -> Void)? = nil,
                     onDelta: @escaping @Sendable (String) async -> Void) async throws -> String? {
        if !hasImages, AutoModelRouter.looksLikeAmbientQuery(prompt),
           let ambient = await router.queryAmbient(prompt: prompt), !ambient.summary.isEmpty {
            onRoute?(AutoModelRoute(tier: .local, model: .local, effort: "low",
                                    reason: "선행 브리핑(\(ambient.topic))", source: "ambient", latencyMs: 0))
            await onDelta(ambient.summary)
            return ambient.summary
        }

        guard let route = await router.route(prompt: prompt, hasImages: hasImages) else {
            return nil
        }
        onRoute?(route)

        if route.tier == .local || route.model == .local {
            return try await connectors.local(onDelta)
        }

        let opener = voice ? AutoModelRouter.terminateSentence(route.reflexSay) : ""
        if !opener.isEmpty {
            await onDelta(opener + "\n")
        }
        let prefix = opener.isEmpty ? "" : opener + "\n\n"

        if route.tier == .council {
            let workers = route.frontierWorkers
            if workers.count >= 2 {
                let collected = await runCouncil(workers: Array(workers.prefix(2)), effort: route.effort)
                if collected.count >= 2,
                   let merged = await router.synthesize(prompt: prompt, answers: collected, voice: voice),
                   !merged.isEmpty {
                    let final = prefix + merged
                    await onDelta(final)
                    return final
                }
                if let first = collected.first {
                    let final = prefix + first.text
                    await onDelta(final)
                    return final
                }
            }
        }

        let answer = try await runWithFallback(primary: route.model, effort: route.effort) { delta in
            await onDelta(prefix + delta)
        }
        let final = prefix + answer
        if !opener.isEmpty { await onDelta(final) }
        return final
    }

    private func runCouncil(workers: [CortexWorker], effort: String) async -> [(worker: CortexWorker, text: String)] {
        await withTaskGroup(of: (CortexWorker, String)?.self) { group in
            for worker in workers {
                group.addTask {
                    guard let text = try? await runSingle(worker: worker, effort: effort, onDelta: { _ in }),
                          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        return nil
                    }
                    return (worker, text)
                }
            }
            var results: [(worker: CortexWorker, text: String)] = []
            for await item in group {
                if let item { results.append(item) }
            }
            return workers.compactMap { w in results.first { $0.worker == w } }
        }
    }

    private func runWithFallback(primary: CortexWorker, effort: String,
                                 onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        let order = fallbackChain(for: primary)
        var lastError: Error?
        for worker in order {
            let spoke = DeltaFlag()
            do {
                return try await runSingle(worker: worker, effort: effort) { delta in
                    await spoke.mark()
                    await onDelta(delta)
                }
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                if await spoke.hasSpoken { throw error }
                lastError = error
            }
        }
        if let lastError { throw lastError }
        return try await connectors.local(onDelta)
    }

    public func fallbackChain(for primary: CortexWorker) -> [CortexWorker] {
        switch primary {
        case .neon: [.neon, .opus, .sol, .local]
        case .opus: [.opus, .astra, .local]
        case .fable: [.fable, .opus, .sol, .local]
        case .sol: [.sol, .opus, .local]
        case .astra: [.astra, .opus, .local]
        case .local: [.local]
        }
    }

    private func runSingle(worker: CortexWorker, effort: String,
                           onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        switch worker.connector {
        case .local:
            return try await connectors.local(onDelta)
        case .claude:
            guard let runner = connectors.claude else { throw DarvisError.unsupported("Claude 커넥터 없음") }
            return try await runner(worker.conversationModelID, effort, onDelta)
        case .codex:
            guard let runner = connectors.codex else { throw DarvisError.unsupported("Codex 커넥터 없음") }
            return try await runner(worker.conversationModelID, effort, onDelta)
        case .antigravity:
            guard let runner = connectors.antigravity else { throw DarvisError.unsupported("Antigravity(agy) 커넥터 없음") }
            return try await runner(worker.conversationModelID, effort, onDelta)
        }
    }

    public static func antigravityTurn(executable: URL, prompt: String, history: [ConversationMessage],
                                       model: String? = "gemini-4-neon", project: URL,
                                       logDirectory: URL = DarvisProfile.supportDirectory,
                                       onDelta: @escaping @Sendable (String) async -> Void) async throws -> String {
        let contextLines = history.suffix(6).map { "[\($0.role.rawValue)] \($0.text)" }.joined(separator: "\n")
        let fullPrompt: String
        if contextLines.isEmpty {
            fullPrompt = ACPWorker.readOnlyNotice + "\n\n" + prompt
        } else {
            fullPrompt = ACPWorker.readOnlyNotice + "\n\n최근 대화:\n" + contextLines + "\n\n현재 질문:\n" + prompt
        }
        let env = SealedEnvironment.acp(overrides: [:])
        let settled = FinishGate()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let session = ACPSession(
                    executable: executable,
                    arguments: ["acp"],
                    environment: env,
                    project: project,
                    prompt: fullPrompt,
                    worker: "Antigravity",
                    model: model,
                    readOnly: true,
                    timeout: .seconds(180),
                    logDirectory: logDirectory
                ) { event in
                    switch event {
                    case .text(let text):
                        await onDelta(text)
                    case .completed(let final):
                        if await settled.claim() { continuation.resume(returning: final) }
                    case .failed(let message):
                        if await settled.claim() { continuation.resume(throwing: DarvisError.unsupported(message)) }
                    case .cancelled:
                        if await settled.claim() { continuation.resume(throwing: CancellationError()) }
                    default:
                        break
                    }
                }
                Task {
                    await settled.retain(session)
                    await session.start()
                }
            }
        } onCancel: {
            Task { await settled.cancel() }
        }
    }
}

private actor DeltaFlag {
    private(set) var hasSpoken = false
    func mark() { hasSpoken = true }
}

private actor FinishGate {
    private var done = false
    private var cancelled = false
    private var session: ACPSession?

    func retain(_ session: ACPSession) {
        guard !done && !cancelled else {
            Task { await session.cancel() }
            return
        }
        self.session = session
    }

    func claim() -> Bool {
        guard !done else { return false }
        done = true
        session = nil
        return true
    }

    func cancel() async {
        cancelled = true
        let active = session
        session = nil
        await active?.cancel()
    }
}
