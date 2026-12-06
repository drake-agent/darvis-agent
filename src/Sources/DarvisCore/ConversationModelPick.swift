import Foundation

public enum ConversationModelPick {
    public struct Option: Sendable, Equatable, Identifiable {
        public let title: String
        public let id: String
        public init(title: String, id: String) { self.title = title; self.id = id }
    }

    public static let changed = Notification.Name("DarvisConversationModelPickChanged")

    public static func models(for engine: ConversationEngine) -> [Option] {
        switch engine {
        case .gpt: [.init(title: "6.2 sol", id: "gpt-6.2-sol"), .init(title: "6.2 astra", id: "gpt-6.2-astra")]
        case .claude: [.init(title: "Fable 5.1", id: "claude-fable-5-1"), .init(title: "Opus 5.5", id: "claude-opus-5-5"),
                       .init(title: "Sonnet 5.5", id: "claude-sonnet-5-5"), .init(title: "Haiku 5.5", id: "claude-haiku-5-5")]
        case .antigravity: [.init(title: "Neon", id: "gemini-4-neon"), .init(title: "Carbon", id: "gemini-4-carbon"),
                            .init(title: "Hydrogen", id: "gemini-4-hydrogen")]
        case .local, .chatGPTKey, .grokKey: []
        }
    }

    public static let efforts = DarvisSelfPreset.efforts

    public static func efforts(for engine: ConversationEngine) -> [String] {
        switch engine {
        case .gpt, .claude: efforts
        case .antigravity: ["low", "medium", "high", "xhigh"]
        case .local, .chatGPTKey, .grokKey: []
        }
    }

    public static func hasPicks(_ engine: ConversationEngine) -> Bool {
        engine == .gpt || engine == .claude || engine == .antigravity
    }

    public static func modelKey(_ engine: ConversationEngine) -> String { "darvis.conversation.model.\(engine.rawValue)" }
    public static func effortKey(_ engine: ConversationEngine) -> String { "darvis.conversation.effort.\(engine.rawValue)" }

    public static func model(for engine: ConversationEngine, defaults: UserDefaults = .standard) -> String? {
        guard let stored = defaults.string(forKey: modelKey(engine)) else { return nil }
        return models(for: engine).contains { $0.id == stored } ? stored : nil
    }

    public static func effort(for engine: ConversationEngine, defaults: UserDefaults = .standard) -> String? {
        guard hasPicks(engine), let stored = defaults.string(forKey: effortKey(engine)) else { return nil }
        return efforts(for: engine).contains(stored) ? stored : nil
    }

    public static func setModel(_ id: String?, for engine: ConversationEngine, defaults: UserDefaults = .standard) {
        guard hasPicks(engine) else { return }
        if let id, models(for: engine).contains(where: { $0.id == id }) { defaults.set(id, forKey: modelKey(engine)) }
        else { defaults.removeObject(forKey: modelKey(engine)) }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    public static func setEffort(_ effort: String?, for engine: ConversationEngine, defaults: UserDefaults = .standard) {
        guard hasPicks(engine) else { return }
        if let effort, efforts(for: engine).contains(effort) { defaults.set(effort, forKey: effortKey(engine)) }
        else { defaults.removeObject(forKey: effortKey(engine)) }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    public static func deeper(_ a: String, _ b: String) -> String {
        let rank = { (value: String) in efforts.firstIndex(of: value) ?? -1 }
        return rank(b) > rank(a) ? b : a
    }

    public static func effortTitle(_ effort: String?) -> String {
        switch effort {
        case "low": "낮게"
        case "medium": "보통"
        case "high": "높게"
        case "xhigh": "아주 높게"
        case "max": "최대"
        default: "자동"
        }
    }

    public static func modelTitle(_ id: String?, engine: ConversationEngine) -> String {
        models(for: engine).first { $0.id == id }?.title ?? "기본"
    }

    public static func chipTitle(_ engine: ConversationEngine, defaults: UserDefaults = .standard) -> String {
        guard hasPicks(engine) else { return engine.title }
        let name = model(for: engine, defaults: defaults).map { "\(engine.title) \(modelTitle($0, engine: engine))" } ?? engine.title
        return "\(name) · \(effortTitle(effort(for: engine, defaults: defaults)))"
    }

    public static func model(for engine: ConversationEngine, turn: ConversationTurnPick?, defaults: UserDefaults = .standard) -> String? {
        guard let turn else { return model(for: engine, defaults: defaults) }
        return turn.models[engine.rawValue]
    }

    public static func effort(for engine: ConversationEngine, turn: ConversationTurnPick?, defaults: UserDefaults = .standard) -> String? {
        guard let turn else { return effort(for: engine, defaults: defaults) }
        return turn.efforts[engine.rawValue]
    }

    public static func turnPick(engine: ConversationEngine?, enginePickedAt: Date? = nil, defaults: UserDefaults = .standard) -> ConversationTurnPick {
        var models: [String: String] = [:], efforts: [String: String] = [:]
        for choice in [ConversationEngine.gpt, .claude, .antigravity] {
            models[choice.rawValue] = model(for: choice, defaults: defaults)
            efforts[choice.rawValue] = effort(for: choice, defaults: defaults)
        }
        return ConversationTurnPick(engine: engine?.rawValue, models: models, efforts: efforts, enginePickedAt: enginePickedAt)
    }
}

public struct ConversationTurnPick: Codable, Sendable, Equatable {
    public var engine: String?
    public var models: [String: String]
    public var efforts: [String: String]
    public var enginePickedAt: Date?

    public init(engine: String? = nil, models: [String: String] = [:], efforts: [String: String] = [:], enginePickedAt: Date? = nil) {
        self.engine = engine; self.models = models; self.efforts = efforts; self.enginePickedAt = enginePickedAt
    }

    public var pickedEngine: ConversationEngine? {
        engine.flatMap(ConversationEngine.init(rawValue:)).flatMap { [.gpt, .claude, .antigravity, .local].contains($0) ? $0 : nil }
    }

    public var isValid: Bool {
        guard engine == nil || pickedEngine != nil else { return false }
        for (key, id) in models {
            guard let choice = ConversationEngine(rawValue: key), ConversationModelPick.models(for: choice).contains(where: { $0.id == id })
            else { return false }
        }
        for (key, effort) in efforts {
            guard let choice = ConversationEngine(rawValue: key), ConversationModelPick.hasPicks(choice),
                  ConversationModelPick.efforts(for: choice).contains(effort) else { return false }
        }
        return true
    }
}
