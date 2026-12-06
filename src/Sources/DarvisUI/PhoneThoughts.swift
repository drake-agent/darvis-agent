import AVFoundation
import Foundation
import Observation
import os
import DarvisCore

public protocol ThoughtSource: Sendable {
    func thoughtSupport() async throws -> Bool
    func thoughtList() async throws -> [ThoughtSummary]
    func thoughtRead(id: UUID, name: String, offset: Int) async throws -> ThoughtPart
}

extension RemoteClient: ThoughtSource {}

public enum ThoughtPieceAudio {
    public static func duration(_ url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        return Double(file.length) / file.fileFormat.sampleRate
    }
}

public struct PhoneThoughtCache: Sendable {
    static let listName = "list.json"
    static let supportName = "supports-thoughts"
    static let stampName = "cache.json"
    static let incomingPrefix = ".incoming-"
    private static let activeTransfers = OSAllocatedUnfairLock(initialState: [URL: UUID]())
    private static let listRequests = OSAllocatedUnfairLock(initialState: [URL: UUID]())
    private struct CachedRecordEntry {
        let stampMtime: Date?
        let recordMtime: Date?
        let recordSize: Int?
        let record: ThoughtRecord
        let hash: String
    }
    private static let memoryCache = OSAllocatedUnfairLock(initialState: [URL: CachedRecordEntry]())
    static let fileCap = 64_000_000
    static let changedTooOften = "메모가 Mac에서 계속 바뀌는 중 · 잠시 뒤 다시 열기"

    public let root: URL

    public init(base: URL = DarvisProfile.supportDirectory, computer: UUID) {
        root = base.appendingPathComponent("thoughts-cache", isDirectory: true).appendingPathComponent(computer.uuidString, isDirectory: true)
    }

    public var remembersSupport: Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(Self.supportName).path) }

    public func rememberSupport() throws {
        try prepare()
        guard !remembersSupport else { return }
        try write(Data(), to: root.appendingPathComponent(Self.supportName))
    }

    public func refreshList(from source: any ThoughtSource) async throws -> [ThoughtSummary] {
        try Task.checkCancellation()
        return try await refreshList(from: source, request: beginListRequest())
    }

    fileprivate func beginListRequest() -> UUID {
        let request = UUID()
        Self.listRequests.withLock { $0[root] = request }
        return request
    }

    fileprivate func finishListRequest(_ request: UUID) {
        Self.listRequests.withLock { requests in
            if requests[root] == request { requests[root] = nil }
        }
    }

    fileprivate func refreshList(from source: (any ThoughtSource)?, request: UUID) async throws -> [ThoughtSummary] {
        defer { finishListRequest(request) }
        let list: [ThoughtSummary]
        do {
            guard let source else { throw DarvisError.unpaired }
            list = try await source.thoughtList()
        } catch {
            guard Self.listRequests.withLock({ $0[root] == request }) else { throw CancellationError() }
            throw error
        }
        let data = try Self.encoder.encode(list)
        let ids = Set(list.map(\.id))
        try Self.listRequests.withLock { requests in
            try Task.checkCancellation()
            guard requests[root] == request else { throw CancellationError() }
            try rememberSupport()
            try write(data, to: root.appendingPathComponent(Self.listName))
            prune(keeping: ids)
        }
        return list
    }

    public func savedList() -> [ThoughtSummary] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(Self.listName)) else { return [] }
        return (try? Self.decoder.decode([ThoughtSummary].self, from: data)) ?? []
    }

    public func cached(_ id: UUID) -> (record: ThoughtRecord, folder: URL, hash: String)? {
        let folder = folder(id)
        let stampURL = folder.appendingPathComponent(Self.stampName)
        let recordURL = folder.appendingPathComponent(ThoughtStore.recordName)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let stampVals = try? stampURL.resourceValues(forKeys: keys)
        let recordVals = try? recordURL.resourceValues(forKeys: keys)
        if let entry = Self.memoryCache.withLock({ $0[folder] }),
           stampVals != nil, recordVals != nil,
           entry.stampMtime == stampVals?.contentModificationDate,
           entry.recordMtime == recordVals?.contentModificationDate,
           entry.recordSize == recordVals?.fileSize,
           entry.record.id == id {
            return (entry.record, folder, entry.hash)
        }
        guard let stamp = try? Data(contentsOf: stampURL),
              let hash = try? Self.decoder.decode(Stamp.self, from: stamp).hash,
              let data = try? Data(contentsOf: recordURL),
              ThoughtFiles.hash(data) == hash, let record = try? Self.decoder.decode(ThoughtRecord.self, from: data), record.id == id else {
            Self.memoryCache.withLock { $0[folder] = nil }
            return nil
        }
        let entry = CachedRecordEntry(stampMtime: stampVals?.contentModificationDate,
                                      recordMtime: recordVals?.contentModificationDate,
                                      recordSize: recordVals?.fileSize,
                                      record: record, hash: hash)
        Self.memoryCache.withLock {
            if $0.count > 128 { $0.removeAll(keepingCapacity: true) }
            $0[folder] = entry
        }
        return (record, folder, hash)
    }

    public func download(_ summary: ThoughtSummary, from source: any ThoughtSource,
                         progress: @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let final = folder(summary.id)
        if cached(summary.id)?.hash == summary.hash { return final }
        try prepare()
        for _ in 0..<3 {
            let incoming = root.appendingPathComponent("\(Self.incomingPrefix)\(summary.id.uuidString)-\(UUID().uuidString)", isDirectory: true)
            Self.activeTransfers.withLock { $0[incoming] = summary.id }
            defer {
                try? FileManager.default.removeItem(at: incoming)
                Self.activeTransfers.withLock { $0[incoming] = nil }
            }
            try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: false, attributes: Self.protection)
            do {
                let recordURL = incoming.appendingPathComponent(ThoughtStore.recordName)
                let version = try await fetch(source, id: summary.id, name: ThoughtStore.recordName, expect: nil, to: recordURL)
                let data = try Data(contentsOf: recordURL)
                guard ThoughtFiles.hash(data) == version else { throw Changed() }
                let record = try Self.decoder.decode(ThoughtRecord.self, from: data)
                guard record.id == summary.id else { throw DarvisError.invalidRequest }
                let totalSteps = Double(record.segments.count + 1)
                progress(1 / totalSteps)
                for name in record.segments {
                    guard ThoughtFiles.isSafePieceName(name, record: record) else { throw DarvisError.invalidRequest }
                }
                if !record.segments.isEmpty {
                    let segments = record.segments
                    let maxConcurrent = source is RemoteClient ? min(4, segments.count) : 1
                    if maxConcurrent > 1 {
                        try await withThrowingTaskGroup(of: Void.self) { group in
                            var nextIndex = 0
                            var completed = 0
                            for _ in 0..<maxConcurrent {
                                let name = segments[nextIndex]; nextIndex += 1
                                let dest = incoming.appendingPathComponent(name)
                                group.addTask {
                                    _ = try await self.fetch(source, id: summary.id, name: name, expect: version, to: dest)
                                }
                            }
                            while try await group.next() != nil {
                                completed += 1
                                progress(Double(completed + 1) / totalSteps)
                                if nextIndex < segments.count {
                                    let name = segments[nextIndex]; nextIndex += 1
                                    let dest = incoming.appendingPathComponent(name)
                                    group.addTask {
                                        _ = try await self.fetch(source, id: summary.id, name: name, expect: version, to: dest)
                                    }
                                }
                            }
                        }
                    } else {
                        for (index, name) in segments.enumerated() {
                            _ = try await fetch(source, id: summary.id, name: name, expect: version, to: incoming.appendingPathComponent(name))
                            progress(Double(index + 2) / totalSteps)
                        }
                    }
                }
                try write(try Self.encoder.encode(Stamp(hash: version)), to: incoming.appendingPathComponent(Self.stampName))
                if FileManager.default.fileExists(atPath: final.path) {
                    _ = try FileManager.default.replaceItemAt(final, withItemAt: incoming)
                } else {
                    try FileManager.default.moveItem(at: incoming, to: final)
                }
                Self.memoryCache.withLock { $0[final] = nil }
                excludeFromBackup(final)
                return final
            } catch is Changed {
                continue
            }
        }
        throw DarvisError.transport(Self.changedTooOften)
    }

    private struct Stamp: Codable { var hash: String }
    private struct Changed: Error {}

    private func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    private func fetch(_ source: any ThoughtSource, id: UUID, name: String, expect: String?, to url: URL) async throws -> String {
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: Self.protection) else { throw DarvisError.invalidRequest }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var version = expect
        var total: Int?
        var offset = 0
        while true {
            try Task.checkCancellation()
            let part = try await source.thoughtRead(id: id, name: name, offset: offset)
            if let version, part.version != version { throw Changed() }
            if let total, part.total != total { throw Changed() }
            guard part.total <= Self.fileCap else { throw DarvisError.invalidRequest }
            version = part.version
            total = part.total
            try handle.write(contentsOf: part.data)
            offset += part.data.count
            if offset >= part.total { return part.version }
            guard !part.data.isEmpty else { throw DarvisError.invalidRequest }
        }
    }

    public func removeAll() {
        Self.listRequests.withLock { requests in
            requests[root] = nil
            try? FileManager.default.removeItem(at: root)
        }
        let prefix = root.path
        Self.memoryCache.withLock { cache in
            cache = cache.filter { !$0.key.path.hasPrefix(prefix) }
        }
    }

    private func prune(keeping ids: Set<UUID>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names {
            let directory = root.appendingPathComponent(name, isDirectory: true)
            if let downloading = Self.activeTransfers.withLock({ $0[directory] }), ids.contains(downloading) { continue }
            if name.hasPrefix(Self.incomingPrefix) || UUID(uuidString: name).map({ !ids.contains($0) }) == true {
                try? FileManager.default.removeItem(at: directory)
                Self.memoryCache.withLock { $0[directory] = nil }
            }
        }
    }

    private func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: Self.protection)
        excludeFromBackup(root.deletingLastPathComponent())
        excludeFromBackup(root)
    }

    private func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    private func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }

    private static var protection: [FileAttributeKey: Any]? {
        #if os(iOS)
        [.protectionKey: FileProtectionType.complete]
        #else
        nil
        #endif
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

@MainActor @Observable
public final class PhoneThoughts {
    public private(set) var summaries: [ThoughtSummary] = []
    public private(set) var supports = false
    public private(set) var notice: String?
    public private(set) var isLoading = false
    public var path: [UUID] = []

    @ObservationIgnored private var computer: UUID?
    @ObservationIgnored private var cache: PhoneThoughtCache?
    @ObservationIgnored private var source: (any ThoughtSource)?
    @ObservationIgnored private var memos: [UUID: PhoneThoughtMemo] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var listRequest: UUID?
    @ObservationIgnored private var seenDone: Set<UUID>?
    @ObservationIgnored public var onListed: (@MainActor (_ list: [ThoughtSummary], _ fresh: [ThoughtSummary]) -> Void)?

    public static let offlineNotice = "Mac 연결 없음 · 받아 둔 메모만 표시"
    public static let offlineEmpty = "Mac 연결 없음"

    public init() {}

    public func attach(computer: UUID?, source: (any ThoughtSource)?, base: URL = DarvisProfile.supportDirectory) {
        if computer == self.computer, computer != nil {
            self.source = source
            return
        }
        generation += 1
        if let listRequest { cache?.finishListRequest(listRequest) }
        listRequest = nil
        isLoading = false
        memos.values.forEach { $0.stop() }
        memos = [:]
        path = []
        notice = nil
        self.computer = computer
        self.source = source
        seenDone = nil
        cache = computer.map { PhoneThoughtCache(base: base, computer: $0) }
        supports = cache?.remembersSupport ?? false
        summaries = cache?.savedList() ?? []
        Task { await checkSupport() }
    }

    public func checkSupport() async {
        guard let source, let cache else { return }
        let attempt = generation
        guard (try? await source.thoughtSupport()) == true, attempt == generation else { return }
        supports = true
        try? cache.rememberSupport()
    }

    public func refresh() async {
        guard let cache, !Task.isCancelled else { return }
        let request = cache.beginListRequest()
        listRequest = request
        isLoading = true
        defer {
            if listRequest == request {
                listRequest = nil
                isLoading = false
            }
        }
        do {
            let list = try await cache.refreshList(from: source, request: request)
            guard listRequest == request else { return }
            summaries = list
            supports = true
            notice = nil
            let (fresh, seen) = Self.newlyDone(seen: seenDone, list: list)
            seenDone = seen
            onListed?(list, fresh)
        } catch is CancellationError {
            return
        } catch {
            guard listRequest == request, !Task.isCancelled else { return }
            summaries = cache.savedList()
            notice = summaries.isEmpty ? Self.offlineEmpty : Self.offlineNotice
        }
    }

    public func summary(_ id: UUID) -> ThoughtSummary? { summaries.first { $0.id == id } }

    public static func newlyDone(seen: Set<UUID>?, list: [ThoughtSummary]) -> (fresh: [ThoughtSummary], seen: Set<UUID>) {
        let done = list.filter { $0.status == .done }
        guard let seen else { return ([], Set(done.map(\.id))) }
        return (done.filter { !seen.contains($0.id) }, seen.union(done.map(\.id)))
    }

    public func cardRecord(_ summary: ThoughtSummary) async -> ThoughtRecord? {
        guard let cache else { return nil }
        if let source { _ = try? await cache.download(summary, from: source) }
        guard let copy = cache.cached(summary.id), copy.hash == summary.hash else { return nil }
        return copy.record
    }

    public func memo(_ id: UUID) -> PhoneThoughtMemo? {
        guard let summary = summary(id) else { return memos[id] }
        if let existing = memos[id], existing.summary.hash == summary.hash { return existing }
        guard let cache else { return memos[id] }
        memos[id]?.stop()
        let made = PhoneThoughtMemo(summary: summary, cache: cache, source: source)
        memos[id] = made
        return made
    }

    public func close() {
        memos.values.forEach { $0.stop() }
        path = []
    }

    #if targetEnvironment(simulator)
    public func showPreview() {
        generation += 1
        let preview = PhoneThoughtMemo.preview()
        summaries = [preview.summary] + PhoneThoughtMemo.previewOlder
        memos = [preview.summary.id: preview]
        supports = true
        notice = nil
    }
    #endif
}

@MainActor @Observable
public final class PhoneThoughtMemo {
    public enum Phase: Equatable { case loading(Double), ready, failed(String) }

    public let summary: ThoughtSummary
    public private(set) var phase: Phase = .loading(0)
    public private(set) var record: ThoughtRecord?
    public private(set) var timeline: ThoughtTimeline?
    public private(set) var player: ThoughtPlayer?
    public private(set) var playable = false
    public private(set) var notice: String?
    public private(set) var previewIndex: Int?

    @ObservationIgnored private let cache: PhoneThoughtCache?
    @ObservationIgnored private let source: (any ThoughtSource)?
    @ObservationIgnored private var loading = false

    public static let staleNotice = "새 버전 받기 실패 · 받아 둔 메모 표시"
    public static let failedNotice = "메모 받기 실패 · Mac 연결 확인"
    public static let recordingNotice = "Mac에서 녹음 중"

    init(summary: ThoughtSummary, cache: PhoneThoughtCache?, source: (any ThoughtSource)?) {
        self.summary = summary; self.cache = cache; self.source = source
    }

    public var currentIndex: Int? { player?.currentIndex ?? previewIndex }

    public func load() async {
        guard record == nil || notice == Self.staleNotice, !loading, let cache else { return }
        if summary.status == .recording { phase = .failed(Self.recordingNotice); return }
        loading = true
        defer { loading = false }
        let saved = cache.cached(summary.id)
        if let saved, saved.hash == summary.hash { show(saved.record, folder: saved.folder); return }
        guard let source else {
            if let saved { notice = Self.staleNotice; show(saved.record, folder: saved.folder) } else { phase = .failed(Self.failedNotice) }
            return
        }
        do {
            let folder = try await cache.download(summary, from: source) { value in
                Task { @MainActor [weak self] in if case .loading = self?.phase { self?.phase = .loading(value) } }
            }
            guard let copy = cache.cached(summary.id) else { throw DarvisError.invalidRequest }
            notice = nil
            show(copy.record, folder: folder)
        } catch {
            if let saved = cache.cached(summary.id) { notice = Self.staleNotice; show(saved.record, folder: saved.folder) }
            else { phase = .failed(Self.failedNotice) }
        }
    }

    public func togglePlay() { player?.toggle() }

    public func tapWord(_ index: Int) {
        guard let timeline, timeline.words.indices.contains(index) else { return }
        player?.seek(to: timeline.start(of: index))
    }

    public func pause() { if player?.isPlaying == true { player?.pause() } }
    public func stop() { player?.stop() }

    private func show(_ record: ThoughtRecord, folder: URL) {
        if record != self.record { player?.stop() } else if player != nil { phase = .ready; return }
        let durations = ThoughtFiles.lengths(record, folder: folder, measure: ThoughtPieceAudio.duration)
        self.record = record
        timeline = ThoughtTimeline(record: record, durations: durations)
        playable = ThoughtFiles.isPlayable(record, durations: durations)
        player = playable ? ThoughtPlayer(record: record, folder: folder, durations: durations) : nil
        phase = .ready
    }

    #if targetEnvironment(simulator)
    static func preview() -> PhoneThoughtMemo {
        var record = ThoughtRecord(startedAt: Date().addingTimeInterval(-3_600)) // pattern-ok:
        let words = "오늘은 생각 녹음에서 단어 하나하나가 소리에 맞춰 밝게 표시되는지 확인합니다".split(separator: " ")
        record.segments = ["segment-000.caf"]
        record.segmentDurations = [9.5]
        record.duration = 9.5
        record.segmentTexts = [words.joined(separator: " ")]
        record.segmentWords = [words.enumerated().map { ThoughtWord(text: String($0.element), start: Double($0.offset) * 0.9, end: Double($0.offset) * 0.9 + 0.7) }]
        record.transcript = record.segmentTexts.first ?? nil
        record.organized = ThoughtOrganized(echo: "", memos: [ThoughtMemo(title: "폰에서 메모 듣기", body: "단어가 소리에 맞춰 밝아지는지 본다.", tag: "tech")])
        record.status = .done
        let summary = ThoughtSummary(id: record.id, title: "폰에서 메모 듣기", startedAt: record.startedAt, duration: 9.5, status: .done, playable: true, hash: "preview")
        let memo = PhoneThoughtMemo(summary: summary, cache: nil, source: nil)
        memo.record = record
        memo.timeline = ThoughtTimeline(record: record, durations: [9.5])
        memo.playable = true
        memo.previewIndex = 4
        memo.phase = .ready
        return memo
    }

    static let previewOlder: [ThoughtSummary] = [
        ThoughtSummary(id: UUID(), title: "주간 계획 생각", startedAt: Date().addingTimeInterval(-86_400), duration: 312, status: .done, playable: true, hash: "a"), // pattern-ok:
        ThoughtSummary(id: UUID(), title: nil, startedAt: Date().addingTimeInterval(-2 * 86_400), duration: 95, status: .organizeFailed, playable: true, hash: "b") // pattern-ok:
    ]
    #endif
}
