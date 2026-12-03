import Foundation

public struct AgentRoomMember: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public init(id: UUID, name: String) { self.id = id; self.name = name }
    public var isLead: Bool { id == BotCatalog.darvisID }
}

public struct AgentRoomReplyTarget: Equatable, Sendable {
    public let lineID: String
    public let authorID: UUID?
    public let addresseeID: UUID?
    public init(lineID: String, authorID: UUID?, addresseeID: UUID?) {
        self.lineID = lineID; self.authorID = authorID; self.addresseeID = addresseeID
    }
}

public enum AgentRoomAddress: Equatable, Sendable {
    case member(AgentRoomMember, text: String)
    case askWho
    case empty
}

public struct AgentRoomLeadRequest: Equatable, Sendable {
    public let requestID: UUID
    public let taskID: UUID
    public let turnMessageID: UUID?
    public init(requestID: UUID, taskID: UUID, turnMessageID: UUID?) {
        self.requestID = requestID; self.taskID = taskID; self.turnMessageID = turnMessageID
    }

    public init(requestID: UUID, task: TaskRecord) {
        self.init(requestID: requestID, taskID: task.id, turnMessageID: task.messages.last { $0.role == .user }?.id)
    }
}

public struct AgentRoomPost: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let at: Date
    public let to: AgentRoomMember
    public let replyTo: String?
    public let jobID: String?
    public let lead: AgentRoomLeadRequest?
    public init(id: UUID = UUID(), text: String, at: Date, to: AgentRoomMember, replyTo: String? = nil, jobID: String? = nil,
                lead: AgentRoomLeadRequest? = nil) {
        self.id = id; self.text = text; self.at = at; self.to = to; self.replyTo = replyTo; self.jobID = jobID; self.lead = lead
    }
    public var lineID: String { "p-" + id.uuidString }
}

public struct AgentRoomLine: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case post, handoff, answer }
    public let id: String
    public let kind: Kind
    public let authorID: UUID?
    public let authorName: String
    public let addressee: AgentRoomMember?
    public let text: String
    public let at: Date
    public let replyTo: String?

    public var replyTarget: AgentRoomReplyTarget { AgentRoomReplyTarget(lineID: id, authorID: authorID, addresseeID: addressee?.id) }
}

public enum AgentRoomSendOutcome: Equatable, Sendable {
    case sent(jobID: String?, lead: AgentRoomLeadRequest? = nil)
    case notSent
    case promptWindow
}

public enum AgentRoom {
    public static let meName = "나"
    public static let askWho = "누구에게 보낼까요"
    public static let promptWindowNotice = "프롬프트 확인 창에서 보내 주세요"
    public static func notSentNotice(_ name: String) -> String { "\(name)에게 보내지 못했어요 · 글은 그대로 있어요" }
    public static func handoff(_ name: String, jobID: String) -> String { "\(name)에게 맡겼어요 · 작업 \(jobID)" }
    static let outsideTextLimit = 60

    public static func members(_ catalog: BotCatalog) -> [AgentRoomMember] {
        let lead = AgentRoomMember(id: BotCatalog.darvisID, name: catalog.profile(id: BotCatalog.darvisID)?.name ?? "Darvis")
        return [lead] + catalog.profiles.filter { !$0.hidden && $0.id != BotCatalog.darvisID }.map { AgentRoomMember(id: $0.id, name: $0.name) }
    }

    private static let separators: Set<Character> = [",", ":", "，", "："]

    private static func mention(_ text: String, members: [AgentRoomMember]) -> (matches: [AgentRoomMember], rest: String)? {
        guard text.first == "@" else { return nil }
        let body = text.dropFirst()
        var found: [(member: AgentRoomMember, rest: Substring)] = []
        for member in members where !member.name.isEmpty {
            guard let range = body.range(of: member.name, options: [.anchored, .caseInsensitive]) else { continue }
            let after = body[range.upperBound...]
            if let next = after.first, !next.isWhitespace, !separators.contains(next) { continue }
            found.append((member, after.drop { $0.isWhitespace || separators.contains($0) }))
        }
        let longest = found.map(\.member.name.count).max() ?? 0
        let matches = found.filter { $0.member.name.count == longest }
        let rest = matches.first.map { String($0.rest) } ?? ""
        return (matches.map(\.member), rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func address(_ text: String, replyTo: AgentRoomReplyTarget?, members: [AgentRoomMember]) -> AgentRoomAddress {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return .empty }
        if let named = mention(words, members: members) {
            guard named.matches.count == 1, let member = named.matches.first else { return .askWho }
            return named.rest.isEmpty ? .empty : .member(member, text: named.rest)
        }
        if let replyTo {
            guard let id = replyTo.authorID ?? replyTo.addresseeID, let member = members.first(where: { $0.id == id }) else { return .askWho }
            return .member(member, text: words)
        }
        guard let lead = members.first(where: \.isLead) else { return .askWho }
        return .member(lead, text: words)
    }

    private static func trailingMention(_ text: String) -> Range<String.Index>? {
        guard let at = text.lastIndex(of: "@") else { return nil }
        if at != text.startIndex, !text[text.index(before: at)].isWhitespace { return nil }
        guard !text[text.index(after: at)...].contains(where: \.isWhitespace) else { return nil }
        return at..<text.endIndex
    }

    private static func sharedNames(_ members: [AgentRoomMember]) -> Set<String> {
        var seen: [String: Int] = [:]
        for m in members { seen[m.name.lowercased(), default: 0] += 1 }
        return Set(seen.filter { $0.value > 1 }.keys)
    }

    public static func pickerOptions(_ text: String, members: [AgentRoomMember]) -> [AgentRoomMember]? {
        guard let range = trailingMention(text) else { return nil }
        let partial = String(text[range].dropFirst())
        let shared = sharedNames(members)
        return members.filter { !shared.contains($0.name.lowercased()) && (partial.isEmpty || $0.name.range(of: partial, options: [.anchored, .caseInsensitive]) != nil) }
    }

    public static func pickable(_ members: [AgentRoomMember]) -> [AgentRoomMember] {
        let shared = sharedNames(members)
        return members.filter { !shared.contains($0.name.lowercased()) }
    }

    public static func pick(_ member: AgentRoomMember, in text: String) -> String {
        var rest = text
        if let range = trailingMention(rest) {
            rest.removeSubrange(range)
        } else if rest.trimmingCharacters(in: .whitespaces).hasPrefix("@") {
            let trimmed = rest.drop { $0.isWhitespace }.dropFirst()
            rest = String(trimmed.drop { !$0.isWhitespace && !separators.contains($0) }.drop { $0.isWhitespace || separators.contains($0) })
        }
        rest = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        return "@\(member.name) " + (rest.isEmpty ? "" : rest + " ")
    }

    static func answer(_ job: CallJob) -> String? {
        switch job.state {
        case .done:
            if let summary = job.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty { return summary }
            if let result = job.result?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty { return result }
            return job.state.title
        case .needsApproval: return "확인이 필요해요 · " + (job.summary ?? "")
        case .failed, .cancelled: return job.state.title
        case .running, .queued: return nil
        }
    }

    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.count > outsideTextLimit ? String(line.prefix(outsideTextLimit)) + "…" : line
    }

    public static func leadAnswer(_ request: AgentRoomLeadRequest, tasks: [TaskRecord]) -> ConversationMessage? {
        guard let task = tasks.first(where: { $0.id == request.taskID }) else { return nil }
        let messages = task.messages
        var start = messages.startIndex
        if let turn = request.turnMessageID {
            guard let index = messages.firstIndex(where: { $0.id == turn }) else { return nil }
            start = messages.index(after: index)
        }
        return messages[start...].first { $0.role == .assistant }
    }

    public static func thread(posts: [AgentRoomPost], jobs: [CallJob], tasks: [TaskRecord], members: [AgentRoomMember],
                              hiddenJobIDs: Set<String> = []) -> [AgentRoomLine] {
        let lead = members.first(where: \.isLead) ?? AgentRoomMember(id: BotCatalog.darvisID, name: "Darvis")
        let jobsByID = Dictionary(jobs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func bot(_ job: CallJob) -> (id: UUID?, name: String) {
            guard let assignment = job.botAssignment else { return (nil, job.lane == .coding ? BotRole.coding.title : BotRole.research.title) }
            return (assignment.botID, members.first { $0.id == assignment.botID }?.name ?? assignment.displayName)
        }
        let ordered = posts.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
        var used = Set<UUID>()
        var groups: [(at: Date, lines: [AgentRoomLine])] = []
        var roomJobs = Set<String>()
        for post in ordered {
            var lines = [AgentRoomLine(id: post.lineID, kind: .post, authorID: nil, authorName: meName, addressee: post.to,
                                       text: post.text, at: post.at, replyTo: post.replyTo)]
            if let jobID = post.jobID {
                roomJobs.insert(jobID)
                lines.append(AgentRoomLine(id: "h-" + jobID, kind: .handoff, authorID: lead.id, authorName: lead.name, addressee: nil,
                                           text: handoff(post.to.name, jobID: jobID), at: post.at, replyTo: post.lineID))
                if let job = jobsByID[jobID], let text = answer(job) {
                    lines.append(AgentRoomLine(id: "a-" + jobID, kind: .answer, authorID: post.to.id, authorName: post.to.name, addressee: nil,
                                               text: text, at: post.at, replyTo: post.lineID))
                }
            } else if let request = post.lead, let message = leadAnswer(request, tasks: tasks), used.insert(message.id).inserted {
                lines.append(AgentRoomLine(id: "m-" + message.id.uuidString, kind: .answer, authorID: lead.id, authorName: lead.name,
                                           addressee: nil, text: message.text, at: message.createdAt, replyTo: post.lineID))
            }
            groups.append((post.at, lines))
        }
        for job in jobs where !roomJobs.contains(job.id) && !hiddenJobIDs.contains(job.id) {
            let owner = bot(job)
            var lines = [AgentRoomLine(id: "h-" + job.id, kind: .handoff, authorID: lead.id, authorName: lead.name, addressee: nil,
                                       text: handoff(owner.name, jobID: job.id) + " · " + firstLine(job.text), at: job.createdAt, replyTo: nil)]
            if let text = answer(job) {
                lines.append(AgentRoomLine(id: "a-" + job.id, kind: .answer, authorID: owner.id, authorName: owner.name, addressee: nil,
                                           text: text, at: job.createdAt, replyTo: "h-" + job.id))
            }
            groups.append((job.createdAt, lines))
        }
        return groups.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.flatMap(\.element.lines)
    }
}

public struct AgentRoomComposer: Equatable, Sendable {
    public var text = ""
    public var replyTo: AgentRoomReplyTarget?
    public var notice: String?
    public private(set) var posts: [AgentRoomPost] = []
    public private(set) var refusedJobIDs: Set<String> = []

    public init() {}

    public enum Plan: Equatable, Sendable {
        case lead(AgentRoomMember, String)
        case specialist(AgentRoomMember, String)
        public var member: AgentRoomMember { switch self { case .lead(let m, _), .specialist(let m, _): m } }
    }

    public mutating func plan(members: [AgentRoomMember]) -> Plan? {
        switch AgentRoom.address(text, replyTo: replyTo, members: members) {
        case .empty: return nil
        case .askWho: notice = AgentRoom.askWho; return nil
        case .member(let member, let words): return member.isLead ? .lead(member, words) : .specialist(member, words)
        }
    }

    public mutating func specialistOutcome(jobID: String?, failed: Bool) -> AgentRoomSendOutcome {
        guard let jobID else { return .notSent }
        if failed { refusedJobIDs.insert(jobID); return .notSent }
        return .sent(jobID: jobID)
    }

    public mutating func finish(_ plan: Plan, _ outcome: AgentRoomSendOutcome, at: Date) {
        switch outcome {
        case .sent(let jobID, let lead):
            let words: String
            switch plan { case .lead(_, let w), .specialist(_, let w): words = w }
            posts.append(AgentRoomPost(text: words, at: at, to: plan.member, replyTo: replyTo?.lineID, jobID: jobID, lead: lead))
            text = ""; replyTo = nil; notice = nil
        case .notSent: notice = AgentRoom.notSentNotice(plan.member.name)
        case .promptWindow: notice = AgentRoom.promptWindowNotice
        }
    }

    @discardableResult
    public mutating func send(members: [AgentRoomMember], at: Date, startJob: (AgentRoomMember, String) -> String?,
                              jobFailed: (String) -> Bool, sendLead: (String) -> AgentRoomSendOutcome) -> AgentRoomSendOutcome {
        guard let plan = plan(members: members) else { return .notSent }
        let outcome: AgentRoomSendOutcome
        switch plan {
        case .lead(_, let words): outcome = sendLead(words)
        case .specialist(let member, let words):
            let id = startJob(member, words)
            outcome = specialistOutcome(jobID: id, failed: id.map(jobFailed) ?? false)
        }
        finish(plan, outcome, at: at)
        return outcome
    }
}
