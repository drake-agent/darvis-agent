import Foundation

public struct RoutineState: Codable, Sendable, Equatable {
    public var routines: [Routine]
    public var runs: [RoutineRun]
    public var macTriggers: MacTriggerState?
    public init(routines: [Routine] = [], runs: [RoutineRun] = [], macTriggers: MacTriggerState? = nil) {
        self.routines = routines; self.runs = runs; self.macTriggers = macTriggers
    }
}

public enum RoutineStoreHealth: Sendable, Equatable {
    case ok
    case blocked
    case damaged

    public var message: String? {
        switch self {
        case .ok: nil
        case .blocked: RoutineStoreError.blocked.errorDescription
        case .damaged: RoutineStoreError.damaged.errorDescription
        }
    }
}

public enum RoutineStoreError: Error, LocalizedError, Equatable {
    case saveFailed, blocked, damaged, full
    public var errorDescription: String? {
        switch self {
        case .saveFailed: "루틴을 저장하지 못했어요. 바뀐 것은 없어요."
        case .blocked: "루틴 기록을 저장하지 못해 루틴이 멈췄어요. 앱을 다시 시작하세요."
        case .damaged: "루틴 파일(routines.json)이 손상되어 열지 않았어요. 파일을 옮긴 뒤 앱을 다시 시작하세요."
        case .full: "루틴은 \(RoutineStore.maxRoutines)개까지 만들 수 있어요. 안 쓰는 루틴을 지운 뒤 다시 만들어 주세요."
        }
    }
}

public extension JSONEncoder {
    static var routines: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

public extension JSONDecoder {
    static var routines: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

public actor RoutineStore {
    public static let maxRoutines = 50
    public static let maxRunsPerRoutine = 50
    public static let maxRuns = 1_000
    static let maxBytes = 4_000_000

    public typealias Writer = @Sendable (Data, URL) throws -> Void

    public nonisolated let file: URL
    private let writer: Writer
    private var current: RoutineState
    private var status: RoutineStoreHealth
    private var protected: Set<UUID> = []

    public init(directory: URL, writer: Writer? = nil) {
        file = directory.appendingPathComponent("routines.json")
        self.writer = writer ?? { data, url in try ProtectedFile.replace(url, with: data, protectionClass: ProtectedFile.untilFirstUnlock) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            current = RoutineState(); status = .blocked; return
        }
        let data: Data
        switch StoreFileRead.read(file) {
        case .missing: current = RoutineState(); status = .ok; return
        case .unreadable: current = RoutineState(); status = .damaged; return
        case .read(let bytes): data = bytes
        }
        guard data.count <= Self.maxBytes,
              let decoded = try? JSONDecoder.routines.decode(RoutineState.self, from: data),
              Set(decoded.routines.map(\.id)).count == decoded.routines.count, Set(decoded.runs.map(\.id)).count == decoded.runs.count else {
            current = RoutineState(); status = .damaged; return
        }
        current = decoded; status = .ok
    }

    public func state() -> RoutineState { current }
    public func health() -> RoutineStoreHealth { status }

    @discardableResult
    public func apply<T: Sendable>(protecting: UUID? = nil, releasing: UUID? = nil, keepOnFailure: Bool = false,
                                   _ change: @Sendable (inout RoutineState) throws -> T) throws -> T {
        var next = current
        let result = try change(&next)
        var guarded = protected
        if let protecting { guarded.insert(protecting) }
        if let releasing { guarded.remove(releasing) }
        Self.trim(&next, protected: guarded)
        switch status {
        case .damaged:
            throw RoutineStoreError.damaged
        case .blocked:
            if keepOnFailure { current = next; protected = guarded }
            throw RoutineStoreError.blocked
        case .ok:
            break
        }
        guard next.routines.count <= Self.maxRoutines || next.routines.count <= current.routines.count else { throw RoutineStoreError.full }
        do {
            try writer(try JSONEncoder.routines.encode(next), file)
        } catch {
            status = .blocked
            if keepOnFailure { current = next; protected = guarded }
            throw RoutineStoreError.saveFailed
        }
        current = next
        protected = guarded
        return result
    }

    static func trim(_ state: inout RoutineState, protected: Set<UUID>) {
        var drop: Set<UUID> = []
        let evictable = state.runs.filter { !protected.contains($0.id) }.sorted { $0.startedAt < $1.startedAt }
        let perRoutine = Dictionary(grouping: state.runs, by: \.routineID).mapValues(\.count)
        var excess = perRoutine.mapValues { max(0, $0 - maxRunsPerRoutine) }
        for run in evictable where (excess[run.routineID] ?? 0) > 0 {
            drop.insert(run.id); excess[run.routineID]! -= 1
        }
        var finished = state.runs.filter { !protected.contains($0.id) && !drop.contains($0.id) }.count
        for run in evictable where finished > maxRuns && !drop.contains(run.id) {
            drop.insert(run.id); finished -= 1
        }
        if !drop.isEmpty { state.runs.removeAll { drop.contains($0.id) } }
    }
}
