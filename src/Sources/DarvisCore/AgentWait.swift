import Foundation

public struct AgentWait: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case ciFinished = "ci_finished", reviewPosted = "review_posted", taskFinished = "task_finished"
    }

    public enum State: String, Codable, Sendable { case open, fired, closed, expired }

    public struct Seen: Codable, Sendable, Equatable {
        public var facts: String
        public var head: String?
        public init(facts: String, head: String? = nil) { self.facts = facts; self.head = head }
    }

    public var id: String
    public var thread: String
    public var originTask: UUID
    public var request: String
    public var kind: Kind
    public var repo: String?
    public var number: Int?
    public var targetTask: UUID?
    public var targetThread: String?
    public var targetTitle: String?
    public var createdAt: Date
    public var expiresAt: Date
    public var state: State
    public var requestID: UUID
    public var baseline: [String]?
    public var seen: Seen?
    public var endedAt: Date?
    public var followUpTaskID: UUID?
    public var failure: String?

    public init(id: String, thread: String, originTask: UUID, request: String, kind: Kind, repo: String? = nil, number: Int? = nil,
                targetTask: UUID? = nil, targetThread: String? = nil, targetTitle: String? = nil, createdAt: Date, expiresAt: Date,
                state: State = .open, requestID: UUID = UUID()) {
        self.id = id; self.thread = thread; self.originTask = originTask; self.request = request; self.kind = kind
        self.repo = repo; self.number = number; self.targetTask = targetTask; self.targetThread = targetThread
        self.targetTitle = targetTitle; self.createdAt = createdAt; self.expiresAt = expiresAt; self.state = state
        self.requestID = requestID
    }

    public var prKey: String? { repo.flatMap { repo in number.map { "\(repo)#\($0)" } } }
}

public enum AgentWaits {
    public static let defaultTimeout: TimeInterval = 24 * 3600
    public static let longestTimeout: TimeInterval = 7 * 24 * 3600
    public static let maxOpen = 20
    public static let kept = 100
    public static let pollInterval: TimeInterval = 60
    public static let requestLimit = 2_000
    public static let titleLimit = 80

    public static let shutdownFailure = "앱 종료로 보내지 못함"
    public static let missingFailure = "이어갈 작업 기록 없음"
    public static let kindFailure = "Codex 작업이 아니라 이어가지 못함"
    public static let fullLine = "기다림은 \(maxOpen)개까지예요. 안 쓰는 기다림을 닫은 뒤 다시 만들어 주세요."

    public static func marker(_ id: String) -> String { "[Darvis 기다림 #\(id)]" }

    public static func newID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
    }

    public static func what(_ wait: AgentWait) -> String {
        let pr = "\(wait.repo ?? "") PR #\(wait.number ?? 0)"
        switch wait.kind {
        case .ciFinished: return "\(pr) CI 끝남"
        case .reviewPosted: return "\(pr) 새 리뷰"
        case .taskFinished: return "작업 '\(String((wait.targetTitle ?? "").prefix(titleLimit)))' 끝남"
        }
    }

    public static func text(_ wait: AgentWait) -> String? {
        guard let seen = wait.seen else { return nil }
        return TerminalText.oneLine("\(marker(wait.id)) \(seen.facts)") + "\n" + wait.request
    }

    public static func observe(_ wait: AgentWait, pr: PRState) -> AgentWait {
        guard wait.state == .open, pr.number == wait.number else { return wait }
        var next = wait
        switch wait.kind {
        case .ciFinished:
            let complete = !pr.checks.isEmpty && pr.checks.allSatisfy { $0.conclusion != nil }
            guard complete else { next.seen = nil; return next }
            let passed = pr.checks.filter { $0.conclusion == "SUCCESS" }.count
            let failed = pr.checks.filter(\.isFailed).count
            let other = pr.checks.count - passed - failed
            var facts = "\(wait.repo ?? "") PR #\(pr.number) CI 끝남 · \(pr.headRefOid.prefix(7)) · 통과 \(passed) · 실패 \(failed)"
            if other > 0 { facts += " · 기타 \(other)" }
            next.seen = .init(facts: facts, head: pr.headRefOid)
        case .reviewPosted:
            guard let baseline = wait.baseline else {
                next.baseline = pr.comments.map(\.id)
                return next
            }
            guard wait.seen == nil else { return wait }
            let fresh = freshComments(baseline: baseline, pr: pr)
            guard let first = fresh.first else { return wait }
            var names: [String] = []
            for comment in fresh where !names.contains(comment.author) { names.append(comment.author) }
            let who = AgentPRReturn.safeName(first.author) + (names.count > 1 ? " 외 \(names.count - 1)명" : "")
            next.seen = .init(facts: "\(wait.repo ?? "") PR #\(pr.number)에 새 리뷰·코멘트 \(fresh.count)개 (\(who))")
        case .taskFinished:
            break
        }
        return next
    }

    public static func freshComments(baseline: [String], pr: PRState) -> [PRComment] {
        let old = Set(baseline)
        return pr.comments.filter { !old.contains($0.id) && $0.author.lowercased() != pr.author.lowercased() }
    }

    public static func answered(_ wait: AgentWait, thread: String, red: Bool, comments: [String]?, records: [AgentPRReturnRecord]) -> Bool {
        guard let repo = wait.repo?.lowercased(), let number = wait.number else { return false }
        let sent = records.filter {
            $0.state == .sent && $0.agentPane == thread && $0.repo.lowercased() == repo && $0.number == number
                && ($0.sentAt ?? $0.createdAt) > wait.createdAt
        }
        switch wait.kind {
        case .ciFinished:
            guard red, let head = wait.seen?.head, !head.isEmpty else { return false }
            return sent.contains { record in
                record.events.contains { event in
                    guard case .checkFailed(_, _, _, let key) = event else { return false }
                    return key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).dropFirst().first == Substring(head)
                }
            }
        case .reviewPosted:
            guard let comments, !comments.isEmpty else { return false }
            let delivered = Set(sent.flatMap { $0.events.compactMap { event -> String? in
                if case .comment(_, _, let key) = event { key } else { nil }
            } })
            return comments.allSatisfy(delivered.contains)
        case .taskFinished:
            return false
        }
    }

    public static func answeredLine(_ wait: AgentWait) -> String { "기다림 닫음: \(what(wait)) · 구독으로 이미 전함" }

    public struct ThreadIndex: Sendable {
        private let keysByID: [UUID: String]
        private let latestByThread: [String: TaskRecord]

        public init(tasks: [TaskRecord]) {
            let keys = TaskChain.keys(in: tasks)
            self.keysByID = keys
            var latest: [String: TaskRecord] = [:]
            for task in tasks {
                let key = keys[task.id] ?? "task:" + task.id.uuidString
                if let current = latest[key] {
                    let newer = current.createdAt != task.createdAt
                        ? current.createdAt < task.createdAt
                        : current.id.uuidString < task.id.uuidString
                    if newer { latest[key] = task }
                } else {
                    latest[key] = task
                }
            }
            self.latestByThread = latest
        }

        public func threadKey(task: UUID?, stored: String?) -> String? {
            if let task, let key = keysByID[task] { return key }
            return stored
        }

        public func latest(thread: String) -> TaskRecord? { latestByThread[thread] }
    }

    public static func observe(_ wait: AgentWait, index: ThreadIndex) -> AgentWait {
        guard wait.state == .open, wait.kind == .taskFinished, wait.seen == nil,
              let key = index.threadKey(task: wait.targetTask, stored: wait.targetThread),
              let latest = index.latest(thread: key) else { return wait }
        let word: String
        switch latest.status {
        case .completed: word = "완료"
        case .failed: word = "실패"
        case .cancelled: word = "취소"
        default: return wait
        }
        var next = wait
        let title = String(TerminalText.oneLine(latest.title).prefix(titleLimit))
        next.seen = .init(facts: "다른 작업 '\(title)' 끝남 (\(word))")
        return next
    }

    public static func observe(_ wait: AgentWait, tasks: [TaskRecord]) -> AgentWait {
        guard wait.state == .open, wait.kind == .taskFinished, wait.seen == nil else { return wait }
        return observe(wait, index: ThreadIndex(tasks: tasks))
    }

    public static func threadKey(task: UUID?, stored: String?, in tasks: [TaskRecord]) -> String? {
        if let task, tasks.contains(where: { $0.id == task }) {
            return TaskChain.keys(in: tasks)[task]
        }
        return stored
    }

    public static func latest(thread: String, in tasks: [TaskRecord]) -> TaskRecord? {
        ThreadIndex(tasks: tasks).latest(thread: thread)
    }

    public static func key(of task: TaskRecord, in tasks: [TaskRecord]) -> String {
        if let key = TaskChain.keys(in: tasks)[task.id] { return key }
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return TaskChain.key(for: task, in: byID)
    }
}
