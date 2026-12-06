import Foundation

public enum CanvasViewMode: String, Codable, Sendable, CaseIterable, Equatable {
    case deliverables
    case engine

    public static let settingKey = "darvis.canvas.viewMode"
    public static let setting = Setting(settingKey, default: CanvasViewMode.deliverables.rawValue)

    public static func current() -> CanvasViewMode {
        CanvasViewMode(rawValue: setting.value()) ?? .deliverables
    }

    public var label: String {
        switch self {
        case .deliverables: "결과물"
        case .engine: "엔진"
        }
    }
}

public struct CanvasDeliverable: Identifiable, Equatable, Sendable {
    public enum Stage: Int, Comparable, Sendable {
        case needsDecision = 0
        case drafting = 1
        case ready = 2
        case quietDone = 3

        public static func < (lhs: Stage, rhs: Stage) -> Bool { lhs.rawValue < rhs.rawValue }

        public var label: String {
            switch self {
            case .needsDecision: "내 차례"
            case .drafting: StatusWord.working
            case .ready: "검토 준비"
            case .quietDone: "완료"
            }
        }
    }

    public struct StepLine: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let title: String
        public let statusTitle: String
        public let isTerminal: Bool
        public let isWaiting: Bool
        public let isFailed: Bool

        public init(id: UUID, title: String, statusTitle: String, isTerminal: Bool, isWaiting: Bool, isFailed: Bool) {
            self.id = id; self.title = title; self.statusTitle = statusTitle
            self.isTerminal = isTerminal; self.isWaiting = isWaiting; self.isFailed = isFailed
        }
    }

    public let id: UUID
    public let focusTaskID: UUID
    public let isCoding: Bool
    public let taskIDs: [UUID]
    public let steps: [StepLine]
    public let title: String
    public let summary: String
    public let previewLines: [String]
    public let changedPaths: [String]
    public let stage: Stage
    public let attentionReason: String?
    public let changedFiles: Int
    public let addedLines: Int
    public let removedLines: Int
    public let outputCount: Int
    public let createdAt: Date
    public let updatedAt: Date

    public var workerCount: Int { taskIDs.count }

    public init(id: UUID, focusTaskID: UUID, isCoding: Bool = true, taskIDs: [UUID], steps: [StepLine] = [],
                title: String, summary: String, previewLines: [String] = [], changedPaths: [String] = [], stage: Stage,
                attentionReason: String? = nil, changedFiles: Int = 0, addedLines: Int = 0, removedLines: Int = 0,
                outputCount: Int = 0, createdAt: Date, updatedAt: Date) {
        self.id = id; self.focusTaskID = focusTaskID; self.isCoding = isCoding; self.taskIDs = taskIDs; self.steps = steps
        self.title = title; self.summary = summary; self.previewLines = previewLines; self.changedPaths = changedPaths
        self.stage = stage; self.attentionReason = attentionReason
        self.changedFiles = changedFiles; self.addedLines = addedLines; self.removedLines = removedLines
        self.outputCount = outputCount; self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

public enum CanvasDesk {
    public struct Summary: Equatable, Sendable {
        public let drafting: Int
        public let needsDecision: Int
        public let ready: Int
        public let quietDone: Int

        public init(drafting: Int = 0, needsDecision: Int = 0, ready: Int = 0, quietDone: Int = 0) {
            self.drafting = drafting; self.needsDecision = needsDecision; self.ready = ready; self.quietDone = quietDone
        }

        public var countsText: String? {
            var parts: [String] = []
            if drafting > 0 { parts.append("\(StatusWord.working) \(drafting)") }
            if needsDecision > 0 { parts.append("내 차례 \(needsDecision)") }
            if ready > 0 && parts.isEmpty { parts.append("검토 \(ready)") }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }

    public static func deliverables(in tasks: [TaskRecord], since: Date, now: Date = Date(), excludingTaskIDs: Set<UUID> = [],
                                    excludeVariants: Bool = true) -> [CanvasDeliverable] {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func isExcluded(_ task: TaskRecord) -> Bool {
            excludingTaskIDs.contains(task.id) || task.compare != nil || (excludeVariants && task.codingVariant != nil)
        }

        func rootID(of task: TaskRecord) -> UUID {
            var current = task
            var visited: Set<UUID> = [current.id]
            while let parentID = current.reviewOf ?? current.teamOf?.build ?? current.parentTaskID,
                  !visited.contains(parentID), let next = byID[parentID],
                  isDeliverableKind(next), !isExcluded(next) {
                visited.insert(parentID)
                current = next
            }
            return current.id
        }

        func reviewOriginDate(_ task: TaskRecord) -> Date {
            var current = task
            var visited: Set<UUID> = [current.id]
            while let origin = current.reviewOf, !visited.contains(origin), let next = byID[origin] {
                visited.insert(origin)
                current = next
            }
            return current.createdAt
        }

        let eligible = tasks.filter { task in
            isDeliverableKind(task) && !isExcluded(task)
                && task.createdAt >= since && reviewOriginDate(task) >= since
        }

        var grouped: [UUID: [TaskRecord]] = [:]
        for task in eligible {
            let root = rootID(of: task)
            grouped[root, default: []].append(task)
        }

        var out: [CanvasDeliverable] = []
        for (root, members) in grouped {
            let ordered = members.sorted { $0.createdAt < $1.createdAt }
            guard let first = ordered.first else { continue }
            let rootTask = byID[root] ?? first
            let focus = focusTask(in: ordered, now: now)
            let stage = stage(of: ordered, now: now)
            let reason = ordered.reversed().compactMap { $0.attention?.reason?.word }.first
            let receipt = ordered.reversed().compactMap(\.workReceipt).first
            let files = receipt?.count ?? 0
            let added = receipt?.added ?? 0
            let removed = receipt?.removed ?? 0
            let outputs = ordered.reduce(0) { $0 + ($1.outputs?.count ?? 0) }
            let summary = summarize(focus: focus, ordered: ordered, receipt: receipt, now: now)
            let steps = ordered.map { task in
                CanvasDeliverable.StepLine(
                    id: task.id,
                    title: tidyTitle(task.title),
                    statusTitle: task.status.title,
                    isTerminal: task.status.isTerminal,
                    isWaiting: needsHuman(task, now: now),
                    isFailed: task.status == .failed || task.status == .unknown
                )
            }
            var seenPaths: Set<String> = []
            var changedPaths: [String] = []
            for path in ordered.compactMap(\.workReceipt).flatMap({ $0.paths ?? [] }) {
                let name = (path as NSString).lastPathComponent
                if !name.isEmpty, seenPaths.insert(name).inserted {
                    changedPaths.append(name)
                    if changedPaths.count == 4 { break }
                }
            }
            let previewLines = preview(focus: focus, ordered: ordered, now: now)
            let createdAt = first.createdAt
            let updatedAt = ordered.map(\.updatedAt).max() ?? first.updatedAt

            out.append(CanvasDeliverable(
                id: root,
                focusTaskID: focus.id,
                isCoding: focus.kind.isCodingAgent,
                taskIDs: ordered.map(\.id),
                steps: steps,
                title: tidyTitle(rootTask.title.isEmpty ? focus.title : rootTask.title),
                summary: summary,
                previewLines: previewLines,
                changedPaths: changedPaths,
                stage: stage,
                attentionReason: reason,
                changedFiles: files,
                addedLines: added,
                removedLines: removed,
                outputCount: outputs,
                createdAt: createdAt,
                updatedAt: updatedAt
            ))
        }

        return out.sorted { lhs, rhs in
            if lhs.stage != rhs.stage { return lhs.stage < rhs.stage }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    public static func summary(of deliverables: [CanvasDeliverable]) -> Summary {
        var drafting = 0, needsDecision = 0, ready = 0, quietDone = 0
        for item in deliverables {
            switch item.stage {
            case .needsDecision: needsDecision += 1
            case .drafting: drafting += 1
            case .ready: ready += 1
            case .quietDone: quietDone += 1
            }
        }
        return Summary(drafting: drafting, needsDecision: needsDecision, ready: ready, quietDone: quietDone)
    }

    public static func nextExpiry(in tasks: [TaskRecord], now: Date = Date()) -> Date? {
        DecisionTray.nextTaskExpiry(in: tasks, now: now)
    }

    private static func isDeliverableKind(_ task: TaskRecord) -> Bool {
        task.kind.isCodingAgent || task.mission != nil
    }

    private static func needsHuman(_ task: TaskRecord, now: Date) -> Bool {
        DecisionTray.taskNeedsHuman(task, now: now)
    }

    private static func stage(of ordered: [TaskRecord], now: Date) -> CanvasDeliverable.Stage {
        if ordered.contains(where: { needsHuman($0, now: now) }) { return .needsDecision }
        if ordered.contains(where: { [.running, .queued, .cancelling].contains($0.status) }) { return .drafting }
        if ordered.contains(where: { $0.status == .failed || $0.status == .unknown }) { return .needsDecision }
        let verdicts = ordered.compactMap { $0.attention?.kind }
        if !verdicts.isEmpty && verdicts.allSatisfy({ $0 == .quiet }) { return .quietDone }
        return .ready
    }

    private static func focusTask(in ordered: [TaskRecord], now: Date) -> TaskRecord {
        if let human = ordered.last(where: { needsHuman($0, now: now) }) { return human }
        if let failed = ordered.last(where: { $0.status == .failed || $0.status == .unknown }) { return failed }
        if let active = ordered.last(where: { !$0.status.isTerminal }) { return active }
        return ordered.last!
    }

    private static func summarize(focus: TaskRecord, ordered: [TaskRecord], receipt: WorkReceipt?, now: Date) -> String {
        if let need = focus.mission?.needsPerson?.trimmingCharacters(in: .whitespacesAndNewlines), !need.isEmpty {
            return DecisionTray.tidy(need, 72)
        }
        if focus.status == .awaitingApproval, let approval = focus.pendingApproval, approval.expiresAt > now,
           let reason = approval.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            return DecisionTray.tidy(reason, 72)
        }
        if focus.status == .awaitingInput, let request = focus.pendingInput, request.expiresAt > now,
           let q = request.questions.first?.question {
            return DecisionTray.tidy(q, 72)
        }
        if !focus.status.isTerminal {
            if let step = focus.steps?.last, !step.detail.isEmpty {
                return DecisionTray.tidy(step.detail, 72)
            }
            if !focus.progress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return DecisionTray.tidy(focus.progress, 72)
            }
            return StatusWord.working
        }
        if let receipt, receipt.count > 0 {
            return "파일 \(receipt.count)개 · +\(receipt.added) −\(receipt.removed)"
        }
        if let result = ordered.reversed().compactMap(\.result).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            let firstLine = result.split(whereSeparator: \.isNewline).first.map(String.init) ?? result
            return DecisionTray.tidy(firstLine, 72)
        }
        if let error = focus.error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
            return DecisionTray.tidy(error, 72)
        }
        return focus.status.title
    }

    private static func preview(focus: TaskRecord, ordered: [TaskRecord], now: Date) -> [String] {
        var lines: [String] = []
        if focus.status == .awaitingApproval, let approval = focus.pendingApproval, approval.expiresAt > now {
            if let cmd = approval.command?.trimmingCharacters(in: .whitespacesAndNewlines), !cmd.isEmpty {
                lines.append(DecisionTray.tidy(cmd, 88))
            } else if !approval.files.isEmpty {
                let names = approval.files.prefix(3).map { ($0.path as NSString).lastPathComponent }.joined(separator: ", ")
                lines.append(DecisionTray.tidy(names, 88))
            }
        } else if focus.status == .awaitingInput, let request = focus.pendingInput, request.expiresAt > now,
                  let q = request.questions.first?.question {
            lines.append(DecisionTray.tidy(q, 88))
        }
        if let result = ordered.reversed().compactMap(\.result).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            for raw in result.split(whereSeparator: \.isNewline) where lines.count < 3 {
                let clean = DecisionTray.tidy(String(raw), 88)
                if !clean.isEmpty && !lines.contains(clean) { lines.append(clean) }
            }
        }
        if lines.isEmpty, let error = focus.error?.trimmingCharacters(in: .whitespacesAndNewlines), !error.isEmpty {
            lines.append(DecisionTray.tidy(error, 88))
        }
        return Array(lines.prefix(3))
    }

    private static func tidyTitle(_ title: String) -> String {
        let clean = DecisionTray.tidy(title, 48)
        return clean.isEmpty ? "작업" : clean
    }
}
