import Foundation
import DarvisCore

public struct EngineWriters: Sendable {
    public enum Engine: Sendable, Equatable { case claude, luna }

    public enum Order: Sendable {
        case chosenOnly
        case chosenOnlyOrBothForGuest
        case lunaFirstClaudeWhenChosenOrGuest
        case bothClaudeFirstWhenChosenOrGuest
    }

    public let claude: AgentBrief.Writer?
    public let luna: AgentBrief.Writer?
    let guest: Bool
    let settings: @Sendable () -> ModelPreferences.Conversation

    public init(claude: AgentBrief.Writer?, luna: AgentBrief.Writer?, guest: Bool,
                settings: @escaping @Sendable () -> ModelPreferences.Conversation = { ModelPreferences.current.conversation }) {
        self.claude = claude
        self.luna = luna
        self.guest = guest
        self.settings = settings
    }

    public init(claudeExecutable: URL?, codexExecutable: URL?, directory: URL, name: String, guest: Bool,
                timeout: TimeInterval = 20, lunaEffort: String = "low", claudeEnvironment: [String: String]? = nil,
                lunaEnvironment: [String: String]? = nil, lunaExtraConfig: [String] = []) {
        self.init(claude: claudeExecutable.map {
                      AgentBrief.claudeWriter(executable: $0, directory: directory.appendingPathComponent(name, isDirectory: true),
                                              log: ProcessLog(directory: directory, name: name), timeout: timeout, environment: claudeEnvironment)
                  },
                  luna: codexExecutable.map {
                      AgentBrief.lunaWriter(executable: $0, logDirectory: directory, effort: lunaEffort,
                                            environment: lunaEnvironment, extraConfig: lunaExtraConfig)
                  },
                  guest: guest)
    }

    public static func engines(_ order: Order, chosen: ModelPreferences.Conversation, guest: Bool,
                               claude: Bool, luna: Bool) -> [Engine] {
        var list: [Engine]
        switch order {
        case .chosenOnly:
            list = chosen == .claude && claude ? [.claude] : [.luna]
        case .chosenOnlyOrBothForGuest:
            if !guest { return engines(.chosenOnly, chosen: chosen, guest: guest, claude: claude, luna: luna) }
            list = chosen == .gpt ? [.luna, .claude] : [.claude, .luna]
        case .lunaFirstClaudeWhenChosenOrGuest:
            list = chosen == .claude ? [.claude, .luna] : guest ? [.luna, .claude] : [.luna]
        case .bothClaudeFirstWhenChosenOrGuest:
            list = chosen == .claude || guest ? [.claude, .luna] : [.luna, .claude]
        }
        return list.filter { $0 == .claude ? claude : luna }
    }

    public func answer(_ order: Order, requested: ModelPreferences.Conversation? = nil, none: Error,
                       _ system: String, _ input: String, _ images: [PointingAttachment] = []) async throws -> String {
        let chosen = requested ?? settings()
        let writers = Self.engines(order, chosen: chosen, guest: guest, claude: claude != nil, luna: luna != nil)
            .compactMap { $0 == .claude ? claude : luna }
        return try await Self.firstAnswer(writers.map { writer in { try await writer(system, input, images) } }, none: none)
    }

    public static func firstAnswer(_ writers: [@Sendable () async throws -> String], none: Error) async throws -> String {
        var lastError: Error = none
        for writer in writers {
            do { return try await writer() } catch { if error is CancellationError { throw error }; lastError = error }
        }
        throw lastError
    }

    public var claudeText: OneShotWriter? { claude.map { writer in { system, input in try await writer(system, input, []) } } }
    public var lunaText: OneShotWriter? { luna.map { writer in { system, input in try await writer(system, input, []) } } }
}
