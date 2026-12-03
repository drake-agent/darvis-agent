import Foundation

public struct CanvasBoard: Codable, Sendable, Equatable, Identifiable {
    public static let currentVersion = 1

    public struct Move: Codable, Sendable, Equatable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) { self.x = x; self.y = y }
    }

    public var version: Int
    public let id: UUID
    public var name: String
    public var folder: String
    public let createdAt: Date
    public var changedAt: Date
    public var taskIDs: [UUID]
    public var cardIDs: [String]
    public var moves: [String: Move]
    public var diagram: CanvasDiagram?
    public var pageIDs: [String]
    public var pictures: [UUID: String]
    public var draftList: [CanvasDraft]?
    public var pendingBatch: CanvasCardBatch?
    public var madeCards: [String: String]?
    public var briefRecord: CanvasBoardBrief?
    public var seenAt: Date?
    public var seenBoxes: [String]?

    public mutating func markSeen(_ now: Date) {
        seenAt = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.up))
        let boxes = diagram?.boxes.map(\.id) ?? []
        seenBoxes = boxes.isEmpty ? nil : boxes
    }

    public var brief: CanvasBoardBrief {
        get { briefRecord ?? CanvasBoardBrief() }
        set { briefRecord = newValue.isEmpty ? nil : newValue }
    }

    public var drafts: [CanvasDraft] {
        get { draftList ?? [] }
        set { draftList = newValue.isEmpty ? nil : newValue }
    }

    public init(id: UUID = UUID(), name: String, folder: String, createdAt: Date = Date(), changedAt: Date? = nil,
                taskIDs: [UUID] = [], cardIDs: [String] = [], moves: [String: Move] = [:], diagram: CanvasDiagram? = nil,
                pageIDs: [String] = [], pictures: [UUID: String] = [:]) {
        self.version = Self.currentVersion
        self.id = id; self.name = name; self.folder = folder; self.createdAt = createdAt; self.changedAt = changedAt ?? createdAt
        self.taskIDs = taskIDs; self.cardIDs = cardIDs; self.moves = moves; self.diagram = diagram
        self.pageIDs = pageIDs; self.pictures = pictures
    }

    public static let nameLimit = 40

    @discardableResult
    public mutating func land(_ tasks: [TaskRecord], openedAt: Date, until: Date? = nil) -> Bool {
        let new = tasks.filter { task in
            task.kind.isCodingAgent && task.createdAt >= openedAt && until.map { task.createdAt < $0 } != false
                && !taskIDs.contains(task.id) && fits(task)
        }.sorted { $0.createdAt < $1.createdAt }
        taskIDs += new.map(\.id)
        return !new.isEmpty
    }

    func fits(_ task: TaskRecord) -> Bool {
        guard !folder.isEmpty, let path = task.projectPath, !path.isEmpty else { return true }
        return Self.folder(path) == folder
    }

    public static func owner(at: Date, openings: [(board: UUID, at: Date)]) -> (board: UUID, from: Date, until: Date?)? {
        guard let index = openings.lastIndex(where: { $0.at <= at }) else { return nil }
        let until = openings.indices.contains(index + 1) ? openings[index + 1].at : nil
        return (openings[index].board, openings[index].at, until)
    }

    @discardableResult
    public mutating func land(pages: [LivePage], openedAt: Date) -> Bool {
        let new = pages.filter { $0.created >= openedAt && !pageIDs.contains($0.id) }.sorted { $0.created < $1.created }
        pageIDs += new.map(\.id)
        return !new.isEmpty
    }

    public static func folder(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmed).resolvingSymlinksInPath().standardizedFileURL.path
    }

    public static func tidyName(_ name: String) -> String {
        let flat = name.components(separatedBy: .controlCharacters).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(flat.prefix(nameLimit))
    }

    public static func folderTitle(_ folder: String) -> String {
        folder.isEmpty ? "폴더 없음" : URL(fileURLWithPath: folder).lastPathComponent
    }

    public static func defaultName(folder: String, existing: [CanvasBoard]) -> String {
        let base = folder.isEmpty ? "캔버스" : folderTitle(folder)
        let taken = Set(existing.filter { $0.folder == folder }.map { key($0.name) })
        var number = 1
        while taken.contains(key("\(base) \(number)")) { number += 1 }
        return tidyName("\(base) \(number)")
    }

    static func key(_ name: String) -> String {
        name.lowercased().filter { !$0.isWhitespace }
    }

    public enum Match: Equatable, Sendable {
        case one(CanvasBoard)
        case tie([CanvasBoard])
        case none
    }

    public static func match(_ said: String, in boards: [CanvasBoard]) -> Match {
        let wanted = key(said)
        guard !wanted.isEmpty else { return .none }
        func score(_ board: CanvasBoard) -> Int? {
            let name = key(board.name)
            if name == wanted { return 0 }
            if name.contains(wanted) || wanted.contains(name) { return 1 }
            let distance = editDistance(Array(name), Array(wanted))
            return distance <= max(1, max(name.count, wanted.count) / 3) ? 1 + distance : nil
        }
        let scored = boards.compactMap { board in score(board).map { (board, $0) } }
        guard let best = scored.map(\.1).min() else { return .none }
        let closest = scored.filter { $0.1 == best }.map(\.0)
        return closest.count == 1 ? .one(closest[0]) : .tie(closest.sorted { $0.changedAt > $1.changedAt })
    }

    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var row = [i + 1] + Array(repeating: 0, count: b.count)
            for (j, y) in b.enumerated() {
                row[j + 1] = min(previous[j + 1] + 1, row[j] + 1, previous[j] + (x == y ? 0 : 1))
            }
            previous = row
        }
        return previous[b.count]
    }
}

public struct CanvasBoardFlip: Equatable, Sendable {
    public var open: UUID?
    public var previous: UUID?
    public init(open: UUID? = nil, previous: UUID? = nil) { self.open = open; self.previous = previous }

    public mutating func show(_ id: UUID) {
        if let open, open != id { previous = open }
        open = id
    }

    public var back: UUID? { previous == open ? nil : previous }
}

public enum CanvasBoardCommand: Equatable, Sendable {
    case make(String?)
    case open(String)
    case previous

    public static func parse(_ text: String) -> CanvasBoardCommand? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?~ ")).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty, line.count <= 80 else { return nil }
        let verb = #"(?:\s*(?:으로|로))?(?:\s*(?:열어|열어\s*줘|열어\s*주세요|가자|가|돌아가|돌아가\s*줘|보여\s*줘|띄워\s*줘))?"#
        if line.range(of: #"^(?:그\s*)?(?:전|이전|아까)\s*캔버스"# + verb + "$", options: .regularExpression) != nil { return .previous }
        let makeVerb = #"\s*(?:만들어|열어|시작해|시작)(?:\s*(?:줘|주세요))?$"#
        if line.range(of: #"^새\s*캔버스"#, options: .regularExpression) != nil {
            let bare = line.replacingOccurrences(of: makeVerb, with: "", options: .regularExpression)
            guard let name = capture(#"^새\s*캔버스(?:\s+(.+))?$"#, bare) else { return nil }
            return .make(name.map(CanvasBoard.tidyName).flatMap { $0.isEmpty ? nil : $0 })
        }
        let open = #"^(.+?)\s*캔버스(?:\s*(?:으로|로))?\s*(?:열어|열어\s*줘|열어\s*주세요|가자|가|보여\s*줘|띄워\s*줘)$"#
        if let name = capture(open, line).flatMap({ $0 }) {
            let tidy = CanvasBoard.tidyName(name)
            guard !tidy.isEmpty, !["새", "전", "이전", "그 전", "아까"].contains(tidy) else { return nil }
            return .open(tidy)
        }
        return nil
    }

    private static func capture(_ pattern: String, _ text: String) -> String?? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        guard let range = Range(match.range(at: 1), in: text) else { return .some(nil) }
        return .some(String(text[range]))
    }
}

public struct CanvasBoardStripLayout: Equatable, Sendable {
    public struct Section: Equatable, Sendable {
        public var folder: String
        public var title: String
        public var boards: [CanvasBoard]
        public var more: Int
    }
    public var open: CanvasBoard?
    public var sections: [Section]

    public static let perFolder = 12

    public static func make(_ boards: [CanvasBoard], open: UUID?, expanded: Set<String> = [], limit: Int = perFolder) -> CanvasBoardStripLayout {
        let current = boards.first { $0.id == open }
        let others = boards.filter { $0.id != open }.sorted { ($0.changedAt, $0.createdAt) > ($1.changedAt, $1.createdAt) }
        var order: [String] = []
        if let current { order.append(current.folder) }
        for board in others where !order.contains(board.folder) { order.append(board.folder) }
        let sections = order.compactMap { folder -> Section? in
            let all = others.filter { $0.folder == folder }
            guard !all.isEmpty else { return nil }
            let room = folder == current?.folder ? max(0, limit - 1) : limit
            let shown = expanded.contains(folder) ? all : Array(all.prefix(room))
            return Section(folder: folder, title: CanvasBoard.folderTitle(folder), boards: shown, more: all.count - shown.count)
        }
        return CanvasBoardStripLayout(open: current, sections: sections)
    }
}

public struct CanvasBoardStore: Sendable {
    public static let environmentKey = "DARVIS_CANVAS_BOARDS_DIRECTORY"
    public let directory: URL

    public init(directory: URL = CanvasBoardStore.directory()) { self.directory = directory }

    public static func directory(base: URL = DarvisProfile.applicationSupport,
                                 environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        DarvisProfile.overrideFolder(environmentKey, environment: environment)
            ?? base.appendingPathComponent(DarvisProfile.supportFolderName).appendingPathComponent("canvas-boards", isDirectory: true)
    }

    public struct State: Codable, Sendable, Equatable {
        public var open: UUID?
        public var previous: UUID?
        public init(open: UUID? = nil, previous: UUID? = nil) { self.open = open; self.previous = previous }
    }

    func folder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }
    func boardURL(_ id: UUID) -> URL { folder(id).appendingPathComponent("board.json") }
    public func pictureURL(board: UUID, task: UUID) -> URL { folder(board).appendingPathComponent("\(task.uuidString).png") }
    var stateURL: URL { directory.appendingPathComponent("state.json") }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    public func save(_ board: CanvasBoard) throws {
        try makeFolder(directory)
        try makeFolder(folder(board.id))
        try ProtectedFile.replace(boardURL(board.id), with: Self.encoder.encode(board), protectionClass: ProtectedFile.untilFirstUnlock)
    }

    public func load(_ id: UUID) -> CanvasBoard? {
        guard let data = try? Data(contentsOf: boardURL(id)),
              let board = try? Self.decoder.decode(CanvasBoard.self, from: data),
              board.version == CanvasBoard.currentVersion, board.id == id else { return nil }
        return board
    }

    public func list() -> [CanvasBoard] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap(UUID.init(uuidString:)).compactMap(load).sorted { $0.changedAt > $1.changedAt }
    }

    public func savePicture(_ png: Data, board: UUID, task: UUID) throws {
        try makeFolder(folder(board))
        try ProtectedFile.replace(pictureURL(board: board, task: task), with: png, protectionClass: ProtectedFile.untilFirstUnlock)
    }

    public func picture(board: UUID, task: UUID) -> Data? { try? Data(contentsOf: pictureURL(board: board, task: task)) }

    public func loadState() -> State {
        guard let data = try? Data(contentsOf: stateURL), let state = try? Self.decoder.decode(State.self, from: data) else { return State() }
        return state
    }

    public func saveState(_ state: State) throws {
        try makeFolder(directory)
        try ProtectedFile.replace(stateURL, with: Self.encoder.encode(state), protectionClass: ProtectedFile.untilFirstUnlock)
    }
}

public final class CanvasBoardCardLinks: @unchecked Sendable {
    public static let shared = CanvasBoardCardLinks()
    private let lock = NSLock()
    private var openBoard: UUID?
    private var drafts: [UUID: UUID] = [:]
    private var made: [(board: UUID, card: String)] = []

    public init() {}

    public func setOpen(_ board: UUID?) { lock.withLock { openBoard = board } }
    public var open: UUID? { lock.withLock { openBoard } }

    public func noteDraft(_ approval: UUID) {
        lock.withLock {
            guard let openBoard else { return }
            drafts[approval] = openBoard
            if drafts.count > 64, let first = drafts.keys.first { drafts.removeValue(forKey: first) }
        }
    }

    public func made(_ approval: UUID, card: String) {
        lock.withLock {
            guard let board = drafts[approval] else { return }
            if !made.contains(where: { $0.board == board && $0.card == card }) { made.append((board, card)) }
        }
    }

    public func finished(_ approval: UUID) { lock.withLock { _ = drafts.removeValue(forKey: approval) } }

    public func take() -> [(board: UUID, card: String)] {
        lock.withLock { defer { made = [] }; return made }
    }
}
