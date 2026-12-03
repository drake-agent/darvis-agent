import Foundation
import SQLite3
import Darwin
import DarvisCore

public final class SQLiteMemory: MemoryProvider, @unchecked Sendable {
    public static let fileName = "memory.sqlite"
    static let applicationID: Int32 = 0x44564D31
    static let schemaVersion: Int32 = 1
    static let searchLimit = 20

    public let file: URL
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var broken = false
    private var forgotten: Set<String> = []
    private var starting: Task<Void, Never>?
    private let log: ProcessLog

    public init(directory: URL = ConversationMemory.defaultDirectory) {
        file = directory.appendingPathComponent(Self.fileName)
        log = ProcessLog(directory: directory, name: "memory-sqlite")
    }

    deinit { if let db { sqlite3_close(db) } }

    public var kind: MemoryProviderKind { .local }
    public var recallLabel: String { "저장된 기억" } // copy:prompt

    public func save(_ fact: ConversationMemory.Fact) async { _ = await insert(fact) }

    public func insert(_ fact: ConversationMemory.Fact) async -> Bool {
        await OffPool.run { [self] in
            (try? locked { db in try !forgotten.contains(Self.rowID(fact)) && Self.insert(db, fact) }) ?? false
        }
    }

    public func forget(_ fact: ConversationMemory.Fact) async {
        let id = Self.rowID(fact)
        await OffPool.run { [self] in
            try? locked { db in
                forgotten.insert(id)
                try Self.run(db, "DELETE FROM facts WHERE id = ?1 OR folded = ?2", [.text(id), .text(Self.folded(fact.text))])
                Self.flush(db)
            }
        }
    }

    public func forget(matching query: String) async -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return await OffPool.run { [self] in
            (try? locked { db -> [String] in
                let rows = try Self.rows(db, "SELECT rowid, id, text FROM facts ORDER BY created, rowid") { row in
                    (sqlite3_column_int64(row, 0), Self.text(row, 1), Self.text(row, 2))
                }.filter { $0.2.localizedCaseInsensitiveContains(trimmed) }
                guard !rows.isEmpty else { return [] }
                try Self.transaction(db) {
                    for (rowid, id, _) in rows {
                        forgotten.insert(id)
                        try Self.run(db, "DELETE FROM facts WHERE rowid = ?1", [.int(rowid)])
                    }
                }
                Self.flush(db)
                return rows.map { $0.2 }
            }) ?? []
        }
    }

    public func search(_ query: String) async -> [EstateRecallHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let found: [(String, Double)] = await OffPool.run { [self] in
            (try? locked { db -> [(String, Double)] in
                let map: (OpaquePointer) -> (String, Double) = { row in (Self.text(row, 0), sqlite3_column_double(row, 1)) }
                if trimmed.unicodeScalars.count >= 3 {
                    let phrase = "\"" + trimmed.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                    return try Self.rows(db, """
                        SELECT f.text, f.created FROM facts_fts JOIN facts f ON f.rowid = facts_fts.rowid
                        WHERE facts_fts MATCH ?1 ORDER BY f.created DESC, f.rowid DESC LIMIT ?2
                        """, [.text(phrase), .int(Int64(Self.searchLimit))], map)
                }
                let pattern = "%" + trimmed.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_") + "%"
                return try Self.rows(db, "SELECT text, created FROM facts WHERE text LIKE ?1 ESCAPE '\\' ORDER BY created DESC, rowid DESC LIMIT ?2",
                                     [.text(pattern), .int(Int64(Self.searchLimit))], map)
            }) ?? []
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return found.filter { !Self.refuses($0.0) }.map { text, created in
            EstateRecallHit(title: "", text: text, since: formatter.string(from: Date(timeIntervalSince1970: created)))
        }
    }

    public func hotSet() async -> [ConversationMemory.EstateFact]? {
        await OffPool.run { [self] in
            try? locked { db in
                try Self.rows(db, "SELECT id, text, created FROM facts ORDER BY created DESC, rowid DESC LIMIT ?1",
                              [.int(Int64(ConversationMemory.hotSetLimit))]) { row in
                    ConversationMemory.EstateFact(id: "sqlite:" + Self.text(row, 0), text: Self.text(row, 1),
                                                  since: Date(timeIntervalSince1970: sqlite3_column_double(row, 2)))
                }.filter { !Self.refuses($0.text) }
            }
        }
    }

    public func start(memory: ConversationMemory) {
        let task = Task.detached(priority: .utility) { [self] in
            let facts = await memory.snapshot().facts.filter { $0.estateID == nil }
            await OffPool.run { [self] in
                try? locked { db in
                    for fact in facts where !forgotten.contains(Self.rowID(fact)) { _ = try Self.insert(db, fact) }
                    for id in forgotten { try Self.run(db, "DELETE FROM facts WHERE id = ?1", [.text(id)]) }
                }
            }
        }
        lock.withLock { starting = task }
    }

    public func started() async { await currentStart()?.value }
    private func currentStart() -> Task<Void, Never>? { lock.withLock { starting } }

    public func count() -> Int {
        (try? locked { db in try Self.rows(db, "SELECT count(*) FROM facts") { Int(sqlite3_column_int64($0, 0)) }.first ?? 0 }) ?? 0
    }

    public func close() {
        lock.withLock {
            if let db { sqlite3_close(db) }
            db = nil
        }
    }

    static func rowID(_ fact: ConversationMemory.Fact) -> String { fact.id.uuidString.lowercased() }
    static func folded(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: nil)
    }
    static func refuses(_ text: String) -> Bool { SecretText.containsCredentials(text) || SecretText.isSecret(text) }

    private static func insert(_ db: OpaquePointer, _ fact: ConversationMemory.Fact) throws -> Bool {
        let text = fact.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: .controlCharacters) == nil, !refuses(text) else { return false }
        var stored = false
        try transaction(db) {
            let id = rowID(fact), key = folded(text)
            guard try rows(db, "SELECT 1 FROM facts WHERE id = ?1 OR folded = ?2 LIMIT 1", [.text(id), .text(key)], { _ in true }).isEmpty else { return }
            try run(db, "INSERT INTO facts(id, text, folded, created) VALUES(?1, ?2, ?3, ?4)",
                    [.text(id), .text(text), .text(key), .real(fact.createdAt.timeIntervalSince1970)])
            stored = true
        }
        return stored
    }

    private static func flush(_ db: OpaquePointer) { try? execute(db, "PRAGMA wal_checkpoint(TRUNCATE)") }

    enum Failure: Error { case refused(String), sqlite(Int32, String) }
    enum Value { case text(String), real(Double), int(Int64) }

    private func locked<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        try lock.withLock { try body(try connection()) }
    }

    private func connection() throws -> OpaquePointer {
        if let db { return db }
        guard !broken else { throw Failure.refused("closed") }
        do {
            let opened = try open()
            db = opened
            return opened
        } catch {
            if case Failure.sqlite(let code, _) = error, code == SQLITE_BUSY || code == SQLITE_LOCKED { throw error }
            broken = true
            log.append("memory.sqlite를 쓰지 않아요(파일은 그대로 둡니다): \(error)")
            throw error
        }
    }

    enum OnDisk: Equatable { case missing, empty, ours, refused(String) }

    static func inspect(_ path: String) -> OnDisk {
        var info = stat()
        guard lstat(path, &info) == 0 else { return errno == ENOENT ? .missing : .refused("unreadable") }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { return .refused("not owner-only") }
        guard info.st_size > 0 else { return .empty }
        guard let handle = FileHandle(forReadingAtPath: path) else { return .refused("unreadable") }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 100)) ?? Data()
        guard header.count == 100, header.prefix(16) == Data("SQLite format 3\0".utf8) else { return .refused("not a SQLite file") }
        func int32(_ offset: Int) -> Int32 { header[offset..<offset + 4].reduce(0) { $0 << 8 | Int32($1) } }
        guard int32(68) == applicationID, int32(60) == schemaVersion else { return .refused("another application_id or user_version") }
        return .ours
    }

    private func open() throws -> OpaquePointer {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        switch Self.inspect(file.path) {
        case .refused(let reason): throw Failure.refused(reason)
        case .empty, .ours: break
        case .missing:
            let descriptor = Darwin.open(file.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw Failure.sqlite(SQLITE_BUSY, "created elsewhere") }
            _ = fchmod(descriptor, 0o600)
            Darwin.close(descriptor)
        }
        guard let real = realpath(folder.path, nil) else { throw Failure.refused("folder") }
        let path = String(cString: real) + "/" + Self.fileName
        free(real)
        var connection: OpaquePointer?
        let result = sqlite3_open_v2(path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK, let db = connection else {
            if let connection { sqlite3_close(connection) }
            throw Failure.sqlite(result, "open")
        }
        do {
            sqlite3_busy_timeout(db, 3_000)
            try Self.execute(db, "PRAGMA trusted_schema=OFF")
            try Self.execute(db, "PRAGMA secure_delete=ON")
            try Self.transaction(db) {
                let version = try Self.rows(db, "PRAGMA user_version") { sqlite3_column_int($0, 0) }.first ?? 0
                let app = try Self.rows(db, "PRAGMA application_id") { sqlite3_column_int($0, 0) }.first ?? 0
                let tables = try Self.rows(db, "SELECT count(*) FROM sqlite_schema") { sqlite3_column_int64($0, 0) }.first ?? 0
                if version == Self.schemaVersion && app == Self.applicationID { return }
                guard version == 0 && app == 0 && tables == 0 else { throw Failure.refused("another application_id or user_version") }
                try Self.execute(db, """
                    CREATE TABLE facts(rowid INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, text TEXT NOT NULL,
                                       folded TEXT NOT NULL, created REAL NOT NULL);
                    CREATE INDEX facts_folded ON facts(folded);
                    CREATE VIRTUAL TABLE facts_fts USING fts5(text, content='facts', content_rowid='rowid', tokenize='trigram');
                    CREATE TRIGGER facts_ai AFTER INSERT ON facts BEGIN INSERT INTO facts_fts(rowid, text) VALUES (new.rowid, new.text); END;
                    CREATE TRIGGER facts_ad AFTER DELETE ON facts BEGIN
                        INSERT INTO facts_fts(facts_fts, rowid, text) VALUES('delete', old.rowid, old.text); END;
                    """)
                try? Self.execute(db, "INSERT INTO facts_fts(facts_fts, rank) VALUES('secure-delete', 1)")
                try Self.execute(db, "PRAGMA application_id=\(Self.applicationID); PRAGMA user_version=\(Self.schemaVersion)")
            }
            try? Self.execute(db, "PRAGMA journal_mode=WAL")
            return db
        } catch {
            sqlite3_close(db)
            throw error
        }
    }

    static func transaction(_ db: OpaquePointer, _ body: () throws -> Void) throws {
        try execute(db, "BEGIN IMMEDIATE")
        do { try body(); try execute(db, "COMMIT") } catch { try? execute(db, "ROLLBACK"); throw error }
    }

    static func execute(_ db: OpaquePointer, _ sql: String) throws {
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw Failure.sqlite(result, String(cString: sqlite3_errmsg(db))) }
    }

    static func run(_ db: OpaquePointer, _ sql: String, _ values: [Value]) throws {
        _ = try rows(db, sql, values) { _ in () }
    }

    static func rows<T>(_ db: OpaquePointer, _ sql: String, _ values: [Value] = [], _ map: (OpaquePointer) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else { throw Failure.sqlite(prepared, String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let bound: Int32
            switch value {
            case .text(let text): bound = sqlite3_bind_text(statement, position, text, -1, transient)
            case .real(let number): bound = sqlite3_bind_double(statement, position, number)
            case .int(let number): bound = sqlite3_bind_int64(statement, position, number)
            }
            guard bound == SQLITE_OK else { throw Failure.sqlite(bound, "bind") }
        }
        var result: [T] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return result }
            guard step == SQLITE_ROW else { throw Failure.sqlite(step, String(cString: sqlite3_errmsg(db))) }
            result.append(try map(statement))
        }
    }

    static func text(_ row: OpaquePointer, _ column: Int32) -> String {
        guard let bytes = sqlite3_column_text(row, column) else { return "" }
        return String(cString: bytes)
    }
}
