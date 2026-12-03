import Foundation

public struct CanvasChange: Equatable, Sendable {
    public enum Kind: Int, Sendable, CaseIterable, Comparable {
        case answer, approval, done, failed, stopped, added, picture

        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }

        public var word: String {
            switch self {
            case .answer: return StatusWord.awaitingAnswer
            case .approval: return StatusWord.awaitingApproval
            case .done: return StatusWord.done
            case .failed: return StatusWord.failed
            case .stopped: return StatusWord.stopped
            case .added: return "새 칸"
            case .picture: return "새 그림"
            }
        }

        public var asks: Bool { self == .answer || self == .approval }
    }

    public var nodeID: String
    public var kind: Kind
    public var at: Date

    public init(nodeID: String, kind: Kind, at: Date) { self.nodeID = nodeID; self.kind = kind; self.at = at }
}

public struct CanvasSinceLook: Equatable, Sendable {
    public let since: Date
    public let changes: [CanvasChange]
    public private(set) var visited: Set<String> = []

    public init(since: Date, changes: [CanvasChange]) { self.since = since; self.changes = changes }

    public static func make(board: CanvasBoard, jobs: [TaskRecord], pages: [LivePage], pictures: [UUID: Date]) -> CanvasSinceLook? {
        guard let since = board.seenAt else { return nil }
        let found = changes(since: since, jobs: jobs.filter { board.taskIDs.contains($0.id) },
                            pages: pages.filter { board.pageIDs.contains($0.id) },
                            boxes: board.diagram?.boxes.map(\.id) ?? [], seenBoxes: board.seenBoxes ?? [],
                            pictures: pictures.filter { board.pictures[$0.key] != nil })
        return found.isEmpty ? nil : CanvasSinceLook(since: since, changes: found)
    }

    public static func changes(since: Date, jobs: [TaskRecord], pages: [LivePage], boxes: [String], seenBoxes: [String],
                               pictures: [UUID: Date]) -> [CanvasChange] {
        var found: [CanvasChange] = []
        let answers = Set(CompareRun.groups(jobs).flatMap { $0.entries.map(\.taskID) })
        for job in jobs where job.kind.isCodingAgent {
            let node = answers.contains(job.id) ? "answer-\(job.id)" : "agent-\(job.id)"
            if job.updatedAt > since, let kind = Self.kind(job.status) {
                found.append(CanvasChange(nodeID: node, kind: kind, at: job.updatedAt))
            } else if job.createdAt > since {
                found.append(CanvasChange(nodeID: node, kind: .added, at: job.createdAt))
            }
        }
        for page in pages where page.created > since {
            found.append(CanvasChange(nodeID: "page-\(page.id)", kind: .added, at: page.created))
        }
        let seen = Set(seenBoxes)
        for box in boxes where !seen.contains(box) {
            found.append(CanvasChange(nodeID: "box-\(box)", kind: .added, at: since))
        }
        for (task, written) in pictures where written > since {
            found.append(CanvasChange(nodeID: "app-\(task)", kind: .picture, at: written))
        }
        return found.sorted { a, b in
            if a.kind.asks != b.kind.asks { return a.kind.asks }
            if a.at != b.at { return a.at < b.at }
            return a.nodeID < b.nodeID
        }
    }

    static func kind(_ status: TaskStatus) -> CanvasChange.Kind? {
        switch status {
        case .awaitingInput: return .answer
        case .awaitingApproval: return .approval
        case .completed: return .done
        case .failed: return .failed
        case .cancelled: return .stopped
        case .queued, .running, .cancelling, .unknown: return nil
        }
    }

    public var remaining: [CanvasChange] { changes.filter { !visited.contains($0.nodeID) } }
    public var dots: Set<String> { Set(remaining.map(\.nodeID)) }
    public var isDone: Bool { remaining.isEmpty }

    public var headline: String { "자리 비운 사이 \(remaining.count)개 바뀜" }

    public struct Count: Equatable, Sendable {
        public let word: String
        public let count: Int
    }

    public var counts: [Count] {
        let left = remaining
        return CanvasChange.Kind.allCases.compactMap { kind in
            let count = left.filter { $0.kind == kind }.count
            return count == 0 ? nil : Count(word: kind.word, count: count)
        }
    }

    @discardableResult
    public mutating func next(placed: (String) -> Bool = { _ in true }) -> String? {
        for change in remaining {
            visited.insert(change.nodeID)
            if placed(change.nodeID) { return change.nodeID }
        }
        return nil
    }
}
