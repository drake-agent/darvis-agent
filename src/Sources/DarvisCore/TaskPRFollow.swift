import Foundation

public enum TaskPRFollow {
    public static let perWorker = 3

    public enum Origin: String, Sendable, Equatable, Codable {
        case named
        case opened
        case branch
        case explicit
    }

    public struct Target: Hashable, Sendable, Comparable, Codable {
        public let repo: String
        public let number: Int
        public init(repo: String, number: Int) { self.repo = repo.lowercased(); self.number = number }
        public var key: String { "\(repo)#\(number)" }
        public var label: String { "\(repo) PR #\(number)" }
        public static func < (a: Target, b: Target) -> Bool { (a.repo, a.number) < (b.repo, b.number) }
    }

    public struct Follow: Equatable, Sendable {
        public let worker: String
        public let target: Target
        public let origin: Origin
        public init(worker: String, target: Target, origin: Origin) { self.worker = worker; self.target = target; self.origin = origin }
    }

    public static func links(in text: String) -> [Target] {
        guard let pattern = linkPattern else { return [] }
        var found: [Target] = []
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let owner = Range(match.range(at: 1), in: text), let repo = Range(match.range(at: 2), in: text),
                  let digits = Range(match.range(at: 3), in: text), let number = Int(text[digits]), number > 0 else { continue }
            var name = String(text[repo])
            if name.hasSuffix(".git") { name.removeLast(4) }
            let target = Target(repo: "\(text[owner])/\(name)", number: number)
            if !found.contains(target) { found.append(target) }
        }
        return found
    }

    public static func workers(_ tasks: [TaskRecord]) -> [TaskRecord] {
        CodexTaskThreads.latest(in: tasks, kind: .codex).filter { $0.agentConversation != true && !$0.status.isTerminal }
    }

    private static let linkPattern = try? NSRegularExpression(pattern: #"(?i)github\.com/([A-Za-z0-9][A-Za-z0-9._-]{0,99})/([A-Za-z0-9._-]{1,100})/pull/([0-9]{1,9})(?![0-9])"#)

    public static func workerKey(_ task: TaskRecord, in tasks: [TaskRecord]) -> String {
        workerKeys(in: tasks)(task)
    }

    public static func workerKeys(in tasks: [TaskRecord]) -> (TaskRecord) -> String {
        let keys = TaskChain.keys(in: tasks)
        return { task in
            if let key = keys[task.id] { return key }
            let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return TaskChain.key(for: task, in: byID)
        }
    }

    public static func latestByWorker(in tasks: [TaskRecord]) -> [String: TaskRecord] {
        let keys = TaskChain.keys(in: tasks)
        var map: [String: TaskRecord] = [:]
        for task in CodexTaskThreads.latest(in: tasks, kind: .codex) {
            let key = keys[task.id] ?? "task:" + task.id.uuidString
            if map[key] == nil { map[key] = task }
        }
        return map
    }

    public static func latest(worker: String, in tasks: [TaskRecord]) -> TaskRecord? {
        let keys = TaskChain.keys(in: tasks)
        return CodexTaskThreads.latest(in: tasks, kind: .codex).first { (keys[$0.id] ?? "task:" + $0.id.uuidString) == worker }
    }

    public static func follows(tasks: [TaskRecord], explicit: [String: [Target]] = [:], branch: [String: Target] = [:],
                               removed: [String: Set<Target>] = [:]) -> [Follow] {
        var result: [Follow] = []
        let active = workers(tasks)
        guard !active.isEmpty else { return result }
        let keyOf = workerKeys(in: tasks)
        let codex = tasks.filter { $0.kind == .codex }.map { (task: $0, key: keyOf($0)) }
        for worker in active {
            let key = keyOf(worker)
            let thread = codex.filter { $0.key == key }.map(\.task).sorted { $0.createdAt > $1.createdAt }
            var wanted: [(Target, Origin)] = []
            func add(_ target: Target, _ origin: Origin) {
                guard !(removed[key]?.contains(target) ?? false), !wanted.contains(where: { $0.0 == target }) else { return }
                wanted.append((target, origin))
            }
            for task in thread { links(in: task.prompt + "\n" + (task.brief?.original ?? "")).forEach { add($0, .named) } }
            for task in thread { [task.result, task.narration, task.progress].compactMap { $0 }.flatMap(openedLinks).forEach { add($0, .opened) } }
            explicit[key]?.forEach { add($0, .explicit) }
            if let target = branch[key] { add(target, .branch) }
            var kept = Array(wanted.prefix(perWorker))
            if let target = branch[key], let own = wanted.first(where: { $0.0 == target }), !kept.contains(where: { $0.0 == own.0 }), !kept.isEmpty {
                kept.removeLast()
                kept.append(own)
            }
            result += kept.map { Follow(worker: key, target: $0.0, origin: $0.1) }
        }
        return result
    }

    static func openedLinks(in text: String) -> [Target] {
        var found: [Target] = []
        var above: String?
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let targets = links(in: line)
            if !targets.isEmpty {
                let header = above.map { hasOpenedWord($0) && $0.split(whereSeparator: \.isWhitespace).count <= 3 } ?? false
                if hasOpenedWord(line) || (header && isLinkOnly(line)) {
                    targets.forEach { if !found.contains($0) { found.append($0) } }
                }
            }
            above = line
        }
        return found
    }

    static func hasOpenedWord(_ line: String) -> Bool {
        if ["열었", "만들었", "올렸", "생성했"].contains(where: line.contains) { return true }
        return line.range(of: #"(?i)(?<![A-Za-z0-9_])(?:opened|created|raised)(?![A-Za-z0-9_])"#, options: .regularExpression) != nil
    }

    static func isLinkOnly(_ line: String) -> Bool {
        var rest = line.replacingOccurrences(of: #"^(?:[-*•]|[0-9]+\.)\s*"#, with: "", options: .regularExpression)
        if rest.hasPrefix("<"), rest.hasSuffix(">") { rest = String(rest.dropFirst().dropLast()) }
        if rest.range(of: #"^\[[^\]]*\]\([^\s()]+\)$"#, options: .regularExpression) != nil, let split = rest.range(of: "](") {
            rest = String(rest[split.upperBound...].dropLast())
        }
        return rest.range(of: #"^(?i:https?://)?(?i:www\.)?(?i:github\.com)/[^\s()<>\[\]]+$"#, options: .regularExpression) != nil && links(in: rest).count == 1
    }

    /// Short reasons for a return that did not go, saved with each record and compared when shown; `shownReasons` is
    /// how the card words them.
    public static let endedReason = "일꾼 끝남"
    public static let refusedByAlex = "거절됨"
    public static let sharedReason = "같은 PR 일꾼 둘"
    public static let lostReason = "일꾼 없음"
    public static let shownReasons = [endedReason: "에이전트 끝남", refusedByAlex: refusedByAlex,
                                      sharedReason: "같은 PR 에이전트 둘", lostReason: "에이전트 없음"]
}

public struct TaskPRFollowSummary: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: String
        public let time: Date
        public let text: String
        public let state: String
        public let held: Bool
        public init(id: String, time: Date, text: String, state: String, held: Bool) {
            self.id = id; self.time = time; self.text = text; self.state = state; self.held = held
        }
    }

    public let targets: [TaskPRFollow.Target]
    public let rows: [Row]
    public init(targets: [TaskPRFollow.Target], rows: [Row]) { self.targets = targets; self.rows = rows }

    public var title: String { targets.count == 1 ? "구독 · \(targets[0].label)" : "구독 PR \(targets.count)개" }

    public static func row(_ record: AgentPRReturnRecord) -> Row {
        var parts = ["\(record.repo) PR #\(record.number)"]
        if record.failedCount > 0 { parts.append("CI 실패 \(record.failedCount)") }
        if record.commentCount > 0 { parts.append("코멘트 \(record.commentCount)") }
        let state: String
        switch record.state {
        case .held: state = "보낼지 확인 중"
        case .queued: state = "보낼 차례"
        case .sent: state = "보냄"
        case .refused(let reason):
            state = TaskPRFollow.shownReasons[reason].map { "안 보냄 · \($0)" } ?? "안 보냄"
        case .cancelled: state = "취소됨"
        case .expired: state = "시간 지남"
        }
        return Row(id: record.id, time: record.sentAt ?? record.createdAt, text: parts.joined(separator: " · "), state: state,
                   held: record.state == .held)
    }
}
