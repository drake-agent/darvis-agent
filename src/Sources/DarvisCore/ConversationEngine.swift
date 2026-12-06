import Foundation

public enum ConversationEngine: String, CaseIterable, Identifiable, Sendable {
    case gpt, claude, antigravity, local
    case chatGPTKey = "chatgpt-key"
    case grokKey = "grok-key"

    public var id: String { rawValue }

    public init(_ choice: ModelPreferences.Conversation) {
        switch choice {
        case .gpt: self = .gpt
        case .claude: self = .claude
        case .antigravity: self = .antigravity
        case .local: self = .local
        }
    }

    public var settingsChoice: ModelPreferences.Conversation? {
        switch self {
        case .gpt: .gpt
        case .claude: .claude
        case .antigravity: .antigravity
        case .local: .local
        case .chatGPTKey, .grokKey: nil
        }
    }

    public var agentProvider: AgentProvider? {
        switch self {
        case .chatGPTKey: .chatGPT
        case .grokKey: .grok
        case .gpt, .claude, .antigravity, .local: nil
        }
    }

    public var billsAPIKey: Bool { agentProvider != nil }

    public var billingLabel: String? { billsAPIKey ? "API 요금" : nil }

    public var title: String {
        switch self {
        case .gpt, .claude, .antigravity, .local: settingsChoice?.title ?? rawValue
        case .chatGPTKey: "ChatGPT"
        case .grokKey: "Grok"
        }
    }

    public var caption: String {
        switch self {
        case .gpt: "Codex 로그인"
        case .claude: "구독"
        case .antigravity: "agy 로그인"
        case .local: ""
        case .chatGPTKey, .grokKey: "API 요금 · 연결한 키"
        }
    }

    public var answerModel: String {
        switch self {
        case .gpt, .claude, .antigravity, .local: rawValue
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
    public static func supersededPhoneKey(_ chain: UUID) -> String { "darvis.conversation.engine.supersededPhone.\(chain.uuidString)" }
    public static func pickedAtKey(_ chain: UUID) -> String { "darvis.conversation.engine.pickedAt.\(chain.uuidString)" }
    public static let pendingPickedAtKey = "darvis.conversation.engine.pendingPickedAt"
    public static let changed = Notification.Name("DarvisConversationEngineChanged")

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var pending: ConversationEngine? {
        defaults.string(forKey: Self.pendingKey).flatMap(ConversationEngine.init(rawValue:))
    }

    public func choosePending(_ engine: ConversationEngine) {
        lock.withLock {
            defaults.set(engine.rawValue, forKey: Self.pendingKey)
            defaults.set(Date().timeIntervalSince1970, forKey: Self.pendingPickedAtKey)
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    public func choose(_ engine: ConversationEngine, for chain: UUID, at date: Date = Date()) {
        lock.withLock {
            defaults.set(engine.rawValue, forKey: Self.key(chain))
            defaults.set(true, forKey: Self.pickedKey(chain))
            defaults.set(date.timeIntervalSince1970, forKey: Self.pickedAtKey(chain))
            defaults.removeObject(forKey: Self.supersededPhoneKey(chain))
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    public func followSettingsChange(_ engine: ConversationEngine, activeChain: UUID?, at date: Date = Date()) {
        lock.withLock {
            if let chain = activeChain {
                if let prior = stored(chain), prior != engine {
                    let existing = (defaults.string(forKey: Self.supersededPhoneKey(chain)) ?? "")
                        .split(separator: ",").map(String.init)
                    if !existing.contains(prior.rawValue) {
                        defaults.set((existing + [prior.rawValue]).joined(separator: ","), forKey: Self.supersededPhoneKey(chain))
                    }
                }
                defaults.set(engine.rawValue, forKey: Self.key(chain))
                defaults.set(true, forKey: Self.pickedKey(chain))
                defaults.set(date.timeIntervalSince1970, forKey: Self.pickedAtKey(chain))
            } else {
                defaults.removeObject(forKey: Self.pendingKey)
                defaults.removeObject(forKey: Self.pendingPickedAtKey)
            }
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    public func pickedAt(_ chain: UUID) -> Date? {
        let value = defaults.double(forKey: Self.pickedAtKey(chain))
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    public var pendingPickedAt: Date? {
        let value = defaults.double(forKey: Self.pendingPickedAtKey)
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    public func isSupersededPhonePick(_ engine: ConversationEngine, pickedAt phoneAt: Date? = nil, for chain: UUID) -> Bool {
        if let phoneAt, let hostAt = pickedAt(chain), phoneAt > hostAt { return false }
        guard let raw = defaults.string(forKey: Self.supersededPhoneKey(chain)), !raw.isEmpty else { return false }
        return raw.split(separator: ",").contains { String($0) == engine.rawValue }
    }

    public func picked(_ chain: UUID) -> Bool { defaults.bool(forKey: Self.pickedKey(chain)) }

    public func isManuallyPicked(chain: UUID?) -> Bool {
        if let chain { return picked(chain) }
        return pending != nil
    }

    public func clearPick(for chain: UUID?) {
        lock.withLock {
            if let chain {
                defaults.set(false, forKey: Self.pickedKey(chain))
                defaults.removeObject(forKey: Self.supersededPhoneKey(chain))
            } else {
                defaults.removeObject(forKey: Self.pendingKey)
            }
        }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    public func stored(_ chain: UUID) -> ConversationEngine? {
        defaults.string(forKey: Self.key(chain)).flatMap(ConversationEngine.init(rawValue:))
    }

    public var pendingForRequest: ConversationEngine? { pending }

    public func adoptPending(sent: ConversationEngine?, root: UUID, keepsSent: Bool = false) {
        lock.withLock {
            let pendingAt = defaults.double(forKey: Self.pendingPickedAtKey)
            if keepsSent, let sent, pending == sent {
                defaults.set(sent.rawValue, forKey: Self.key(root)); defaults.set(true, forKey: Self.pickedKey(root))
                if pendingAt > 0 { defaults.set(pendingAt, forKey: Self.pickedAtKey(root)) }
            }
            if let current = pending, current != sent {
                defaults.set(current.rawValue, forKey: Self.key(root)); defaults.set(true, forKey: Self.pickedKey(root))
                if pendingAt > 0 { defaults.set(pendingAt, forKey: Self.pickedAtKey(root)) }
            }
            defaults.removeObject(forKey: Self.pendingKey)
            defaults.removeObject(forKey: Self.pendingPickedAtKey)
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
