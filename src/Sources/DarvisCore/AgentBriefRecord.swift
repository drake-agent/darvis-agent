import Foundation

public struct AgentBriefRecord: Codable, Sendable, Equatable {
    public var text: String
    public var original: String
    public var writer: String?
    public init(text: String, original: String, writer: String?) { self.text = text; self.original = original; self.writer = writer }
}
