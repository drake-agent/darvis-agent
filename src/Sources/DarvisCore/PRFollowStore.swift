import Foundation

public struct PRFollowSnapshot: Codable, Equatable, Sendable {
    public var explicit: [String: [TaskPRFollow.Target]] = [:]
    public var removed: [String: [TaskPRFollow.Target]] = [:]
    public var baselines: [String: PRFollowBaseline] = [:]
    public var records: [AgentPRReturnRecord] = []
    public init(explicit: [String: [TaskPRFollow.Target]] = [:], removed: [String: [TaskPRFollow.Target]] = [:],
                baselines: [String: PRFollowBaseline] = [:], records: [AgentPRReturnRecord] = []) {
        self.explicit = explicit; self.removed = removed; self.baselines = baselines; self.records = records
    }
}

public struct PRFollowBaseline: Codable, Equatable, Sendable {
    public var number: Int
    public var keys: Set<String>
    public var seen: Set<String>
    public var deferred: Set<String>
    public var at: Date
    public init(number: Int, keys: Set<String>, seen: Set<String>, deferred: Set<String> = [], at: Date) {
        self.number = number; self.keys = keys; self.seen = seen; self.deferred = deferred; self.at = at
    }
}

public final class PRFollowStore {
    public static let fileName = "pr-follow.json"
    public static let dormantLimit: TimeInterval = 7 * 24 * 60 * 60
    public static let maxBaselines = 200
    public static let maxBytes = 16_000_000

    public let file: URL
    private var lastWritten: Data?
    public private(set) var loaded: PRFollowSnapshot?

    public init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        file = directory.appendingPathComponent(Self.fileName)
        switch StoreFileRead.read(file) {
        case .missing: loaded = nil
        case .read(let data):
            if data.count <= Self.maxBytes, let snapshot = try? JSONDecoder().decode(PRFollowSnapshot.self, from: data) {
                loaded = snapshot
                lastWritten = data
            } else { setAside() }
        case .unreadable: setAside()
        }
    }

    private func setAside() {
        let aside = file.deletingLastPathComponent().appendingPathComponent("\(Self.fileName).bad-\(Int(Date().timeIntervalSince1970))")
        try? FileManager.default.moveItem(at: file, to: aside)
        loaded = nil
    }

    public func save(_ snapshot: PRFollowSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(snapshot)
        guard data != lastWritten else { return }
        guard data.count <= Self.maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try ProtectedFile.replace(file, with: data, protectionClass: ProtectedFile.untilFirstUnlock)
        lastWritten = data
    }
}

extension AgentPRReturnRecord {
    public var awaitsConfirmation: Bool { state == .sent && steerID != nil && sendConfirmed != true }

    public var forStore: AgentPRReturnRecord {
        var copy = self
        if state.isOpen || awaitsConfirmation {
            copy.events = events.map { event in
                guard case .comment(let author, let body, let key) = event else { return event }
                return .comment(author: author, body: String(TerminalText.oneLine(body).prefix(AgentPRReturn.commentLimit)), key: key)
            }
        } else {
            copy.events = events.map { event in if case .comment = event { event.withoutText } else { event } }
            copy.text = ""
        }
        return copy
    }
}
