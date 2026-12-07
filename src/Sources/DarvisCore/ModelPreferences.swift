import Foundation

public struct ModelPreferences: Sendable {
    public enum Conversation: String, CaseIterable, Identifiable, Sendable {
        case gpt, claude, antigravity, local
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .gpt: "GPT"
            case .claude: "Claude"
            case .antigravity: "Antigravity"
            case .local: "로컬 모델"
            }
        }
    }

    public typealias Coding = CodingAgent

    public enum Speech: String, CaseIterable, Identifiable, Sendable {
        case remote = "studio", mac, xai
        public var id: String { rawValue }
        public func title(defaults: UserDefaults) -> String {
            switch self {
            case .remote: CortexConfig.isEnabled(defaults) ? "Cortex (Qwen3-ASR)" : "\(MachineRegistry.name(for: .localModel, defaults)) Whisper"
            case .mac: "이 Mac"
            case .xai: "xAI (Grok)"
            }
        }
        public var title: String { title(defaults: .standard) }
    }

    public static let conversationKey = "darvis.model.conversation"
    public static let codingKey = "darvis.model.coding"
    public static let speechKey = "darvis.model.speech"
    public static let conversationSetting = Setting(conversationKey, default: Conversation.gpt.rawValue)
    public static let codingSetting = Setting(codingKey, default: Coding.codex.rawValue)
    public static let speechSetting = Setting(speechKey, default: Speech.remote.rawValue)
    public static func hearsOneLanguage(guest: Bool, speech: String?, defaults: UserDefaults = .standard) -> Bool {
        guard guest else { return speech == Speech.mac.rawValue }
        return MachineRegistry.machine(for: .localModel, defaults) == nil || (speech ?? Speech.mac.rawValue) == Speech.mac.rawValue
    }
    public static let deepReasoning = Setting("darvis.conversation.deepReasoning", default: false)

    public let conversation: Conversation
    public let coding: Coding
    public let speech: Speech

    public let conversationOrder: [Conversation]

    public init(defaults: UserDefaults = .standard, availability: AgentAvailability = .current, guest: Bool = DarvisProfile.isGuest) {
        let storedConversation = defaults.string(forKey: Self.conversationSetting.key).flatMap(Conversation.init(rawValue:))
        let storedCoding = defaults.string(forKey: Self.codingSetting.key).flatMap(Coding.init(rawValue:))
        guard guest else {
            conversation = Conversation(rawValue: Self.conversationSetting.value(in: defaults)) ?? .gpt
            coding = Coding(rawValue: Self.codingSetting.value(in: defaults)) ?? .codex
            let chosen = Speech(rawValue: Self.speechSetting.value(in: defaults)) ?? .remote
            speech = chosen == .remote && MachineRegistry.machine(for: .localModel, defaults) == nil ? .mac : chosen
            conversationOrder = [conversation]
            return
        }
        let auto: Conversation = availability.codexReady ? .gpt : availability.claudeReady ? .claude
            : availability.claudeInstalled && !availability.codexInstalled ? .claude : .gpt
        let installed: (Conversation) -> Bool = { $0 == .gpt ? availability.codexInstalled : $0 == .claude ? availability.claudeInstalled : false }
        let primary = storedConversation.flatMap { $0 != .local && installed($0) ? $0 : nil } ?? auto
        conversation = primary
        conversationOrder = [primary, primary == .gpt ? .claude : .gpt].filter(installed)
        let codingInstalled: (Coding) -> Bool = { $0 == .codex ? availability.codexInstalled : availability.claudeInstalled }
        let codingAuto: Coding = auto == .claude ? .claude : .codex
        coding = storedCoding.flatMap { codingInstalled($0) ? $0 : nil } ?? codingAuto
        let storedSpeech = defaults.string(forKey: Self.speechSetting.key).flatMap(Speech.init(rawValue:)) ?? .mac
        speech = MachineRegistry.machine(for: .localModel, defaults) == nil ? .mac : storedSpeech
    }

    public static var current: ModelPreferences { ModelPreferences() }

    public static var conversationChoices: [Conversation] { DarvisProfile.isGuest ? [.gpt, .claude] : Conversation.allCases }
    public static var speechChoices: [Speech] { DarvisProfile.hearsOnThisMacOnly ? [.mac] : Speech.allCases }
}
