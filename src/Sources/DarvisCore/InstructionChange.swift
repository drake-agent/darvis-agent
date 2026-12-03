import Foundation

public struct InstructionChange: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case created, modified, deleted }
    public enum Note: String, Codable, Sendable {
        case tooLarge
        case notText
    }
    public struct Line: Codable, Sendable, Equatable {
        public enum Mark: String, Codable, Sendable { case context, added, removed, gap }
        public var mark: Mark
        public var text: String
        public init(_ mark: Mark, _ text: String) { self.mark = mark; self.text = text }
    }

    public var path: String
    public var kind: Kind
    public var note: Note?
    public var added: Int
    public var removed: Int
    public var lines: [Line]?
    public var hiddenLines: Int?
    public var overlapped: Bool?
    public var id: String { path }

    public static let maxLines = 200

    public init(path: String, kind: Kind, note: Note? = nil, added: Int = 0, removed: Int = 0, lines: [Line]? = nil, hiddenLines: Int? = nil,
                overlapped: Bool? = nil) {
        self.path = path; self.kind = kind; self.note = note; self.added = added; self.removed = removed
        self.lines = lines; self.hiddenLines = hiddenLines; self.overlapped = overlapped
    }
}
