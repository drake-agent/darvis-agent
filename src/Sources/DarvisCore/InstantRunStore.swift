import Foundation

public actor InstantRunStore {
    public static let maxStoredRuns = 100
    private let file: URL
    private var runs: [InstantRun] = []
    private let unreadableAtLaunch: Bool

    public init(file: URL) {
        self.file = file
        switch StoreFileRead.read(file) {
        case .missing:
            self.unreadableAtLaunch = false
        case .read(let bytes):
            if var decoded = try? Self.decoder.decode([InstantRun].self, from: bytes) {
                let recovered = Self.recoverStaleRunningTasks(&decoded)
                self.runs = decoded
                self.unreadableAtLaunch = false
                if recovered, let data = try? Self.encoder.encode(decoded) {
                    do {
                        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try ProtectedFile.replace(file, with: data, permissions: 0o600)
                    } catch {
                    }
                }
            } else {
                self.unreadableAtLaunch = true
            }
        case .unreadable:
            self.unreadableAtLaunch = true
        }
    }

    private static var encoder: JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        return enc
    }

    private static var decoder: JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    public static func hasRetainedState(_ run: InstantRun) -> Bool {
        if !run.state.isTerminal { return true }
        guard run.state != .discarded else { return false }
        return run.tasks.contains { task in
            (task.latestDispatch?.sessionID?.isEmpty == false)
                || task.dispatches.contains { $0.workspaceOwned }
        }
    }

    private static func recoverStaleRunningTasks(_ runs: inout [InstantRun]) -> Bool {
        var changed = false
        let now = Date()
        for rIdx in runs.indices {
            var runChanged = false
            for tIdx in runs[rIdx].tasks.indices where runs[rIdx].tasks[tIdx].status == .running {
                let activeID = runs[rIdx].tasks[tIdx].activeDispatchID
                runs[rIdx].tasks[tIdx].status = .failed
                runs[rIdx].tasks[tIdx].activeDispatchID = nil
                let report = InstantReport(outcome: .failed, summary: "앱이 다시 시작되어 중단됨", recordedAt: now)
                if let activeID,
                   let dIdx = runs[rIdx].tasks[tIdx].dispatches.firstIndex(where: { $0.id == activeID }) {
                    runs[rIdx].tasks[tIdx].dispatches[dIdx].finishedAt = now
                    runs[rIdx].tasks[tIdx].dispatches[dIdx].report = report
                }
                let descendants = InstantDAG.descendantTaskIDs(of: runs[rIdx].tasks[tIdx].id, in: runs[rIdx])
                for cIdx in runs[rIdx].tasks.indices where descendants.contains(runs[rIdx].tasks[cIdx].id) {
                    if !runs[rIdx].tasks[cIdx].status.isTerminal && runs[rIdx].tasks[cIdx].status != .hibernated {
                        runs[rIdx].tasks[cIdx].status = .cancelled
                        runs[rIdx].tasks[cIdx].activeDispatchID = nil
                    }
                }
                runChanged = true
            }
            if runChanged {
                while true {
                    let blocked = InstantDAG.tasksBlockedByFailedDependency(in: runs[rIdx])
                    guard !blocked.isEmpty else { break }
                    let blockedSet = Set(blocked)
                    for tIdx in runs[rIdx].tasks.indices where blockedSet.contains(runs[rIdx].tasks[tIdx].id) {
                        runs[rIdx].tasks[tIdx].status = .cancelled
                    }
                }
                if runs[rIdx].state == .active {
                    let statuses = runs[rIdx].tasks.map(\.status)
                    let hasLive = statuses.contains { $0 == .pending || $0 == .ready || $0 == .running || $0 == .waiting }
                    if !hasLive {
                        runs[rIdx].state = statuses.contains(.failed) ? .failed : .cancelled
                    }
                }
                runs[rIdx].updatedAt = now
                changed = true
            }
        }
        return changed
    }

    public func all() -> [InstantRun] { runs }

    public func run(_ id: UUID) -> InstantRun? {
        runs.first { $0.id == id }
    }

    public func insert(_ run: InstantRun) throws -> InstantRun {
        guard !unreadableAtLaunch else {
            throw DarvisError.transport("기존 즉시 실행 파일을 읽지 못해 덮어쓰지 않았어요.") // copy:prompt
        }
        var next = runs
        next.removeAll { $0.id == run.id }
        let retainedCount = next.filter(Self.hasRetainedState).count
        if retainedCount >= Self.maxStoredRuns {
            throw InstantRunError.runCapacityReached(Self.maxStoredRuns)
        }
        next.insert(run, at: 0)
        next = Self.pruned(next)
        try persist(next)
        return run
    }

    public func mutate<R: Sendable>(_ id: UUID, _ body: (inout InstantRun) throws -> R) throws -> (InstantRun, R) {
        guard !unreadableAtLaunch else {
            throw DarvisError.transport("기존 즉시 실행 파일을 읽지 못해 덮어쓰지 않았어요.") // copy:prompt
        }
        guard let idx = runs.firstIndex(where: { $0.id == id }) else {
            throw InstantRunError.runNotFound(id)
        }
        var copy = runs[idx]
        let output = try body(&copy)
        var next = runs
        next[idx] = copy
        next = Self.pruned(next)
        try persist(next)
        return (copy, output)
    }

    public func mutate(_ id: UUID, _ body: (inout InstantRun) throws -> Void) throws -> InstantRun {
        let (updated, _) = try mutate(id) { run -> Bool in
            try body(&run)
            return true
        }
        return updated
    }

    public func save(_ run: InstantRun) throws {
        guard !unreadableAtLaunch else {
            throw DarvisError.transport("기존 즉시 실행 파일을 읽지 못해 덮어쓰지 않았어요.") // copy:prompt
        }
        var next = runs
        if let idx = next.firstIndex(where: { $0.id == run.id }) {
            next[idx] = run
        } else {
            let retainedCount = next.filter(Self.hasRetainedState).count
            if retainedCount >= Self.maxStoredRuns {
                throw InstantRunError.runCapacityReached(Self.maxStoredRuns)
            }
            next.insert(run, at: 0)
        }
        next = Self.pruned(next)
        try persist(next)
    }

    public func delete(_ id: UUID) throws {
        guard !unreadableAtLaunch else {
            throw DarvisError.transport("기존 즉시 실행 파일을 읽지 못해 변경하지 않았어요.") // copy:prompt
        }
        var next = runs
        next.removeAll { $0.id == id }
        try persist(next)
    }

    private static func pruned(_ list: [InstantRun]) -> [InstantRun] {
        guard list.count > Self.maxStoredRuns else { return list }
        let retained = list.filter(Self.hasRetainedState)
        let evictable = list.filter { !Self.hasRetainedState($0) }
        let budget = max(0, Self.maxStoredRuns - retained.count)
        let keptEvictableIDs = Set(evictable.prefix(budget).map(\.id))
        return list.filter { Self.hasRetainedState($0) || keptEvictableIDs.contains($0.id) }
    }

    private func persist(_ next: [InstantRun]) throws {
        let data = try Self.encoder.encode(next)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ProtectedFile.replace(file, with: data, permissions: 0o600)
        runs = next
    }
}
