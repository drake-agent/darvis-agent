import Foundation
import os
import DarvisCore

public final class TaskActivityPush: @unchecked Sendable {
    public static let shared = TaskActivityPush()
    public static let limit = 16

    struct Entry {
        var token: String
        var environment: String
        var pairing: String
        var taskID: UUID
        var last: TaskActivity.State
        var at: Date
    }

    public let directory: URL
    private let send: AgentPush.Send
    private let now: @Sendable () -> Date
    private let log: @Sendable (String) -> Void
    private let lock = NSLock()
    private var pairing: String?
    private var entries: [String: Entry] = [:]
    private var ended: [(activity: String, pairing: String, token: String)] = []
    private var lastKeyNote: String?
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let signer: AgentPush

    public init(directory: URL = AgentPush.defaultDirectory(), send: @escaping AgentPush.Send = AgentPush.urlSession,
                now: @escaping @Sendable () -> Date = { Date() }, // pattern-ok:
                signer: AgentPush = .shared,
                log: @escaping @Sendable (String) -> Void = { TaskActivityPush.logger.notice("\($0, privacy: .public)") }) {
        self.directory = directory; self.send = send; self.now = now; self.signer = signer; self.log = log
    }

    public static let logger = Logger(subsystem: "app.darvis", category: "TaskActivityPush")

    public func pairingStarted(_ endpoint: PairingEndpoint, fresh: Bool) {
        let id = AgentPushTokens.pairingID(endpoint)
        lock.withLock {
            pairing = id
            entries = fresh ? [:] : entries.filter { $0.value.pairing == id }
            ended = fresh ? [] : ended.filter { $0.pairing == id }
        }
    }

    public func pairingStopped() {
        lock.withLock { pairing = nil }
    }

    public var currentPairing: String? { lock.withLock { pairing } }

    public func register(_ token: Data, activity: String, taskID: UUID, environment: String, shown: TaskActivity.State,
                         records: [TaskRecord], pairing expected: String? = nil) throws {
        guard (32...200).contains(token.count), AgentPushTokens.environments.contains(environment),
              TaskActivity.validActivityID(activity), shown.isValid else { throw DarvisError.invalidRequest }
        let record = records.first(where: { $0.id == taskID })
        if let record, !TaskActivity.followsKind(record) { throw DarvisError.invalidRequest }
        let at = now()
        let end = try lock.withLock { () -> (entry: Entry, state: TaskActivity.State)? in
            guard let pairing, expected == nil || expected == pairing else { throw DarvisError.invalidRequest }
            let hex = token.hex
            if ended.contains(where: { $0.activity == activity && $0.pairing == pairing && $0.token == hex }) { return nil }
            let entry = Entry(token: hex, environment: environment, pairing: pairing,
                              taskID: taskID, last: shown, at: at)
            if let record, !record.status.isTerminal {
                entries[activity] = entry
                while entries.count > Self.limit, let oldest = entries.min(by: { $0.value.at < $1.value.at })?.key {
                    entries.removeValue(forKey: oldest)
                }
                return nil
            }
            let state: TaskActivity.State
            if let record { state = TaskActivity.state(record) }
            else if let held = entries[activity], held.taskID == taskID { state = held.last }
            else { throw DarvisError.invalidRequest }
            entries.removeValue(forKey: activity)
            markEnded(activity, pairing, hex)
            return record != nil && state == shown ? nil : (entry, state)
        }
        if let end { deliver(activity, end.entry, end.state, end: true) }
    }

    private func markEnded(_ activity: String, _ pairing: String, _ token: String) {
        ended.removeAll { $0.activity == activity && $0.token == token }
        ended.append((activity, pairing, token))
        if ended.count > Self.limit * 4 { ended.removeFirst(ended.count - Self.limit * 4) }
    }

    public var isWatching: Bool { lock.withLock { !entries.isEmpty } }

    public func tasksChanged(_ records: [TaskRecord]) {
        let byID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let due = lock.withLock { () -> [(activity: String, entry: Entry, state: TaskActivity.State, end: Bool)] in
            var due: [(activity: String, entry: Entry, state: TaskActivity.State, end: Bool)] = []
            guard pairing != nil else { return due }
            for (activity, entry) in entries {
                guard entry.pairing == pairing else { entries.removeValue(forKey: activity); continue }
                guard let record = byID[entry.taskID] else {
                    entries.removeValue(forKey: activity)
                    markEnded(activity, entry.pairing, entry.token)
                    due.append((activity, entry, entry.last, true))
                    continue
                }
                let state = TaskActivity.state(record)
                if record.status.isTerminal {
                    entries.removeValue(forKey: activity)
                    markEnded(activity, entry.pairing, entry.token)
                    due.append((activity, entry, state, true))
                } else if state != entry.last {
                    entries[activity]?.last = state
                    due.append((activity, entry, state, false))
                }
            }
            return due
        }
        for item in due { deliver(item.activity, item.entry, item.state, end: item.end) }
    }

    public func watch(every: Duration = .seconds(2), _ list: @escaping @Sendable () async throws -> [TaskRecord]) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.isWatching, let records = try? await list(), !Task.isCancelled { self.tasksChanged(records) }
                do { try await Task.sleep(for: every) } catch { return }
            }
        }
    }

    package static func payload(_ state: TaskActivity.State, end: Bool, at: Date) -> Data {
        var content: [String: Any] = ["label": state.label, "word": state.word, "light": state.light.rawValue]
        if let done = state.done, let total = state.total { content["done"] = done; content["total"] = total }
        var aps: [String: Any] = ["timestamp": Int(at.timeIntervalSince1970), "event": end ? "end" : "update",
                                  "content-state": content]
        if end { aps["dismissal-date"] = Int(at.addingTimeInterval(TaskActivity.dismissAfter).timeIntervalSince1970) }
        return (try? JSONSerialization.data(withJSONObject: ["aps": aps], options: [.sortedKeys])) ?? Data()
    }

    private func deliver(_ activity: String, _ entry: Entry, _ state: TaskActivity.State, end: Bool) {
        let key: AgentPushKey
        switch AgentPushKey.load(directory: directory) {
        case .none:
            lock.withLock { lastKeyNote = nil }
            return
        case .refused(let reason):
            let first = lock.withLock { () -> Bool in
                defer { lastKeyNote = reason }
                return lastKeyNote != reason
            }
            if first { log("task activity push off: \(reason)") }
            return
        case .ready(let loaded):
            lock.withLock { lastKeyNote = nil }
            key = loaded
        }
        guard let bearer = signer.bearer(key) else { log("task activity push failed: token signing"); return }
        let body = Self.payload(state, end: end, at: now())
        let send = send, log = log
        let id = UUID()
        lock.lock()
        defer { lock.unlock() }
        tasks[id] = Task { [weak self] in
            defer { if let self { _ = self.lock.withLock { self.tasks.removeValue(forKey: id) } } }
            guard let self else { return }
            let owned = self.lock.withLock { () -> Bool in
                guard let pairing = self.pairing else {
                    if end {
                        if self.entries[activity] == nil { self.entries[activity] = entry; self.ended.removeAll { $0.activity == activity && $0.token == entry.token } }
                    } else if self.entries[activity]?.token == entry.token {
                        self.entries[activity]?.last = entry.last
                    }
                    return false
                }
                guard pairing == entry.pairing else { self.entries.removeValue(forKey: activity); return false }
                if end { return true }
                guard let current = self.entries[activity], current.token == entry.token, current.pairing == pairing else { return false }
                return true
            }
            guard owned,
                  let url = URL(string: "https://\(AgentPush.host(environment: entry.environment))/3/device/\(entry.token)") else { return }
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.httpMethod = "POST"
            request.setValue("bearer \(bearer)", forHTTPHeaderField: "authorization")
            request.setValue("\(key.topic).push-type.liveactivity", forHTTPHeaderField: "apns-topic")
            request.setValue("liveactivity", forHTTPHeaderField: "apns-push-type")
            request.setValue("10", forHTTPHeaderField: "apns-priority")
            let kind = end ? "end" : "update"
            do {
                let result = try await send(request, body)
                if result.status != 200 { log("task activity push \(kind): \(result.status)\(result.reason.map { " \($0)" } ?? "")") }
            } catch {
                log("task activity push \(kind): failed")
            }
        }
    }

    public func settle() async {
        while case let pending = lock.withLock({ Array(tasks.values) }), !pending.isEmpty {
            for task in pending { await task.value }
        }
    }
}
