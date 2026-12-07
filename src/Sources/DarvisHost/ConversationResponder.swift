import Foundation
import DarvisCore

public struct ConversationResponder: Sendable {
    public struct Engines: Sendable {
        public var codex: (any SessionConversationEngine)?
        public var claude: (any SessionConversationEngine)?
        public var antigravity: (any SessionConversationEngine)?
        public var ds4: DS4Conversation
        public var darvisSelf: DarvisSelfCore?

        public init(codex: (any SessionConversationEngine)?, claude: (any SessionConversationEngine)?,
                    antigravity: (any SessionConversationEngine)?, ds4: DS4Conversation, darvisSelf: DarvisSelfCore?) {
            self.codex = codex; self.claude = claude; self.antigravity = antigravity; self.ds4 = ds4; self.darvisSelf = darvisSelf
        }
    }

    public let guest: Bool
    public let engines: Engines
    public let guestSlots: GuestEngineSlots
    public let engineChoices: ConversationModelChoice
    public let keyEngine: @Sendable (AgentProvider) -> APIKeyConversation
    public let records: @Sendable () async -> [TaskRecord]
    public let autoRoute: @Sendable () -> Bool
    public let selfEnabled: @Sendable () -> Bool

    public init(guest: Bool, engines: Engines, guestSlots: GuestEngineSlots = .shared,
                engineChoices: ConversationModelChoice, keyEngine: @escaping @Sendable (AgentProvider) -> APIKeyConversation,
                records: @escaping @Sendable () async -> [TaskRecord],
                autoRoute: @escaping @Sendable () -> Bool = { CortexConfig.autoRouteEnabled() },
                selfEnabled: @escaping @Sendable () -> Bool = { DarvisSelfCore.enabledSetting.value() }) {
        self.guest = guest
        self.engines = engines
        self.guestSlots = guestSlots
        self.engineChoices = engineChoices
        self.keyEngine = keyEngine
        self.records = records
        self.autoRoute = autoRoute
        self.selfEnabled = selfEnabled
    }

    public var responder: LocalConversation.Responder {
        { prompt, context, chain, progress in try await self.respond(prompt: prompt, context: context, chain: chain, progress: progress) }
    }

    public func respond(prompt: String, context: [ConversationMessage], chain: UUID,
                        progress: @escaping @Sendable (String) async -> Void) async throws -> String {
        let picks = EngineTurnPicks.current(prompt: prompt)
        let voice = ConversationTurn.spoken
        let preferences = ModelPreferences.current
        let (engine, perConversation) = MainConversationRoute.engine(choices: engineChoices, chain: chain, context: context,
                                                                     settings: preferences.conversation)
        let named = ConversationTurn.turnEngine != nil
        let result = try await MainConversationRoute.turn(engine: engine, prompt: prompt, history: context, chain: chain,
                                                          keyEngine: keyEngine) { choice in
            if guest {
                return try await guestTurn(choice: choice, prompt: prompt, context: context, chain: chain, picks: picks, voice: voice,
                                           perConversation: perConversation, named: named, preferences: preferences, progress: progress)
            }
            return try await alexTurn(choice: choice, prompt: prompt, context: context, chain: chain, picks: picks, voice: voice,
                                       perConversation: perConversation, named: named, progress: progress)
        }
        if engine.agentProvider != nil, let darvisSelf = engines.darvisSelf, selfEnabled(), let turnID = ConversationTurn.id {
            await darvisSelf.noteExternalTurn(turnID: turnID, engine: nil)
        }
        return result
    }

    private func guestTurn(choice: ModelPreferences.Conversation, prompt: String, context: [ConversationMessage], chain: UUID,
                           picks: EngineTurnPicks, voice: Bool, perConversation: Bool, named: Bool,
                           preferences: ModelPreferences, progress: @escaping @Sendable (String) async -> Void) async throws -> String {
        ConversationAnswer.requested(choice.rawValue)
        var sessions: [ModelPreferences.Conversation: GuestConversation.SessionEngine] = [:]
        if let codex = guestSlots.codex {
            sessions[.gpt] = codex.session(effort: picks.gpt.effort, voice: voice, answered: "gpt", model: picks.gpt.model)
        }
        if let claude = guestSlots.claude {
            sessions[.claude] = claude.session(effort: picks.claude.effort, voice: voice, answered: "claude", model: picks.claude.model)
        }
        let (order, explicit) = ConversationModelChoice.sessionOrder(
            choice: choice, perConversation: perConversation, settingsOrder: preferences.conversationOrder,
            settingsStored: UserDefaults.standard.string(forKey: ModelPreferences.conversationKey) != nil)
        if named {
            guard let only = sessions[choice] else { throw DarvisError.unsupported(AlexConversation.missing(choice)) }
            sessions = [choice: only]
        }
        return try await GuestConversation.chainTurn(chain: chain, prompt: prompt, history: context,
                                                     preferred: named ? [choice] : order, explicitChoice: named || explicit,
                                                     engines: sessions, availability: AgentAvailability.current, onDelta: progress)
    }

    private func alexTurn(choice: ModelPreferences.Conversation, prompt: String, context: [ConversationMessage], chain: UUID,
                           picks: EngineTurnPicks, voice: Bool, perConversation: Bool, named: Bool,
                           progress: @escaping @Sendable (String) async -> Void) async throws -> String {
        let darvisSelf = engines.darvisSelf, conversationServer = engines.codex, claudeConversation = engines.claude
        let antigravityConversation = engines.antigravity, ds4Conversation = engines.ds4
        let gpt = picks.gpt, claude = picks.claude, antigravity = picks.antigravity
        ConversationAnswer.requested(choice.rawValue)
        let selfActive = darvisSelf != nil && selfEnabled()
        var selfEngines: [DarvisSelfEngine: DarvisSelfCore.Engine] = [:]
        if let server = conversationServer {
            selfEngines[.gpt] = { preset, key, prompt, history, catchUp, accepted, onDelta in
                let text = try await server.turn(chain: key, prompt: prompt, history: history, effort: gpt.effort(or: preset.effort(base: gpt.effort)),
                                                 voice: voice, catchUp: catchUp, model: preset.model ?? gpt.model, onAccepted: accepted, onDelta: onDelta)
                ConversationAnswer.answered("gpt")
                return text
            }
        }
        if let claudeServer = claudeConversation {
            selfEngines[.claude] = { preset, key, prompt, history, catchUp, accepted, onDelta in
                let text = try await claudeServer.turn(chain: key, prompt: prompt, history: history, effort: claude.effort(or: preset.effort(base: claude.effort)),
                                                       voice: voice, catchUp: catchUp, model: preset.model ?? claude.model, onAccepted: accepted, onDelta: onDelta)
                ConversationAnswer.answered("claude")
                return text
            }
        }
        let fixedSelfEngines = selfEngines
        let selfTokens: DarvisSelfCore.Tokens = { engine, key in
            engine == .gpt ? await conversationServer?.contextTokens(chain: key)
                : await claudeConversation?.contextTokens(chain: key)
        }
        let records = self.records
        let localHistory: @Sendable () async -> [ConversationMessage] = {
            guard selfActive else { return context }
            let since = await darvisSelf?.contextResetAt()
            return DS4Conversation.historyWithRecent(context, records: await records(), since: since)
        }
        let manuallyPicked = named || (perConversation && engineChoices.picked(chain))
        if autoRoute(), !manuallyPicked, choice != .local, choice != .antigravity {
            let turnID = ConversationTurn.id ?? UUID()
            let screenTurn = DarvisSelfCore.isScreenTurn(prompt)
            let connectors = CortexSwarmOrchestrator.Connectors(
                local: { onDelta in
                    ConversationAnswer.answered("local")
                    let history = await localHistory()
                    let escalated = LocalEscalationFlag()
                    let reply = try await ds4Conversation.turn(prompt: prompt, history: history, onDelta: onDelta) { p, h, d in
                        await escalated.mark()
                        let isScreen = DarvisSelfCore.isScreenTurn(p) || DS4Conversation.escalatedForScreen
                        if let darvisSelf, selfActive {
                            return try await darvisSelf.turn(
                                prompt: p, turnID: turnID, screen: isScreen,
                                preferred: DarvisSelfPreset(engine: .gpt, model: isScreen ? (gpt.model ?? DarvisSelfCore.screenPreset.model) : gpt.model),
                                engines: fixedSelfEngines, tokens: selfTokens, onDelta: d
                            )
                        }
                        if let server = conversationServer {
                            ConversationAnswer.answered("gpt")
                            let model = gpt.model ?? (isScreen ? DarvisSelfCore.screenPreset.model : nil)
                            return try await server.turn(chain: chain, prompt: p, history: h, effort: gpt.effort, voice: voice, model: model, onDelta: d)
                        }
                        throw DarvisError.unsupported(AlexConversation.studioFailed)
                    }
                    if await !escalated.value, let darvisSelf, selfActive {
                        await darvisSelf.noteExternalTurn(turnID: turnID, engine: .local)
                    }
                    return reply
                },
                claude: claudeConversation.map { claudeServer in
                    { @Sendable modelID, effort, onDelta in
                        let chosenEffort = claude.effort(or: effort)
                        if let darvisSelf, selfActive {
                            return try await darvisSelf.turn(
                                prompt: prompt, turnID: turnID, screen: screenTurn,
                                preferred: DarvisSelfPreset(engine: .claude, model: modelID, effort: chosenEffort),
                                engines: fixedSelfEngines, tokens: selfTokens, onDelta: onDelta
                            )
                        }
                        ConversationAnswer.answered("claude")
                        return try await claudeServer.turn(chain: chain, prompt: prompt, history: context, effort: chosenEffort, voice: voice, model: modelID, onDelta: onDelta)
                    }
                },
                codex: conversationServer.map { server in
                    { @Sendable modelID, effort, onDelta in
                        let chosenEffort = gpt.effort(or: effort)
                        if let darvisSelf, selfActive {
                            return try await darvisSelf.turn(
                                prompt: prompt, turnID: turnID, screen: screenTurn,
                                preferred: DarvisSelfPreset(engine: .gpt, model: modelID, effort: chosenEffort),
                                engines: fixedSelfEngines, tokens: selfTokens, onDelta: onDelta
                            )
                        }
                        ConversationAnswer.answered("gpt")
                        return try await server.turn(chain: chain, prompt: prompt, history: context, effort: chosenEffort, voice: voice, model: modelID, onDelta: onDelta)
                    }
                },
                antigravity: antigravityConversation.map { agy in
                    { @Sendable modelID, effort, onDelta in
                        let chosenEffort = antigravity.effort(or: effort)
                        ConversationAnswer.answered("antigravity")
                        let reply = try await agy.turn(
                            chain: chain, prompt: prompt, history: context,
                            effort: chosenEffort, voice: voice, model: modelID ?? antigravity.model, onDelta: onDelta)
                        if let darvisSelf, selfActive {
                            await darvisSelf.noteExternalTurn(turnID: turnID, engine: .antigravity)
                        }
                        return reply
                    }
                }
            )
            let orchestrator = CortexSwarmOrchestrator(connectors: connectors)
            if let answer = try await orchestrator.turn(
                prompt: prompt,
                hasImages: !ConversationTurn.attachments.isEmpty,
                voice: voice,
                onDelta: progress
            ) {
                return answer
            }
        }
        if let darvisSelf, choice != .local, choice != .antigravity, selfActive {
            let picked: DarvisSelfEngine? = !named && perConversation && engineChoices.picked(chain) ? DarvisSelfEngine(choice) : nil
            return try await darvisSelf.turn(prompt: prompt, turnID: ConversationTurn.id ?? UUID(),
                                             named: named ? DarvisSelfEngine(choice) : nil,
                                             screen: DarvisSelfCore.isScreenTurn(prompt),
                                             preferred: picked.map { DarvisSelfPreset(engine: $0, model: $0 == .gpt ? gpt.model : claude.model) },
                                             engines: fixedSelfEngines,
                                             tokens: selfTokens, onDelta: progress)
        }
        if choice != .claude && choice != .antigravity, !named { ConversationAnswer.answered("local") }
        let gptSession = conversationServer.map { server in
            server.session(effort: gpt.effort, voice: voice, answered: "gpt") { prompt in
                let isScreen = DarvisSelfCore.isScreenTurn(prompt) || DS4Conversation.escalatedForScreen
                return gpt.model ?? (isScreen ? DarvisSelfCore.screenPreset.model : nil)
            }
        }
        let claudeSession = claudeConversation.map { $0.session(effort: claude.effort, voice: voice, answered: "claude", model: claude.model) }
        let antigravitySession = antigravityConversation.map {
            $0.session(effort: antigravity.effort, voice: voice, answered: "antigravity", model: antigravity.model)
        }
        let directHistory = choice == .local ? await localHistory() : context
        let directReply = try await AlexConversation.turn(chain: chain, prompt: prompt, history: directHistory, choice: choice,
                                                           gpt: gptSession, claude: claudeSession, antigravity: antigravitySession,
                                                           ds4: ds4Conversation, named: named, onDelta: progress)
        if let darvisSelf, selfActive, let turnID = ConversationTurn.id {
            let answeredModel = ConversationAnswer.current?.source?.model
            let externalEngine: ModelPreferences.Conversation? = switch answeredModel {
            case "local": .local
            case "antigravity": .antigravity
            default: nil
            }
            await darvisSelf.noteExternalTurn(turnID: turnID, engine: externalEngine)
        }
        return directReply
    }
}

private actor LocalEscalationFlag {
    private(set) var value = false
    func mark() { value = true }
}
