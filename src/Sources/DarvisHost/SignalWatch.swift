import Foundation
import DarvisCore

public actor SignalWatch {
    public static let enabledKey = "darvis.signalWatch.enabled"
    public static let enabledSetting = Setting(enabledKey, default: true)
    public static let window: TimeInterval = 24 * 3600
    public static let threshold = 2
    public static let shownTasks = 10

    public struct Board: Sendable {
        public let cards: @Sendable () async throws -> [DasksCard]
        public let create: @Sendable (DasksDraft) async throws -> DasksCreated
        public init(cards: @escaping @Sendable () async throws -> [DasksCard], create: @escaping @Sendable (DasksDraft) async throws -> DasksCreated) {
            self.cards = cards; self.create = create
        }
        public static func client(_ make: @escaping @Sendable () -> DasksBoardClient) -> Board {
            let box = ClientBox(make)
            return Board(cards: { try await box.client.cards() }, create: { draft in
                let client = box.client
                guard await client.hasPassphrase else { throw DasksBoardError.notLoggedIn }
                return try await client.create(draft)
            })
        }
    }

    public typealias Traces = @Sendable () -> URL?

    public enum Outcome: Sendable, Equatable {
        case off, busy, nothing, stateUnreadable
        case stopped(filed: [String])
        case done(filed: [String], skipped: [String], known: [String])
    }

    private let store: SignalWatchStore
    private let tasks: @Sendable () async -> [TaskRecord]?
    private let traces: Traces
    private let board: Board
    private let enabled: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    private var lastHour: Date?
    private var running = false
    private var loop: Task<Void, Never>?

    public init(store: SignalWatchStore, tasks: @escaping @Sendable () async -> [TaskRecord]?, traces: @escaping Traces, board: Board,
                enabled: @escaping @Sendable () -> Bool = { SignalWatch.enabledSetting.value() }, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store; self.tasks = tasks; self.traces = traces; self.board = board; self.enabled = enabled; self.now = now
    }

    public func start(every interval: Duration = .seconds(60)) {
        guard loop == nil else { return }
        loop = Task {
            while !Task.isCancelled {
                await self.tick()
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func tick() async {
        let hour = Calendar.current.dateInterval(of: .hour, for: now())?.start ?? now()
        guard lastHour != hour else { return }
        lastHour = hour
        _ = await pass()
    }

    public func pass() async -> Outcome {
        guard enabled() else { return .off }
        guard !running else { return .busy }
        running = true
        defer { running = false }
        guard let state = await store.state() else { return .stateUnreadable }
        let at = now()
        var groups = SignalGroups.taskGroups(await tasks() ?? [], now: at)
        if let folder = traces() { groups += SignalGroups.traceGroups(folder: folder, now: at) }
        let due = groups.filter { $0.taskIDs.count >= Self.threshold && state.fingerprints[$0.fingerprint] == nil }
        guard !due.isEmpty else { return .nothing }

        let cards: [DasksCard]
        do { cards = try await board.cards() } catch { return .stopped(filed: []) }
        let onBoard = Set(cards.filter { $0.id.hasPrefix("darvis.") }.flatMap { card in
            (card.body ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("signal: ") }
        })
        var filed: [String] = [], skipped: [String] = [], known: [String] = []
        for group in due {
            if onBoard.contains(group.signalLine) {
                known.append(group.fingerprint)
                guard await store.mark(group.fingerprint, .board, at: at) else { return .stopped(filed: filed) }
                continue
            }
            guard let draft = group.draft() else {
                skipped.append(group.fingerprint)
                guard await store.mark(group.fingerprint, .skipped, at: at) else { return .stopped(filed: filed) }
                continue
            }
            guard enabled() else { return .stopped(filed: filed) }
            do { _ = try await board.create(draft) } catch { return .stopped(filed: filed) }
            filed.append(group.fingerprint)
            guard await store.mark(group.fingerprint, .filed, at: at) else { return .stopped(filed: filed) }
        }
        return .done(filed: filed, skipped: skipped, known: known)
    }
}

private final class ClientBox: @unchecked Sendable {
    private let make: @Sendable () -> DasksBoardClient
    private let lock = NSLock()
    private var made: DasksBoardClient?
    init(_ make: @escaping @Sendable () -> DasksBoardClient) { self.make = make }
    var client: DasksBoardClient {
        lock.withLock {
            if let made, made.board == DasksBoardClient.savedBoard() { return made }
            let c = make(); made = c; return c
        }
    }
}

public struct SignalGroup: Sendable, Equatable {
    public enum Source: Sendable, Equatable { case task(kind: String, line: String), trace(rule: String) }
    public let source: Source
    public let taskIDs: [UUID]
    public let first: Date
    public let last: Date

    public var fingerprint: String {
        switch source {
        case .task(let kind, let line): "darvis-task:" + SignalGroups.digest(kind + "\n" + line)
        case .trace(let rule): "darvis-trace:" + rule
        }
    }
    public var signalLine: String { "signal: " + fingerprint }

    public func draft() -> DasksDraft? {
        let ids = taskIDs.prefix(SignalWatch.shownTasks).map(\.uuidString).joined(separator: ", ")
        let more = taskIDs.count > SignalWatch.shownTasks ? " 외 \(taskIDs.count - SignalWatch.shownTasks)개" : ""
        let span = "\(SignalGroups.stamp(first)) ~ \(SignalGroups.stamp(last))"
        let title: String, lines: [String]
        switch source {
        case .task(let kind, let line):
            title = "Darvis 반복 실패: \(kind) 작업"
            lines = ["Darvis가 24시간 안에 같은 실패를 작업 \(taskIDs.count)개에서 봤어요.", "작업 종류: \(kind)", "오류(정리한 첫 줄): \(line)"]
        case .trace(let rule):
            title = "Darvis 실행 기록 규칙 위반: \(rule)"
            lines = ["Darvis가 24시간 안에 실행 기록 규칙 \(rule) 위반을 작업 \(taskIDs.count)개에서 봤어요.", "규칙: \(rule)"]
        }
        let body = (lines + ["기간: \(span)", "작업: \(ids)\(more)", "", signalLine]).joined(separator: "\n")
        return try? DasksDraft(project: "darvis", title: title, body: body)
    }
}

public enum SignalGroups {
    public static let lineLimit = 160

    public static func taskGroups(_ records: [TaskRecord], now: Date) -> [SignalGroup] {
        var byKey: [String: (kind: String, line: String, tasks: [UUID: Date])] = [:]
        for record in records where record.status == .failed {
            let at = record.updatedAt
            guard at > now.addingTimeInterval(-SignalWatch.window), at <= now else { continue }
            let kind = record.kind.rawValue
            let line = normalize(record.error)
            let key = kind + "\n" + line
            byKey[key, default: (kind, line, [:])].tasks[record.id] = at
        }
        return byKey.keys.sorted().compactMap { key in
            guard let entry = byKey[key], let first = entry.tasks.values.min(), let last = entry.tasks.values.max() else { return nil }
            let ids = entry.tasks.sorted { ($0.value, $0.key.uuidString) < ($1.value, $1.key.uuidString) }.map(\.key)
            return SignalGroup(source: .task(kind: entry.kind, line: entry.line), taskIDs: ids, first: first, last: last)
        }
    }

    public static func traceGroups(folder: URL, now: Date) -> [SignalGroup] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        var byRule: [String: [UUID: Date]] = [:]
        for file in files where file.pathExtension == "jsonl" {
            guard let task = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let at = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  at > now.addingTimeInterval(-SignalWatch.window),
                  let read = try? TraceRecorder.read(file) else { continue }
            for violation in TraceCheck.check(read.events) where read.events.indices.contains(violation.index) {
                let when = read.events[violation.index].time
                guard when > now.addingTimeInterval(-SignalWatch.window) else { continue }
                let rule = violation.rule.rawValue
                if let seen = byRule[rule]?[task], seen >= when { continue }
                byRule[rule, default: [:]][task] = when
            }
        }
        return byRule.keys.sorted().compactMap { rule in
            guard let tasks = byRule[rule], let first = tasks.values.min(), let last = tasks.values.max() else { return nil }
            let ids = tasks.sorted { ($0.value, $0.key.uuidString) < ($1.value, $1.key.uuidString) }.map(\.key)
            return SignalGroup(source: .trace(rule: rule), taskIDs: ids, first: first, last: last)
        }
    }

    public static func normalize(_ error: String?) -> String {
        let firstLine = (error ?? "").components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        var line = firstLine
        for marker in [" (마지막 로그:", "(마지막 로그:", " · 로그:", " stderr:", " — log:", " | log:"] {
            if let range = line.range(of: marker) { line = String(line[..<range.lowerBound]) }
        }
        let rules: [(String, String)] = [
            (#""[^"]*"|“[^”]*”|‘[^’]*’|'[^']*'|`[^`]*`|«[^»]*»"#, "<글>"),
            (#"[a-zA-Z][a-zA-Z0-9+.-]*://\S+"#, "<url>"),
            (#"(?:~|\.{1,2})?/\S+|[\w.()-]+/\S+"#, "<경로>"),
            (#"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b"#, "<id>"),
            (SecretText.keyPrefixPattern, "<키>"),
            (#"\b[A-Za-z0-9_\-+/=]{24,}\b"#, "<키>"),
            (#"\b[0-9a-fA-F]{7,}\b"#, "<hex>"),
            (#"\d+(?:[.,:]\d+)*"#, "<n>"),
        ]
        for (pattern, placeholder) in rules {
            line = line.replacingOccurrences(of: pattern, with: placeholder, options: .regularExpression)
        }
        line = line.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return "(오류 문구 없음)" }
        return line.count > lineLimit ? String(line.prefix(lineLimit)) : line
    }

    public static func digest(_ text: String) -> String {
        String(Data(text.utf8).sha256Hex.prefix(12))
    }

    static func stamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }
}

public actor SignalWatchStore {
    public enum Mark: String, Codable, Sendable { case filed, board, skipped }
    public struct State: Codable, Sendable, Equatable {
        public struct Entry: Codable, Sendable, Equatable { public var mark: Mark; public var at: Date }
        public var fingerprints: [String: Entry] = [:]
    }
    static let maxEntries = 2_000

    public nonisolated let file: URL
    private var current: State?

    public init(directory: URL) {
        file = directory.appendingPathComponent("signal-watch.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        switch StoreFileRead.read(file) {
        case .missing: current = State()
        case .unreadable: current = nil
        case .read(let data): current = try? JSONDecoder.routines.decode(State.self, from: data)
        }
    }

    public func state() -> State? { current }

    func mark(_ fingerprint: String, _ mark: Mark, at: Date) -> Bool {
        guard var next = current else { return false }
        next.fingerprints[fingerprint] = .init(mark: mark, at: at)
        if next.fingerprints.count > Self.maxEntries {
            for key in next.fingerprints.sorted(by: { $0.value.at < $1.value.at }).prefix(next.fingerprints.count - Self.maxEntries).map(\.key) {
                next.fingerprints[key] = nil
            }
        }
        do {
            try ProtectedFile.replace(file, with: try JSONEncoder.routines.encode(next), protectionClass: ProtectedFile.untilFirstUnlock)
        } catch { return false }
        current = next
        return true
    }
}
