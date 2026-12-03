import Foundation

public enum CallJobLane: String, Equatable, Sendable, Codable {
    case research
    case coding
}

public enum CallJobPool {
    public static let researchCap = 1
    public static let codingCap = 2
    public static let whisperAllowance = 1.6

    public static func cap(_ lane: CallJobLane) -> Int {
        lane == .coding ? codingCap : researchCap
    }

    public static func lane(_ text: String) -> CallJobLane {
        AgentWorkIntent.isCodingWork(text, isQuestion: CodingCommand.isQuestion(text)) ? .coding : .research
    }
}

public enum CallJobStart: Equatable, Sendable {
    case freshResearch
    case followUpResearch(UUID)
    case coding
}

public struct CallJobReport: Equatable, Sendable {
    public var sentence: String
    public var notchLines: [String]
    public var detailPath: String

    public init(sentence: String, notchLines: [String], detailPath: String) {
        self.sentence = sentence
        self.notchLines = notchLines
        self.detailPath = detailPath
    }

    public static func make(id: String, text: String, artifact: SwarmArtifact? = nil) -> CallJobReport {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return CallJobReport(
            sentence: firstSentence(trimmed),
            notchLines: notchLines(trimmed),
            detailPath: artifact.map { "swarm-v2/artifacts/\($0.id.uuidString)" } ?? "call-jobs/\(id).txt"
        )
    }

    private static func firstSentence(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = flat.firstIndex(where: { ".!?。".contains($0) }) {
            return String(flat[...index])
        }
        return CallJobSummary.prefix(flat)
    }

    private static func notchLines(_ text: String) -> [String] {
        let pieces = text.split(whereSeparator: \.isNewline).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        if pieces.count <= 1 {
            let one = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return one.isEmpty ? [] : [CallJobSummary.prefix(one)]
        }
        return Array(pieces.prefix(3)).map { CallJobSummary.prefix($0) }
    }
}

public struct CallJobCheckpoint: Equatable, Sendable, Codable {
    public var id: String
    public var phase: String
    public var lane: CallJobLane
    public var kind: String
    public var text: String
    public var usesScreen: Bool
    public var state: CallJobState
    public var parentTaskID: UUID?
    public var migrationIssue: String?
    public var idempotencyKey: String { "\(id):\(phase)" }

    public init(
        id: String,
        phase: String,
        lane: CallJobLane,
        kind: String,
        text: String,
        usesScreen: Bool,
        state: CallJobState,
        parentTaskID: UUID? = nil,
        migrationIssue: String? = nil
    ) {
        self.id = id
        self.phase = phase
        self.lane = lane
        self.kind = kind
        self.text = text
        self.usesScreen = usesScreen
        self.state = state
        self.parentTaskID = parentTaskID
        self.migrationIssue = migrationIssue
    }
}

public enum CallJobJournal {
    public static func replay(_ rows: [CallJobCheckpoint]) -> [CallJobCheckpoint] {
        var order: [String] = []
        var latest: [String: CallJobCheckpoint] = [:]
        for row in rows {
            if latest[row.id] == nil { order.append(row.id) }
            latest[row.id] = row
        }
        return order.compactMap { id in
            guard let row = latest[id], !row.state.isTerminal else { return nil }
            return row
        }
    }

    public static func resumeLine(_ id: String) -> String {
        "\(id)번 작업 이어서 하는 중"
    }
}

public protocol CallJobLog: AnyObject {
    func save(_ checkpoint: CallJobCheckpoint)
    func unfinished() -> [CallJobCheckpoint]
}

public final class CallJobMemoryLog: CallJobLog {
    private var rows: [CallJobCheckpoint] = []

    public init() {}

    public func save(_ checkpoint: CallJobCheckpoint) {
        if let index = rows.firstIndex(where: { $0.id == checkpoint.id && $0.phase == checkpoint.phase }) {
            rows[index] = checkpoint
        } else {
            rows.append(checkpoint)
        }
    }

    public func unfinished() -> [CallJobCheckpoint] {
        CallJobJournal.replay(rows)
    }
}

#if canImport(SQLite3)
import SQLite3
import Darwin

public final class CallJobSQLiteLog: CallJobLog {
    public enum Failure: Error { case unsafeFile, corrupt, quota, locked, write }
    private var db: OpaquePointer?
    package static var migrationSnapshotReady: (() throws -> Void)?

    public static func migrationRows(directory: URL) throws -> [CallJobCheckpoint] {
        let source = directory.appendingPathComponent("call-jobs/jobs.sqlite")
        guard source.resolvingSymlinksInPath() == source.standardizedFileURL else { throw Failure.unsafeFile }
        let fd = open(source.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 {
            if errno == ENOENT { return [] }
            throw Failure.unsafeFile
        }
        defer { close(fd) }
        try checkMigrationFile(fd)
        var range = flock()
        range.l_start = 0x40000000
        range.l_len = 512
        range.l_type = Int16(F_WRLCK)
        range.l_whence = Int16(SEEK_SET)
        guard fcntl(fd, F_SETLK, &range) == 0 else { throw Failure.locked }
        let parent = directory.appendingPathComponent("swarm-v2", isDirectory: true)
        guard parent.resolvingSymlinksInPath() == parent.standardizedFileURL else { throw Failure.unsafeFile }
        let snapshot = parent.appendingPathComponent("legacy-snapshot", isDirectory: true)
        if mkdir(snapshot.path, 0o700) != 0 && errno != EEXIST { throw Failure.write }
        guard snapshot.resolvingSymlinksInPath() == snapshot.standardizedFileURL else { throw Failure.unsafeFile }
        let attributes = try FileManager.default.attributesOfItem(atPath: snapshot.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { throw Failure.unsafeFile }
        let names = ["jobs.sqlite", "jobs.sqlite-journal", "jobs.sqlite-wal", "jobs.sqlite-shm"]
        for name in try FileManager.default.contentsOfDirectory(atPath: snapshot.path) {
            guard names.contains(name) else { throw Failure.unsafeFile }
            let file = snapshot.appendingPathComponent(name)
            let old = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard old >= 0 else { throw Failure.unsafeFile }
            defer { close(old) }
            try checkMigrationFile(old)
            guard unlink(file.path) == 0 else { throw Failure.write }
        }
        defer { try? FileManager.default.removeItem(at: snapshot) }
        try copyMigrationFile(fd, to: snapshot.appendingPathComponent("jobs.sqlite"))
        for suffix in ["-journal", "-wal"] {
            let sidecar = open(source.path + suffix, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if sidecar < 0 {
                if errno == ENOENT { continue }
                throw Failure.unsafeFile
            }
            defer { close(sidecar) }
            try checkMigrationFile(sidecar)
            try copyMigrationFile(sidecar, to: snapshot.appendingPathComponent("jobs.sqlite" + suffix))
        }
        let journal = snapshot.appendingPathComponent("jobs.sqlite-journal")
        if FileManager.default.fileExists(atPath: journal.path) {
            let handle = try FileHandle(forReadingFrom: journal)
            defer { try? handle.close() }
            let size = try handle.seekToEnd()
            if size >= 16 {
                try handle.seek(toOffset: size - 16)
                let tail = try handle.readToEnd() ?? Data() // pattern-ok:
                if tail.suffix(8) == Data([0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7]) {
                    throw Failure.unsafeFile
                }
            }
        }
        try migrationSnapshotReady?()
        var handle: OpaquePointer?
        guard sqlite3_open_v2(snapshot.appendingPathComponent("jobs.sqlite").path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw Failure.corrupt
        }
        defer { sqlite3_close(handle) }
        var schema: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT 1 FROM sqlite_master WHERE name = 'checkpoints' COLLATE NOCASE;", -1, &schema, nil) == SQLITE_OK else { throw Failure.corrupt }
        defer { sqlite3_finalize(schema) }
        let schemaStatus = sqlite3_step(schema)
        if schemaStatus == SQLITE_DONE { return [] }
        guard schemaStatus == SQLITE_ROW else { throw Failure.corrupt }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT rowid, id, phase, payload FROM checkpoints ORDER BY rowid;", -1, &statement, nil) == SQLITE_OK else { throw Failure.corrupt }
        defer { sqlite3_finalize(statement) }
        var raw: [(Int64, String, String, Data)] = []
        func column(_ index: Int32) -> Data {
            guard let bytes = sqlite3_column_blob(statement, index) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index)))
        }
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw Failure.corrupt }
            raw.append((sqlite3_column_int64(statement, 0), String(data: column(1), encoding: .utf8) ?? "?",
                        String(data: column(2), encoding: .utf8) ?? "?", column(3)))
        }
        var highWater = raw.compactMap { Int($0.1) }.filter { $0 > 0 && $0 < Int.max }.max() ?? 0
        return try raw.map { rowID, id, phase, data in
            if let row = try? JSONDecoder().decode(CallJobCheckpoint.self, from: data),
               row.id == id, row.phase == phase, let number = Int(id), number > 0, number < Int.max,
               String(number) == id {
                return row
            }
            guard highWater < Int.max - 1 else { throw Failure.quota }
            highWater += 1
            let fields = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let issue = "이전 작업 기록을 읽지 못했어요 (원본 번호 \(id), 행 \(rowID)). 원본 call-jobs/jobs.sqlite를 확인해 주세요. 자동으로 다시 보내지 않았어요."
            return CallJobCheckpoint(id: String(highWater), phase: "migration-\(rowID)",
                                     lane: (fields?["lane"] as? String).flatMap(CallJobLane.init(rawValue:)) ?? .research,
                                     kind: "legacy-recovery", text: fields?["text"] as? String ?? issue,
                                     usesScreen: fields?["usesScreen"] as? Bool ?? true, state: .running,
                                     migrationIssue: issue)
        }
    }

    private static func checkMigrationFile(_ fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1 else { throw Failure.unsafeFile }
    }

    private static func copyMigrationFile(_ fd: Int32, to url: URL) throws {
        let output = PrivateFile.create(url.path)
        guard output >= 0 else { throw Failure.write }
        defer { close(output) }
        let source = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let destination = FileHandle(fileDescriptor: output, closeOnDealloc: false)
        while let bytes = try source.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            try destination.write(contentsOf: bytes)
        }
    }

    public init?(directory: URL) {
        let folder = directory.appendingPathComponent("call-jobs", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        var handle: OpaquePointer?
        let path = folder.appendingPathComponent("jobs.sqlite").path
        guard sqlite3_open(path, &handle) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        let sql = """
        CREATE TABLE IF NOT EXISTS checkpoints (
            id TEXT NOT NULL,
            phase TEXT NOT NULL,
            payload TEXT NOT NULL,
            PRIMARY KEY (id, phase)
        );
        """
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            return nil
        }
        db = handle
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    public func save(_ checkpoint: CallJobCheckpoint) {
        guard let db, let data = try? JSONEncoder().encode(checkpoint), let payload = String(data: data, encoding: .utf8) else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO checkpoints (id, phase, payload) VALUES (?, ?, ?);", -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, checkpoint.id)
        bind(statement, 2, checkpoint.phase)
        bind(statement, 3, payload)
        sqlite3_step(statement)
    }

    public func unfinished() -> [CallJobCheckpoint] {
        guard let db else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT payload FROM checkpoints ORDER BY rowid;", -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var rows: [CallJobCheckpoint] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let bytes = sqlite3_column_text(statement, 0) else { continue }
            let text = String(cString: bytes)
            guard let data = text.data(using: .utf8), let row = try? JSONDecoder().decode(CallJobCheckpoint.self, from: data) else { continue }
            rows.append(row)
        }
        return CallJobJournal.replay(rows)
    }

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
}
#endif
