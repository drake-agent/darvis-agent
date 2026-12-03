import Foundation

public enum LivePageKind: Hashable, Sendable, Codable {
    case dasksBoard
    case dasksWaiting
    case dasksCard(String)
    case note

    public var raw: String {
        switch self {
        case .dasksBoard: "dasksBoard"
        case .dasksWaiting: "dasksWaiting"
        case .dasksCard(let id): "dasksCard:" + id
        case .note: "note"
        }
    }

    public init?(raw: String) {
        switch raw {
        case "dasksBoard": self = .dasksBoard
        case "dasksWaiting": self = .dasksWaiting
        case "note": self = .note
        default:
            guard raw.hasPrefix("dasksCard:") else { return nil }
            self = .dasksCard(String(raw.dropFirst("dasksCard:".count)))
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let kind = LivePageKind(raw: raw) else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "page kind")) }
        self = kind
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }

    public var cardID: String? { if case .dasksCard(let id) = self { id } else { nil } }
    public var isDasks: Bool { self != .note }
    public var word: String { raw.split(separator: ":").first.map(String.init) ?? raw }
}

public struct LiveCheckItem: Codable, Equatable, Sendable, Hashable {
    public var text: String
    public var checked: Bool
    public init(text: String, checked: Bool = false) { self.text = text; self.checked = checked }
}

public enum LiveBlockContent: Codable, Equatable, Sendable {
    case markdown(String)
    case table(header: [String], rows: [[String]])
    case checklist([LiveCheckItem])
    case status(label: String, value: String)

    func mapText(_ change: (String) -> String) -> LiveBlockContent {
        switch self {
        case .markdown(let text): .markdown(change(text))
        case .table(let header, let rows): .table(header: header.map(change), rows: rows.map { $0.map(change) })
        case .checklist(let items): .checklist(items.map { LiveCheckItem(text: change($0.text), checked: $0.checked) })
        case .status(let label, let value): .status(label: change(label), value: change(value))
        }
    }
}

public struct LiveBlock: Codable, Equatable, Sendable, Identifiable {
    public var key: String
    public var content: LiveBlockContent
    public var edited: Bool
    public var added: Bool
    public var orphan: Bool
    public var personal: Bool
    public var id: String { key }

    public init(key: String, content: LiveBlockContent, edited: Bool = false, added: Bool = false, orphan: Bool = false, personal: Bool = false) {
        self.key = key; self.content = content; self.edited = edited; self.added = added; self.orphan = orphan; self.personal = personal
    }
}

public struct LivePageSaved: Codable, Equatable, Sendable {
    public var doc: String
    public var record: String
    public var hash: String
    public var at: Date
    public init(doc: String, record: String, hash: String, at: Date) { self.doc = doc; self.record = record; self.hash = hash; self.at = at }
}

public struct LivePage: Codable, Equatable, Sendable, Identifiable {
    public static let maxPages = 50
    public static let maxPageBytes = 65_536
    public static let maxMarkdownCharacters = 16_000
    public static let backgroundMinutes = 15...1440
    public static let orphanMark = "원본 없음"

    public var id: String
    public var title: String
    public var kind: LivePageKind
    public var blocks: [LiveBlock]
    public var backgroundMinutes: Int?
    public var created: Date
    public var updated: Date
    public var refreshedAt: Date?
    public var refreshError: String?
    public var refreshErrorAt: Date?
    public var saved: LivePageSaved?
    public var saveNote: String?
    public var titlePersonal: Bool

    public init(id: String = LivePage.newID(), title: String, kind: LivePageKind, blocks: [LiveBlock] = [], backgroundMinutes: Int? = nil,
                created: Date, updated: Date, refreshedAt: Date? = nil, refreshError: String? = nil, refreshErrorAt: Date? = nil,
                saved: LivePageSaved? = nil, saveNote: String? = nil, titlePersonal: Bool = false) {
        self.id = id; self.title = title; self.kind = kind; self.blocks = blocks; self.backgroundMinutes = backgroundMinutes
        self.created = created; self.updated = updated; self.refreshedAt = refreshedAt; self.refreshError = refreshError
        self.refreshErrorAt = refreshErrorAt; self.saved = saved; self.saveNote = saveNote; self.titlePersonal = titlePersonal
    }

    public static func newID() -> String { UUID().uuidString.lowercased() }

    public static func validID(_ id: String) -> Bool { id.range(of: #"^[a-z0-9][a-z0-9-]{0,52}$"#, options: .regularExpression) != nil }

    public static func isDarvisCard(_ id: String) -> Bool {
        id.range(of: #"^darvis\.[A-Za-z0-9][A-Za-z0-9._-]{0,120}$"#, options: .regularExpression) != nil
    }

    public static func merge(old: [LiveBlock], fresh: [LiveBlock]) -> [LiveBlock] {
        let keptByKey = Dictionary(old.filter(\.edited).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var result = fresh.map { block -> LiveBlock in
            guard var kept = keptByKey[block.key] else { return block }
            kept.orphan = false
            return kept
        }
        let freshKeys = Set(fresh.map(\.key))
        for (index, block) in old.enumerated() where block.edited && !freshKeys.contains(block.key) {
            var kept = block
            kept.orphan = !block.added
            let previous = old[..<index].reversed().first { earlier in result.contains { $0.key == earlier.key } }
            let at = previous.flatMap { p in result.firstIndex { $0.key == p.key } }.map { $0 + 1 } ?? 0
            result.insert(kept, at: at)
        }
        return result
    }

    public var markdown: String {
        (["# " + title] + blocks.map(Self.markdown(of:))).joined(separator: "\n\n")
    }

    public static func markdown(of block: LiveBlock) -> String {
        let text: String
        switch block.content {
        case .markdown(let body): text = body
        case .table(let header, let rows):
            func row(_ cells: [String]) -> String { "| " + cells.map { $0.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }.joined(separator: " | ") + " |" }
            text = ([row(header), row(header.map { _ in "---" })] + rows.map(row)).joined(separator: "\n")
        case .checklist(let items): text = items.map { "- [\($0.checked ? "x" : " ")] \($0.text)" }.joined(separator: "\n")
        case .status(let label, let value): text = "**\(label)**: \(value)"
        }
        return block.orphan ? text + "\n_(\(orphanMark))_" : text
    }

    public func scrubbed(_ scrub: (String) -> String) -> LivePage {
        var copy = self
        copy.title = scrub(title)
        copy.blocks = blocks.map { var block = $0; block.content = $0.content.mapText(scrub); return block }
        return copy
    }

    struct Snapshot: Codable, Equatable {
        var id: String
        var title: String
        var kind: LivePageKind
        var blocks: [LiveBlock]
        var backgroundMinutes: Int?
        var created: Date
        var updated: Date
    }

    public var snapshotJSON: Data {
        let snapshot = Snapshot(id: id, title: title, kind: kind, blocks: blocks, backgroundMinutes: backgroundMinutes, created: created, updated: updated)
        return (try? Self.encoder.encode(snapshot)) ?? Data()
    }

    public static func fromSnapshot(_ data: Data) -> LivePage? {
        guard let s = try? JSONDecoder().decode(Snapshot.self, from: data) else { return nil }
        return LivePage(id: s.id, title: s.title, kind: s.kind, blocks: s.blocks, backgroundMinutes: s.backgroundMinutes, created: s.created, updated: s.updated)
    }

    public static func hash(_ data: Data) -> String { data.sha256Hex }

    public var storedSize: Int { (try? Self.encoder.encode(self).count) ?? Int.max }

    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    public mutating func edit(key: String, content: LiveBlockContent) -> Bool {
        guard let index = blocks.firstIndex(where: { $0.key == key }) else { return false }
        blocks[index].content = content
        blocks[index].edited = true
        return true
    }

    public mutating func add(_ content: LiveBlockContent) -> String {
        let key = "alex:" + UUID().uuidString.lowercased()
        blocks.append(LiveBlock(key: key, content: content, edited: true, added: true))
        return key
    }

    public var personalParts: [String] { (titlePersonal ? ["제목"] : []) + blocks.filter(\.personal).map(\.key) }
}

public struct LivePageSummary: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let kind: String
    public let updated: Date
    public let blocks: Int
    public init(id: String, title: String, kind: String, updated: Date, blocks: Int) {
        self.id = id; self.title = title; self.kind = kind; self.updated = updated; self.blocks = blocks
    }
    public init(_ page: LivePage) { self.init(id: page.id, title: page.title, kind: page.kind.raw, updated: page.updated, blocks: page.blocks.count) }
}

public protocol LivePageService: AnyObject, Sendable {
    func pages() -> [LivePage]
    func refresh(_ id: String) async throws -> LivePage
    func edit(_ id: String, key: String, content: LiveBlockContent) throws -> LivePage
    func add(_ id: String, content: LiveBlockContent) throws -> LivePage
    func setBackground(_ id: String, minutes: Int?) throws -> LivePage
    func delete(_ id: String) throws
    func save(_ id: String) async -> String
    func setOnScreen(_ id: String?)
}

public enum LivePages {
    public static let showRequest = Notification.Name("darvis.livePages.show")
    public static let changed = Notification.Name("darvis.livePages.changed")
}
