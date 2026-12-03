import Foundation
import Observation
import DarvisCore

public typealias WorkHistoryTool = CodingAgent

public struct WorkHistoryMessage: Sendable, Equatable {
    public let text: String
    public let date: Date
    public let tool: WorkHistoryTool
    public let project: String?
    public init(text: String, date: Date, tool: WorkHistoryTool, project: String?) {
        self.text = text; self.date = date; self.tool = tool; self.project = project
    }
}

public enum WorkHistoryDrop: String, Sendable, CaseIterable {
    case toolOutput, meta, summary, automated, oversized, paste, credential, personal, old, duplicate, overCap
}

public struct WorkHistoryProjectCount: Sendable, Equatable {
    public let name: String
    public let count: Int
    public init(name: String, count: Int) { self.name = name; self.count = count }
}

public struct WorkHistoryStats: Sendable, Equatable {
    public var projects: [WorkHistoryProjectCount] = []
    public var hours: [Int] = Array(repeating: 0, count: 24)
    public var sessions: [WorkHistoryTool: Int] = [:]
    public var messages: [WorkHistoryTool: Int] = [:]
    public init() {}
}

public struct WorkHistorySample: Sendable {
    public var messages: [WorkHistoryMessage]
    public var stats: WorkHistoryStats
    public var dropped: [WorkHistoryDrop: Int]
    public var candidates: Int
    public var characters: Int { messages.reduce(0) { $0 + $1.text.count } }
    public init(messages: [WorkHistoryMessage], stats: WorkHistoryStats, dropped: [WorkHistoryDrop: Int], candidates: Int) {
        self.messages = messages; self.stats = stats; self.dropped = dropped; self.candidates = candidates
    }
}
