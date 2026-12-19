import Foundation

public enum CodingAgent: String, Codable, CaseIterable, Identifiable, Sendable {
    case codex, claude

    public var id: String { rawValue }

    public var title: String { self == .claude ? "Claude Code" : "Codex" }
    public var shortName: String { self == .claude ? "Claude" : "Codex" }
    public var glyph: String { self == .claude ? "C" : "X" }

    public var configFolder: String { self == .claude ? ".claude" : ".codex" }
    public var transcriptFolder: String { configFolder + (self == .claude ? "/projects" : "/sessions") }
    public func transcriptRoot(home: URL) -> URL { home.appendingPathComponent(transcriptFolder, isDirectory: true) }

    public var taskKind: TaskKind { self == .claude ? .claude : .codex }
    public init?(_ kind: TaskKind) {
        switch kind {
        case .codex: self = .codex
        case .claude: self = .claude
        default: return nil
        }
    }
}

public extension TaskKind {
    var codingAgent: CodingAgent? { CodingAgent(self) }
    var isCodingAgent: Bool { codingAgent != nil || self == .acp }
    var agent: CodingAgent { codingAgent ?? .codex }
    var agentTitle: String { self == .acp ? "ACP 에이전트" : agent.title }
    var agentGlyph: String { self == .acp ? "A" : agent.glyph }
}
