import Foundation

public struct AgentSession: Identifiable, Codable, Sendable, Equatable {
    public var id: String { "\(kind.rawValue):\(threadID)" }
    public let kind: TaskKind
    public let threadID: String
    public let title: String
    public let directory: String
    public let updatedAt: Date
    public var unavailableReason: String?

    public init(kind: TaskKind, threadID: String, title: String, directory: String, updatedAt: Date,
                unavailableReason: String? = nil) {
        self.kind = kind; self.threadID = threadID; self.title = title
        self.directory = directory; self.updatedAt = updatedAt; self.unavailableReason = unavailableReason
    }
}
