import Foundation

public struct DecisionItem: Identifiable, Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case agentAsk(AgentInbox.Ask)
        case taskApproval(UUID)
        case taskInput(UUID)
        case missionPerson(UUID)
        case dasksTurn(String)
        case goal(UUID)
        case agentSession(String)
    }

    public enum Urgency: Int, Comparable, Sendable {
        case approval = 0
        case input = 1
        case decision = 2
        case session = 3

        public static func < (lhs: Urgency, rhs: Urgency) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public let id: String
    public let source: Source
    public let urgency: Urgency
    public let badge: String
    public let context: String
    public let deliverableTitle: String?
    public let title: String
    public let detail: String
    public let recommendation: String?
    public let since: Date
    public let macOnly: Bool

    public init(id: String, source: Source, urgency: Urgency, badge: String, context: String, deliverableTitle: String? = nil,
                title: String, detail: String, recommendation: String? = nil, since: Date, macOnly: Bool = false) {
        self.id = id; self.source = source; self.urgency = urgency; self.badge = badge; self.context = context
        self.deliverableTitle = deliverableTitle; self.title = title; self.detail = detail
        self.recommendation = recommendation; self.since = since; self.macOnly = macOnly
    }
}

public enum DecisionTray {
    public static let titleLimit = 72
    public static let detailLimit = 120

    public struct Snapshot: Equatable, Sendable {
        public let items: [DecisionItem]
        public let offer: PlateOffer?
        public let quietCount: Int
        public let nextExpiry: Date?

        public init(items: [DecisionItem] = [], offer: PlateOffer? = nil, quietCount: Int = 0, nextExpiry: Date? = nil) {
            self.items = items; self.offer = offer; self.quietCount = quietCount; self.nextExpiry = nextExpiry
        }

        public var hasWaiting: Bool { !items.isEmpty }
        public var hasActionable: Bool { !items.isEmpty || (offer != nil && offer?.needsAlex == false) }
        public var front: DecisionItem? { items.first }
        public var count: Int { items.count }
    }

    public struct Input: Sendable {
        public var tasks: [TaskRecord]
        public var asks: [AgentInbox.Ask]
        public var sessions: [AgentInbox.Session]
        public var dasks: [DasksTurn]
        public var goals: [Goal]
        public var offer: PlateOffer?
        public var now: Date

        public init(tasks: [TaskRecord] = [], asks: [AgentInbox.Ask] = [], sessions: [AgentInbox.Session] = [],
                    dasks: [DasksTurn] = [], goals: [Goal] = [], offer: PlateOffer? = nil, now: Date = Date()) {
            self.tasks = tasks; self.asks = asks; self.sessions = sessions
            self.dasks = dasks; self.goals = goals; self.offer = offer; self.now = now
        }
    }

    public static func taskNeedsHuman(_ task: TaskRecord, now: Date = Date()) -> Bool {
        if task.status == .awaitingApproval, let approval = task.pendingApproval, approval.expiresAt > now { return true }
        if task.status == .awaitingInput, let request = task.pendingInput, request.expiresAt > now { return true }
        if !task.status.isTerminal,
           let need = task.mission?.needsPerson?.trimmingCharacters(in: .whitespacesAndNewlines),
           !need.isEmpty {
            return true
        }
        return false
    }

    public static func nextTaskExpiry(in tasks: [TaskRecord], now: Date = Date()) -> Date? {
        var earliest: Date?
        for task in tasks {
            let expiry: Date?
            if task.status == .awaitingApproval, let approval = task.pendingApproval, approval.expiresAt > now {
                expiry = approval.expiresAt
            } else if task.status == .awaitingInput, let request = task.pendingInput, request.expiresAt > now {
                expiry = request.expiresAt
            } else {
                expiry = nil
            }
            guard let expiry else { continue }
            if let current = earliest {
                if expiry < current { earliest = expiry }
            } else {
                earliest = expiry
            }
        }
        return earliest
    }

    public static func snapshot(_ input: Input) -> Snapshot {
        var items: [DecisionItem] = []
        var coveredSessionKeys: Set<String> = []
        var seenIDs: Set<String> = []
        var nextExpiry: Date?
        let tasksByID = Dictionary(input.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func deliverableBadge(for task: TaskRecord, headline: String) -> String? {
            var current = task
            var visited: Set<UUID> = [current.id]
            while let parentID = current.reviewOf ?? current.teamOf?.build ?? current.parentTaskID,
                  !visited.contains(parentID), let next = tasksByID[parentID] {
                visited.insert(parentID)
                current = next
            }
            let raw = current.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            let clean = tidy(raw, 28)
            return clean == headline ? nil : clean
        }

        func noteExpiry(_ date: Date) {
            guard date > input.now else { return }
            if let current = nextExpiry {
                if date < current { nextExpiry = date }
            } else {
                nextExpiry = date
            }
        }

        func append(_ item: DecisionItem) {
            guard seenIDs.insert(item.id).inserted else { return }
            items.append(item)
        }

        for ask in input.asks where ask.expiresAt > input.now {
            noteExpiry(ask.expiresAt)
            coveredSessionKeys.insert("\(ask.agent.rawValue):\(ask.sessionID)")
            let isDecision = ask.isDecision
            let title = tidy(isDecision ? (ask.title ?? ask.tool) : approvalHeadline(tool: ask.tool, detail: ask.detail), titleLimit)
            let detail = tidy(ask.detail, detailLimit)
            append(DecisionItem(
                id: "ask:\(ask.id)",
                source: .agentAsk(ask),
                urgency: isDecision ? .decision : .approval,
                badge: isDecision ? "결정" : StatusWord.awaitingApproval,
                context: tidy(ask.folderName, 24),
                title: title,
                detail: detail == title ? "" : detail,
                since: ask.createdAt,
                macOnly: ask.macOnly == true
            ))
        }

        for task in input.tasks {
            guard taskNeedsHuman(task, now: input.now) else { continue }
            if task.status == .awaitingApproval, let approval = task.pendingApproval, approval.expiresAt > input.now {
                noteExpiry(approval.expiresAt)
                let title = tidy(taskApprovalTitle(task, approval: approval), titleLimit)
                append(DecisionItem(
                    id: "approval:\(task.id.uuidString)",
                    source: .taskApproval(task.id),
                    urgency: .approval,
                    badge: StatusWord.awaitingApproval,
                    context: taskContext(task),
                    deliverableTitle: deliverableBadge(for: task, headline: title),
                    title: title,
                    detail: tidy(taskApprovalDetail(approval), detailLimit),
                    since: task.updatedAt,
                    macOnly: approval.hidesFieldOnPhone || approval.acceptsOnlyWholeDraft
                ))
            } else if task.status == .awaitingInput, let request = task.pendingInput, request.expiresAt > input.now {
                noteExpiry(request.expiresAt)
                let first = request.questions.first
                let title = tidy(first?.question ?? task.title, titleLimit)
                append(DecisionItem(
                    id: "input:\(task.id.uuidString)",
                    source: .taskInput(task.id),
                    urgency: .input,
                    badge: StatusWord.awaitingAnswer,
                    context: taskContext(task),
                    deliverableTitle: deliverableBadge(for: task, headline: title),
                    title: title,
                    detail: tidy(task.title, detailLimit),
                    since: task.updatedAt
                ))
            } else if !task.status.isTerminal, let need = task.mission?.needsPerson?.trimmingCharacters(in: .whitespacesAndNewlines), !need.isEmpty {
                let title = tidy(task.title.isEmpty ? need : task.title, titleLimit)
                append(DecisionItem(
                    id: "mission:\(task.id.uuidString)",
                    source: .missionPerson(task.id),
                    urgency: .input,
                    badge: "직접 확인",
                    context: taskContext(task),
                    deliverableTitle: deliverableBadge(for: task, headline: title),
                    title: title,
                    detail: tidy(need, detailLimit),
                    since: task.updatedAt,
                    macOnly: true
                ))
            }
        }

        for turn in input.dasks {
            let rec: String? = turn.boardAsk?.rec.map { r in
                let why = r.why?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return why.isEmpty ? "추천: \(r.key)" : "추천: \(r.key) · \(why)"
            }
            let badge: String
            switch turn.kind {
            case .approve: badge = "승인"
            case .decide: badge = "결정"
            case .run: badge = "내 차례"
            }
            append(DecisionItem(
                id: "dasks:\(turn.id)",
                source: .dasksTurn(turn.id),
                urgency: .decision,
                badge: badge,
                context: tidy(turn.card.project ?? turn.card.app, 24),
                title: tidy(turn.card.displayTitle, titleLimit),
                detail: tidy(turn.ask, detailLimit),
                recommendation: rec.map { tidy($0, detailLimit) },
                since: parseISO(turn.card.updated) ?? .distantFuture
            ))
        }

        for goal in input.goals where goal.status.isOpen && goal.waitingOnAlex {
            let detail = [goal.nextStep, goal.state, goal.doneWhen].first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
            let folder = goal.projectPath.map { ($0 as NSString).lastPathComponent } ?? ""
            append(DecisionItem(
                id: "goal:\(goal.id.uuidString)",
                source: .goal(goal.id),
                urgency: .decision,
                badge: "목표",
                context: tidy(folder.isEmpty ? "목표" : folder, 24),
                title: tidy(goal.title, titleLimit),
                detail: tidy(detail, detailLimit),
                since: goal.updatedAt
            ))
        }

        for session in input.sessions {
            guard !coveredSessionKeys.contains(session.id),
                  let effective = session.effectiveState(now: input.now), effective.needsYou else { continue }
            noteExpiry(session.lastSeen.addingTimeInterval(AgentInbox.staleAfter))
            let badge = effective == .blocked ? StatusWord.awaitingApproval : StatusWord.awaitingAnswer
            append(DecisionItem(
                id: "session:\(session.id)",
                source: .agentSession(session.id),
                urgency: .session,
                badge: badge,
                context: tidy(session.folderName, 24),
                title: tidy(session.message ?? "\(session.folderName) \(badge)", titleLimit),
                detail: tidy(session.agent.name, detailLimit),
                since: session.stateSince
            ))
        }

        items.sort { lhs, rhs in
            if lhs.urgency != rhs.urgency { return lhs.urgency < rhs.urgency }
            if lhs.since != rhs.since { return lhs.since < rhs.since }
            return lhs.id < rhs.id
        }

        let shownOffer: PlateOffer? = {
            guard let offer = input.offer else { return nil }
            if offer.kind == .waitingCards && !input.dasks.isEmpty { return nil }
            return offer
        }()

        let quiet = Attention.quietToday(input.tasks, now: input.now).count
        return Snapshot(items: items, offer: shownOffer, quietCount: quiet, nextExpiry: nextExpiry)
    }

    private static func taskContext(_ task: TaskRecord) -> String {
        if let path = task.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            return tidy((path as NSString).lastPathComponent, 24)
        }
        return tidy(task.kind.isCodingAgent ? "코딩" : "Darvis", 24)
    }

    private static func taskApprovalTitle(_ task: TaskRecord, approval: CodexApprovalRequest) -> String {
        if let reason = approval.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            return reason
        }
        switch approval.kind {
        case .fileChange:
            if approval.files.count == 1, let file = approval.files.first {
                let name = (file.path as NSString).lastPathComponent
                return "\(name) \(file.title)"
            }
            return "파일 \(approval.files.count)개 변경"
        case .command:
            return task.title.isEmpty ? "명령 실행" : task.title
        case .browser:
            return task.title.isEmpty ? "브라우저 확인" : task.title
        }
    }

    private static func taskApprovalDetail(_ approval: CodexApprovalRequest) -> String {
        switch approval.kind {
        case .fileChange:
            let names = approval.files.prefix(3).map { ($0.path as NSString).lastPathComponent }
            let extra = approval.files.count > 3 ? " 외 \(approval.files.count - 3)개" : ""
            return names.joined(separator: ", ") + extra
        case .command, .browser:
            return approval.command ?? ""
        }
    }

    private static func approvalHeadline(tool: String, detail: String) -> String {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? tool : trimmed
    }

    static func tidy(_ text: String, _ limit: Int) -> String {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(max(1, limit - 1))).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func parseISO(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFractional.date(from: raw) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }
}

public struct NotchStarterChip: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let prompt: String

    public init(id: String, label: String, prompt: String) {
        self.id = id; self.label = label; self.prompt = prompt
    }
}

public enum NotchStarterChips {
    public static func suggestions(tasks: [TaskRecord], limit: Int = 3) -> [NotchStarterChip] {
        guard limit > 0 else { return [] }
        var out: [NotchStarterChip] = []
        if let recent = tasks.reversed().first(where: {
            $0.kind.isCodingAgent && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            let clean = DecisionTray.tidy(recent.title, 18)
            out.append(NotchStarterChip(
                id: "recent:\(recent.id.uuidString)",
                label: "\(clean) 이어가기",
                prompt: "\(clean) 이어서 진행해 줘" // copy:prompt
            ))
        }
        let defaults: [NotchStarterChip] = [
            NotchStarterChip(id: "pr-review", label: "PR 리뷰", prompt: "열려 있는 PR 변경점 리뷰해 줘"), // copy:prompt
            NotchStarterChip(id: "project-map", label: "구조 조사", prompt: "이 프로젝트의 구조를 조사해 줘"), // copy:prompt
            NotchStarterChip(id: "today-plan", label: "할 일 정리", prompt: "오늘 남은 작업과 우선순위 정리해 줘") // copy:prompt
        ]
        for chip in defaults where out.count < limit {
            out.append(chip)
        }
        return Array(out.prefix(limit))
    }
}
