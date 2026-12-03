import Foundation
import DarvisCore

public final class GuestEngineSlots: @unchecked Sendable {
    public static let shared = GuestEngineSlots()
    private let lock = NSLock()
    private var makeCodex: ((URL) -> CodexConversationServer)?
    private var makeClaude: ((URL) -> ClaudeConversation)?
    private var codexServer: CodexConversationServer?
    private var claudeConversation: ClaudeConversation?

    public init() {}

    public func configure(makeCodex: @escaping (URL) -> CodexConversationServer, makeClaude: @escaping (URL) -> ClaudeConversation) {
        lock.withLock { self.makeCodex = makeCodex; self.makeClaude = makeClaude }
    }

    @discardableResult
    public func adopt(codex: URL?, claude: URL?) -> (codex: Bool, claude: Bool) {
        lock.withLock {
            if codexServer == nil, let codex, let makeCodex { codexServer = makeCodex(codex) }
            if claudeConversation == nil, let claude, let makeClaude { claudeConversation = makeClaude(claude) }
            return (codexServer != nil, claudeConversation != nil)
        }
    }

    public var codex: CodexConversationServer? { lock.withLock { codexServer } }
    public var claude: ClaudeConversation? { lock.withLock { claudeConversation } }

    @discardableResult
    public func relocate(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         path: [String] = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init),
                         isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> (codex: URL?, claude: URL?) {
        let codex = AgentExecutables.locate(.codex, home: home, searchPath: path, isExecutable: isExecutable)
        let claude = AgentExecutables.locate(.claude, home: home, searchPath: path, isExecutable: isExecutable)
        adopt(codex: codex, claude: claude)
        AgentAvailability.update { $0.codexInstalled = codex != nil; $0.claudeInstalled = claude != nil }
        return (codex, claude)
    }
}
