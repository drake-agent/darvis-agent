import Foundation
import os

public enum ThoughtStatus: String, Codable, Sendable, CaseIterable {
    case recording, interrupted, transcribing, transcribeFailed, organizing, organizeFailed, done

    public var title: String {
        switch self {
        case .recording: "녹음 중"
        case .interrupted: "중단됨"
        case .transcribing: "받아쓰는 중"
        case .transcribeFailed: "받아쓰기 실패"
        case .organizing: "정리 중"
        case .organizeFailed: "정리 실패"
        case .done: "완료"
        }
    }

    public var isWorking: Bool { self == .transcribing || self == .organizing }
    public var isFailed: Bool { self == .transcribeFailed || self == .organizeFailed || self == .interrupted }
}

public struct ThoughtMemo: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var body: String
    public var tag: String

    public init(id: UUID = UUID(), title: String, body: String, tag: String) {
        self.id = id; self.title = title; self.body = body; self.tag = ThoughtTag.normalize(tag)
    }

    public var copyText: String { "\(title)\n\(body)" }
}

public enum ThoughtTag {
    public static let all = ["estate", "personal", "beauty", "tech", "invest", "saju", "side", "etc"]
    public static func normalize(_ tag: String) -> String {
        let clean = tag.trimmingCharacters(in: CharacterSet(charactersIn: " []#\n\t")).lowercased()
        return all.contains(clean) ? clean : "etc"
    }
}

public struct ThoughtOrganized: Codable, Equatable, Sendable {
    public var echo: String
    public var memos: [ThoughtMemo]
    public var openQuestions: [String]
    public var nextActions: [String]
    public var notes: [String]

    public init(echo: String, memos: [ThoughtMemo] = [], openQuestions: [String] = [], nextActions: [String] = [], notes: [String] = []) {
        self.echo = echo; self.memos = memos; self.openQuestions = openQuestions; self.nextActions = nextActions; self.notes = notes
    }
}

public struct ThoughtRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var startedAt: Date
    public var endedAt: Date?
    public var duration: TimeInterval
    public var status: ThoughtStatus
    public var segments: [String]
    public var segmentTexts: [String?]
    public var transcript: String?
    public var organized: ThoughtOrganized?
    public var error: String?
    public var engine: String?
    public var stopReason: String?
    public var recordingProblem: String?
    public var missingSegments: [String]?
    public var saveError: String?
    public var segmentWords: [[ThoughtWord]?]?
    public var segmentDurations: [Double?]?
    public var kind: String?

    public var isMeeting: Bool { kind == ThoughtKind.meeting }

    public init(id: UUID = UUID(), startedAt: Date = Date()) {
        self.id = id; self.startedAt = startedAt; duration = 0; status = .recording
        segments = []; segmentTexts = []
    }

    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

public enum ThoughtKind {
    public static let thought = "thought"
    public static let meeting = "meeting"
}

public enum ThoughtEngine {
    public static let whisper = "Studio Whisper"
    public static let mac = "이 Mac"

    public static func title(_ engine: String, _ defaults: UserDefaults = .standard) -> String {
        engine == whisper ? "\(MachineRegistry.name(for: .localModel, defaults)) Whisper" : engine
    }
}

public struct ThoughtWord: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text; self.start = start; self.end = end
    }
}

public struct ThoughtPieceText: Equatable, Sendable {
    public var text: String
    public var words: [ThoughtWord]?

    public init(text: String, words: [ThoughtWord]? = nil) {
        self.text = text; self.words = words
    }
}

public enum ThoughtWords {
    public static let slack: Double = 0.5

    public static func clean(_ words: [ThoughtWord], duration: Double) -> [ThoughtWord] {
        let length = duration.isFinite ? max(0, duration) : 0
        return words.compactMap { word -> ThoughtWord? in
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, word.start.isFinite, word.end.isFinite, word.start >= 0, word.end >= word.start,
                  word.start <= length + slack else { return nil }
            return ThoughtWord(text: text, start: min(word.start, length), end: min(word.end, length))
        }
        .enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }
}

public struct ThoughtTimeline: Equatable, Sendable {
    public struct Word: Equatable, Sendable {
        public var text: String
        public var start: Double
        public var end: Double
        public var piece: Int
    }

    public let words: [Word]
    public let offsets: [Double]
    public let durations: [Double]
    private let pieceWords: [Range<Int>]

    public init(record: ThoughtRecord, durations: [Double]) {
        let lengths = Self.lengths(record, durations: durations)
        self.durations = lengths
        offsets = Self.offsets(lengths)
        words = Self.words(record, durations: durations)
        var ranges: [Range<Int>] = []
        var cursor = 0
        for piece in lengths.indices {
            let first = cursor
            while cursor < words.count, words[cursor].piece == piece { cursor += 1 }
            ranges.append(first..<cursor)
        }
        pieceWords = ranges
    }

    public var total: Double { durations.reduce(0, +) }

    public static func words(_ record: ThoughtRecord, durations: [Double]) -> [Word] {
        let lengths = lengths(record, durations: durations)
        let starts = offsets(lengths)
        var result: [Word] = []
        for piece in record.segments.indices {
            guard let pieceWords = record.segmentWords?[safe: piece] ?? nil else { continue }
            for word in pieceWords {
                let start = starts[piece] + word.start
                if let last = result.last, start < last.start { continue }
                result.append(Word(text: word.text, start: start, end: starts[piece] + word.end, piece: piece))
            }
        }
        return result
    }

    public func index(at time: Double) -> Int? {
        guard time.isFinite, let piece = piece(at: time) else { return nil }
        let range = pieceWords[piece]
        guard !range.isEmpty, words[range.lowerBound].start <= time else { return nil }
        var low = range.lowerBound, high = range.upperBound - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if words[middle].start <= time { low = middle } else { high = middle - 1 }
        }
        return low
    }

    public func start(of index: Int) -> Double { words.indices.contains(index) ? words[index].start : 0 }

    public func piece(at time: Double) -> Int? {
        guard time >= 0 else { return nil }
        for piece in durations.indices where durations[piece] > 0 {
            if time >= offsets[piece], time < offsets[piece] + durations[piece] { return piece }
        }
        return nil
    }

    private static func lengths(_ record: ThoughtRecord, durations: [Double]) -> [Double] {
        record.segments.indices.map { index in
            let value = durations[safe: index] ?? 0
            return value.isFinite ? max(0, value) : 0
        }
    }

    private static func offsets(_ lengths: [Double]) -> [Double] {
        var running = 0.0
        return lengths.map { length in
            defer { running += length }
            return running
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

public struct ThoughtSummary: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String?
    public var startedAt: Date
    public var duration: Double
    public var status: ThoughtStatus
    public var playable: Bool
    public var hash: String

    public init(id: UUID, title: String?, startedAt: Date, duration: Double, status: ThoughtStatus, playable: Bool, hash: String) {
        self.id = id; self.title = title; self.startedAt = startedAt; self.duration = duration
        self.status = status; self.playable = playable; self.hash = hash
    }
}

public struct ThoughtPart: Codable, Equatable, Sendable {
    public var data: Data
    public var offset: Int
    public var total: Int
    public var version: String

    public init(data: Data, offset: Int, total: Int, version: String) {
        self.data = data; self.offset = offset; self.total = total; self.version = version
    }
}

public enum ThoughtFiles {
    public static func isSafePieceName(_ name: String, record: ThoughtRecord) -> Bool {
        guard !name.isEmpty, name.count <= 255, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0 == "\u{7f}" }) else { return false }
        return record.segments.contains(name)
    }

    public static func hash(_ data: Data) -> String {
        data.sha256Hex
    }

    public static func lengths(_ record: ThoughtRecord, folder: URL, measure: (URL) -> Double?) -> [Double] {
        let stored = record.segmentDurations ?? []
        return record.segments.indices.map { index in
            if index < stored.count, let value = stored[index] { return value }
            return measure(folder.appendingPathComponent(record.segments[index])) ?? 0
        }
    }

    public static func isPlayable(_ record: ThoughtRecord, durations: [Double]) -> Bool {
        record.status != .recording && !record.status.isWorking && durations.contains { $0 > 0 }
    }
}

public enum ThoughtTranscript {
    public static func join(_ pieces: [String?]) -> String {
        pieces.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

public struct ThoughtStore: Sendable {
    public static let recordName = "thought.json"
    public let root: URL

    public init(root: URL) { self.root = root }
    public init(base: URL) { root = base.appendingPathComponent("thoughts", isDirectory: true) }

    public func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    public func create(startedAt: Date = Date(), kind: String? = nil, engine: String? = nil) throws -> ThoughtRecord {
        var record = ThoughtRecord(startedAt: startedAt)
        record.kind = kind
        record.engine = engine
        try FileManager.default.createDirectory(at: folder(record.id), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try save(record)
        return record
    }

    public func save(_ record: ThoughtRecord) throws {
        try ProtectedFile.replace(folder(record.id).appendingPathComponent(Self.recordName), with: Self.encode(record),
                                  protectionClass: ProtectedFile.untilFirstUnlock)
    }

    public static func encode(_ record: ThoughtRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(record)
    }

    @discardableResult public func saveReporting(_ record: inout ThoughtRecord) -> Bool {
        record.saveError = nil
        do {
            try save(record)
            return true
        } catch {
            record.saveError = "저장하지 못했어요: \(error.localizedDescription)"
            let id = record.id.uuidString, reason = error.localizedDescription
            Logger(subsystem: "app.darvis", category: "ThoughtStore")
                .error("thought \(id, privacy: .public) not saved: \(reason, privacy: .private)")
            return false
        }
    }

    public func load(_ id: UUID) -> ThoughtRecord? {
        guard let data = try? Data(contentsOf: folder(id).appendingPathComponent(Self.recordName)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ThoughtRecord.self, from: data)
    }

    public func all() -> [ThoughtRecord] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { UUID(uuidString: $0.lastPathComponent).flatMap(load) }.sorted { $0.startedAt > $1.startedAt }
    }

    public func segmentFiles(_ id: UUID) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(id).path)) ?? []
        return names.filter { $0.hasPrefix("segment-") && $0.hasSuffix(".caf") }.sorted()
    }

    @discardableResult
    public func recoverInterrupted(durationOf: (URL) -> TimeInterval? = { _ in nil }) -> [ThoughtRecord] {
        var changed: [ThoughtRecord] = []
        for var record in all() where record.status == .recording {
            record.segments = segmentFiles(record.id)
            record.segmentTexts = record.segments.map { _ in nil }
            let measured = record.segments.compactMap { durationOf(folder(record.id).appendingPathComponent($0)) }
            if !measured.isEmpty { record.duration = measured.reduce(0, +) }
            record.status = .interrupted
            record.endedAt = record.endedAt ?? Date()
            record.error = record.segments.isEmpty ? "녹음이 끊겼고 남은 소리가 없어요." : "녹음이 끊겼어요. 남은 소리로 정리할 수 있어요."
            if (try? save(record)) != nil { changed.append(record) }
        }
        return changed
    }

    public func trash(_ id: UUID, using trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        try trash(folder(id))
    }
}

public enum ThoughtShortcut {
    public static let storageKey = "darvis.thoughtShortcut"
    public static let standard = TalkShortcut(keyCode: 15, modifiers: TalkShortcut.control | TalkShortcut.option, key: "R")
    public static let stop = TalkShortcut(keyCode: 1, modifiers: TalkShortcut.control | TalkShortcut.option, key: "S")

    public static func load(_ defaults: UserDefaults = .standard) -> TalkShortcut {
        if let stored = defaults.string(forKey: storageKey), let shortcut = TalkShortcut(stored: stored), !shortcut.isModifierOnly { return shortcut }
        return standard
    }

    public static func save(_ shortcut: TalkShortcut, _ defaults: UserDefaults = .standard) {
        if shortcut == standard { defaults.removeObject(forKey: storageKey) } else { defaults.set(shortcut.stored, forKey: storageKey) }
    }

    public static func typingRefusal(_ candidate: TalkShortcut) -> String? {
        guard candidate.acceptable, !candidate.isModifierOnly else {
            return "\(candidate.display)는 글자 입력과 겹쳐요. ⌘·⌥·⌃ 중 하나와 함께 누르거나 F키를 눌러 주세요."
        }
        return nil
    }

    public static func refusal(_ candidate: TalkShortcut, talk: [TalkShortcut], textGrab: TalkShortcut) -> String? {
        if let refusal = typingRefusal(candidate) { return refusal }
        if candidate == stop { return "\(candidate.display)는 ‘멈추기’에 쓰고 있어요. 다른 조합을 눌러 주세요." }
        if talk.contains(candidate) { return "\(candidate.display)는 말하기 단축키에 쓰고 있어요. 다른 조합을 눌러 주세요." }
        if candidate == textGrab { return "\(candidate.display)는 ‘화면 글자 복사’에 쓰고 있어요. 다른 조합을 눌러 주세요." }
        return nil
    }
}
