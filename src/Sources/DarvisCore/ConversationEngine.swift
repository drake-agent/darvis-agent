import Foundation

public enum ConversationEngine: String, CaseIterable, Identifiable, Sendable {
    case gpt, claude, local
    case chatGPTKey = "chatgpt-key"
    case grokKey = "grok-key"

    public var id: String { rawValue }

    public init(_ choice: ModelPreferences.Conversation) {
        switch choice {
        case .gpt: self = .gpt
        case .claude: self = .claude
        case .local: self = .local
        }
    }

    public var settingsChoice: ModelPreferences.Conversation? {
        switch self {
        case .gpt: .gpt
        case .claude: .claude
        case .local: .local
        case .chatGPTKey, .grokKey: nil
        }
    }

    public var agentProvider: AgentProvider? {
        switch self {
        case .chatGPTKey: .chatGPT
        case .grokKey: .grok
        case .gpt, .claude, .local: nil
        }
    }

    public var billsAPIKey: Bool { agentProvider != nil }

    public var billingLabel: String? { billsAPIKey ? "API 요금" : nil }

    public var title: String {
        switch self {
        case .gpt, .claude, .local: settingsChoice?.title ?? rawValue
        case .chatGPTKey: "ChatGPT"
        case .grokKey: "Grok"
        }
    }

    public var caption: String {
        switch self {
        case .gpt: "Codex 로그인"
        case .claude: "구독"
        case .local: ""
        case .chatGPTKey, .grokKey: "API 요금 · 연결한 키"
        }
    }

    public var answerModel: String {
        switch self {
        case .gpt, .claude, .local: rawValue
        case .chatGPTKey: "chatgpt"
        case .grokKey: "grok"
        }
    }

    public static func keyFailurePrefix(_ provider: AgentProvider) -> String { "\(provider.title) 키로 답하지 못했어요 · " }

    public static func keyFailureProvider(in error: String?) -> AgentProvider? {
        guard let error else { return nil }
        return [AgentProvider.chatGPT, .grok].first { error.hasPrefix(keyFailurePrefix($0)) }
    }

    public static func named(_ kind: TaskKind) -> ConversationEngine? {
        switch kind {
        case .claude: .claude
        case .codex: .gpt
        default: nil
        }
    }

    public var answersNamedTurn: Bool { self == .claude || self == .gpt }

    public static let namedTurnUnsupported = "연결한 Mac은 엔진 지정 미지원 · Mac Darvis 업데이트 필요"

    public static func pickerChoices(settings: [ModelPreferences.Conversation] = ModelPreferences.conversationChoices) -> [ConversationEngine] {
        settings.map(ConversationEngine.init) + [.chatGPTKey, .grokKey]
    }
}

public final class ConversationModelChoice: @unchecked Sendable {
    public static let pendingKey = "darvis.conversation.engine.pending"
    public static func key(_ chain: UUID) -> String { "darvis.conversation.engine.\(chain.uuidString)" }
    public static func pickedKey(_ chain: UUID) -> String { "darvis.conversation.engine.picked.\(chain.uuidString)" }
    public static let changed = Notification.Name("DarvisConversationEngineChanged")

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var pending: ConversationEngine? {
        defaults.string(forKey: Self.pendingKey).flatMap(ConversationEngine.init(rawValue:))
    }

    public func choosePending(_ engine: ConversationEngine) {
        lock.withLock { defaults.set(engine.rawValue, forKey: Self.pendingKey) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    public func choose(_ engine: ConversationEngine, for chain: UUID) {
        lock.withLock { defaults.set(engine.rawValue, forKey: Self.key(chain)); defaults.set(true, forKey: Self.pickedKey(chain)) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    public func picked(_ chain: UUID) -> Bool { defaults.bool(forKey: Self.pickedKey(chain)) }

    public func stored(_ chain: UUID) -> ConversationEngine? {
        defaults.string(forKey: Self.key(chain)).flatMap(ConversationEngine.init(rawValue:))
    }

    public var pendingForRequest: ConversationEngine? { pending }

    public func adoptPending(sent: ConversationEngine?, root: UUID, keepsSent: Bool = false) {
        lock.withLock {
            if keepsSent, let sent, pending == sent {
                defaults.set(sent.rawValue, forKey: Self.key(root)); defaults.set(true, forKey: Self.pickedKey(root))
            }
            if let current = pending, current != sent {
                defaults.set(current.rawValue, forKey: Self.key(root)); defaults.set(true, forKey: Self.pickedKey(root))
            }
            defaults.removeObject(forKey: Self.pendingKey)
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    public func resolution(chain: UUID, firstTurn: Bool, settings: ModelPreferences.Conversation,
                           requested: ConversationEngine?) -> (engine: ConversationEngine, perConversation: Bool) {
        if let bound = bind(chain: chain, firstTurn: firstTurn, requested: requested, settings: settings) { return (bound, true) }
        return (ConversationEngine(settings), false)
    }

    @discardableResult
    public func bind(chain: UUID, firstTurn: Bool, requested: ConversationEngine?, settings: ModelPreferences.Conversation) -> ConversationEngine? {
        let (bound, isNew): (ConversationEngine?, Bool) = lock.withLock {
            if let stored = stored(chain) { return (stored, false) }
            guard firstTurn else { return (nil, false) }
            let chosen = requested ?? ConversationEngine(settings)
            defaults.set(chosen.rawValue, forKey: Self.key(chain))
            if requested != nil { defaults.set(true, forKey: Self.pickedKey(chain)) }
            return (chosen, true)
        }
        if isNew { NotificationCenter.default.post(name: Self.changed, object: nil) }
        return bound
    }

    public static func sessionOrder(choice: ModelPreferences.Conversation, perConversation: Bool,
                                    settingsOrder: [ModelPreferences.Conversation], settingsStored: Bool)
        -> (order: [ModelPreferences.Conversation], explicit: Bool) {
        guard perConversation else { return (settingsOrder, settingsStored) }
        return ([choice] + settingsOrder.filter { $0 != choice }, true)
    }

    public func shown(chain: UUID?, settings: ModelPreferences.Conversation) -> ConversationEngine {
        guard let chain else { return pending ?? ConversationEngine(settings) }
        return stored(chain) ?? ConversationEngine(settings)
    }
}
