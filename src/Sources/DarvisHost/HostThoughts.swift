import Foundation
import Darwin
import DarvisCore

public enum HostThoughts {
    public static let partSize = 1_000_000
    static let pageBudget = 3_000_000
    static let pageLimit = 500
    static let recordCap = 16_000_000

    static let unknownMessage = "이 메모를 Mac에서 찾지 못했어요."
    static let recordingMessage = "녹음 중인 메모는 녹음이 끝난 뒤에 열 수 있어요."

    private static let lock = NSLock()
    nonisolated(unsafe) private static var store: ThoughtStore?
    nonisolated(unsafe) private static var measured: [String: [Double]] = [:]
    nonisolated(unsafe) private static var phoneHashes: [String: String] = [:]
    private struct FileStamp: Equatable { let mtimeSec: Int; let mtimeNsec: Int; let size: Int64 }
    private struct CachedEntry { let stamp: FileStamp; let entry: Entry? }
    nonisolated(unsafe) private static var entryCache: [String: CachedEntry] = [:]

    public static var bound: ThoughtStore? { lock.withLock { store } }

    public static func bind(base: URL?) {
        let next = base.flatMap { base -> ThoughtStore? in
            guard !DarvisProfile.isGuest || base.lastPathComponent == DarvisProfile.supportFolderName else { return nil }
            return ThoughtStore(base: base)
        }
        lock.withLock { store = next; measured = [:]; phoneHashes = [:]; entryCache = [:] }
    }

    static func list(offset: Int) throws -> HostReply {
        guard let store = bound else { throw DarvisError.unsupported(RemoteClient.thoughtsUnsupported) }
        let entries = records(in: store)
        guard offset >= 0, offset <= entries.count else { throw DarvisError.invalidRequest }
        let encoder = JSONEncoder()
        var page: [ThoughtSummary] = []
        var size = 0
        var next = offset
        for entry in entries.dropFirst(offset) {
            guard let shown = summary(entry.record, data: entry.data, store: store) else { next += 1; continue }
            let bytes = try encoder.encode(shown).count
            if page.count >= pageLimit || size + bytes > pageBudget { break }
            page.append(shown); size += bytes; next += 1
        }
        return .thoughts(page, nextOffset: next < entries.count ? next : nil)
    }

    static func read(id: UUID, name: String, offset: Int) throws -> HostReply {
        guard let store = bound else { throw DarvisError.unsupported(RemoteClient.thoughtsUnsupported) }
        guard offset >= 0 else { throw DarvisError.invalidRequest }
        let folder = open(store.folder(id).path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else { throw DarvisError.unsupported(unknownMessage) }
        defer { close(folder) }
        guard let recordFile = try? readFile(in: folder, name: ThoughtStore.recordName, offset: 0, limit: recordCap),
              recordFile.data.count == recordFile.total, let record = decode(recordFile.data), record.id == id, !record.isMeeting else {
            throw DarvisError.unsupported(unknownMessage)
        }
        guard record.status != .recording else { throw DarvisError.unsupported(recordingMessage) }
        guard let bytes = try? phoneBytes(record) else { throw DarvisError.unsupported(unknownMessage) }
        let version = ThoughtFiles.hash(bytes)
        if name == ThoughtStore.recordName {
            guard offset <= bytes.count else { throw DarvisError.invalidRequest }
            let end = min(bytes.count, offset + partSize)
            return .thoughtPart(ThoughtPart(data: bytes.subdata(in: offset..<end), offset: offset, total: bytes.count, version: version))
        }
        guard ThoughtFiles.isSafePieceName(name, record: record) else { throw DarvisError.invalidRequest }
        let piece = try readFile(in: folder, name: name, offset: offset, limit: partSize)
        return .thoughtPart(ThoughtPart(data: piece.data, offset: offset, total: piece.total, version: version))
    }

    private struct Entry { let record: ThoughtRecord; let data: Data }

    private static func records(in store: ThoughtStore) -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: store.root.path)) ?? []
        var activeKeys = Set<String>(minimumCapacity: names.count)
        let result: [Entry] = names.compactMap { name -> Entry? in
            guard let id = UUID(uuidString: name) else { return nil }
            let folderPath = store.folder(id).path
            let folder = open(folderPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard folder >= 0 else { return nil }
            defer { close(folder) }
            var info = stat()
            guard fstatat(folder, ThoughtStore.recordName, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            let stamp = FileStamp(mtimeSec: info.st_mtimespec.tv_sec, mtimeNsec: info.st_mtimespec.tv_nsec, size: info.st_size)
            activeKeys.insert(folderPath)
            if let cached = lock.withLock({ entryCache[folderPath] }), cached.stamp == stamp {
                return cached.entry
            }
            let parsed: Entry?
            if let file = try? readFile(in: folder, name: ThoughtStore.recordName, offset: 0, limit: recordCap),
               file.data.count == file.total, let record = decode(file.data), record.id == id, !record.isMeeting {
                parsed = Entry(record: record, data: file.data)
            } else {
                parsed = nil
            }
            lock.withLock { entryCache[folderPath] = CachedEntry(stamp: stamp, entry: parsed) }
            return parsed
        }
        .sorted { $0.record.startedAt > $1.record.startedAt }
        lock.withLock {
            if entryCache.count > activeKeys.count + 32 {
                entryCache = entryCache.filter { activeKeys.contains($0.key) }
            }
        }
        return result
    }

    static func phoneBytes(_ record: ThoughtRecord) throws -> Data {
        try ThoughtStore.encode(PhoneTaskFilter.thought(record))
    }

    private static func summary(_ record: ThoughtRecord, data: Data, store: ThoughtStore) -> ThoughtSummary? {
        let hash = ThoughtFiles.hash(data)
        let phoneHash: String
        if let known = lock.withLock({ phoneHashes[hash] }) {
            phoneHash = known
        } else {
            guard let bytes = try? phoneBytes(record) else { return nil }
            phoneHash = ThoughtFiles.hash(bytes)
            lock.withLock { phoneHashes[hash] = phoneHash }
        }
        let lengths: [Double]
        if let known = lock.withLock({ measured[hash] }) {
            lengths = known
        } else {
            lengths = ThoughtFiles.lengths(record, folder: store.folder(record.id)) { url in
                guard ThoughtFiles.isSafePieceName(url.lastPathComponent, record: record), isRegularFile(url) else { return nil }
                return measure(url)
            }
            lock.withLock { measured[hash] = lengths }
        }
        let title = record.organized?.memos.first.map { PhoneTaskFilter.text($0.title).trimmingCharacters(in: .whitespacesAndNewlines) }
        return ThoughtSummary(id: record.id, title: title.flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }, startedAt: record.startedAt,
                              duration: record.duration, status: record.status,
                              playable: ThoughtFiles.isPlayable(record, durations: lengths), hash: phoneHash)
    }

    private static func measure(_ url: URL) -> Double? {
        #if os(macOS)
        ThoughtAudio.duration(url)
        #else
        nil
        #endif
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func decode(_ data: Data) -> ThoughtRecord? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ThoughtRecord.self, from: data)
    }

    private static func readFile(in folder: Int32, name: String, offset: Int, limit: Int) throws -> (data: Data, total: Int) {
        let descriptor = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw DarvisError.invalidRequest }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw DarvisError.invalidRequest }
        let total = Int(info.st_size)
        guard offset >= 0, offset <= total else { throw DarvisError.invalidRequest }
        try handle.seek(toOffset: UInt64(offset))
        let data = try handle.read(upToCount: min(limit, total - offset)) ?? Data()
        return (data, total)
    }
}
