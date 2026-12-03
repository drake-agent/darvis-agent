import Foundation

public final class PRCommentSendLog: @unchecked Sendable {
    public static let fileName = "pr-comments.json"
    public static let kept = 200

    public struct Entry: Codable, Equatable, Sendable {
        public enum State: String, Codable, Sendable { case sending, posted, unknown }
        public let id: UUID
        public let repo: String
        public let number: Int
        public let path: String
        public let line: Int
        public let side: PRLineNote.Side
        public let head: String
        public let digest: String
        public let createdAt: Date
        public var state: State
    }

    public let file: URL
    private let lock = NSLock()
    private var entries: [Entry]

    public init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        file = directory.appendingPathComponent(Self.fileName)
        var found: [Entry] = []
        switch StoreFileRead.read(file) {
        case .missing: break
        case .read(let data):
            if data.count <= 4_000_000, let decoded = try? JSONDecoder().decode([Entry].self, from: data) { found = decoded }
            else { Self.setAside(file) }
        case .unreadable: Self.setAside(file)
        }
        let interrupted = found.contains { $0.state == .sending }
        entries = found.map { entry in
            var entry = entry
            if entry.state == .sending { entry.state = .unknown }
            return entry
        }
        if interrupted { try? write(entries) }
    }

    private static func setAside(_ file: URL) {
        let aside = file.deletingLastPathComponent().appendingPathComponent("\(fileName).bad-\(Int(Date().timeIntervalSince1970))")
        try? FileManager.default.moveItem(at: file, to: aside)
    }

    public static func digest(_ words: String) -> String {
        Data(words.utf8).sha256Hex
    }

    public var all: [Entry] { lock.withLock { entries } }

    public func begin(_ line: PRLineNote.Line, head: String, words: String, now: Date = Date()) throws -> UUID? {
        try lock.withLock {
            let digest = Self.digest(words)
            let same = entries.contains { $0.repo == line.target.repo && $0.number == line.target.number && $0.path == line.path
                && $0.line == line.line && $0.side == line.side && $0.head == head && $0.digest == digest && $0.state != .posted }
            guard !same else { return nil }
            let entry = Entry(id: UUID(), repo: line.target.repo, number: line.target.number, path: line.path, line: line.line,
                              side: line.side, head: head, digest: digest, createdAt: now, state: .sending)
            let next = Array((entries + [entry]).suffix(Self.kept))
            try write(next)
            entries = next
            return entry.id
        }
    }

    public func finish(_ id: UUID, posted: Bool) {
        lock.withLock {
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            var next = entries
            next[index].state = posted ? .posted : .unknown
            if (try? write(next)) != nil { entries = next }
        }
    }

    private func write(_ list: [Entry]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try ProtectedFile.replace(file, with: try encoder.encode(list), protectionClass: ProtectedFile.untilFirstUnlock)
    }
}
