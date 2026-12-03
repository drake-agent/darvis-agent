import Foundation

public struct ApprovalDiff: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case added, removed, hunk, context }
    public struct Line: Sendable, Equatable {
        public var kind: Kind
        public var text: String
    }
    public let lines: [Line]
    public let added: Int
    public let removed: Int

    public init(_ diff: String, operation: String) {
        var raw = diff.components(separatedBy: "\n")
        if raw.last == "" { raw.removeLast() }
        let unified = !["add", "delete"].contains(operation) && raw.contains { $0.hasPrefix("@@") }
        var inHunk = false
        lines = raw.map { text in
            if !unified {
                if text == CodexFileChange.truncationMark { return Line(kind: .context, text: text) }
                switch operation {
                case "add": return Line(kind: .added, text: text)
                case "delete": return Line(kind: .removed, text: text)
                default: return Line(kind: .context, text: text)
                }
            }
            if text.hasPrefix("@@") { inHunk = true; return Line(kind: .hunk, text: text) }
            guard inHunk else { return Line(kind: .context, text: text) }
            if text.hasPrefix("+") { return Line(kind: .added, text: text) }
            if text.hasPrefix("-") { return Line(kind: .removed, text: text) }
            return Line(kind: .context, text: text)
        }
        added = lines.count { $0.kind == .added }
        removed = lines.count { $0.kind == .removed }
    }
}
