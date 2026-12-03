import Foundation

public typealias CodingAgentKind = CodingAgent

public struct CodingSession: Codable, Equatable, Sendable {
    public var runtime: String
    public var pane: String
    public var instance: String
    public var repository: String
    public var worktree: String
    public var agentKind: CodingAgentKind?
    public var transcriptRoot: String?

    public init(runtime: String, pane: String, instance: String, repository: String, worktree: String,
                agentKind: CodingAgentKind? = nil, transcriptRoot: String? = nil) {
        self.runtime = runtime; self.pane = pane; self.instance = instance
        self.repository = repository; self.worktree = worktree
        self.agentKind = agentKind; self.transcriptRoot = transcriptRoot
    }
}

public struct CodingRun: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable { case prepared, sending, running, cancelling, settled }
    public var session: CodingSession
    public let job: UUID
    public let opening: UUID
    public var phase: Phase
    public var providerSession: String?
    public var providerTurn: String?
    public var hostTaskID: UUID?
    public var parentTaskID: UUID?
    public var botReference: BotReference?

    public func matchesNativeTask(_ record: TaskRecord) -> Bool {
        record.requestID == opening && record.kind == .codex && record.target == "Codex"
            && record.botReference == botReference
            && record.projectPath == session.worktree && record.parentTaskID == parentTaskID
            && (hostTaskID == nil || record.id == hostTaskID)
            && (providerSession == nil || record.threadID == nil || record.threadID == providerSession)
            && (providerTurn == nil || record.turnID == providerTurn)
    }

    package func belongs(to job: CallJob, namespace: UUID?, retainingSettledOpening: Bool = false) -> Bool {
        job.lane == .coding && self.job == job.durableID
            && (opening == job.openingID || (retainingSettledOpening && phase == .settled))
            && !session.runtime.isEmpty && !session.pane.isEmpty && !session.instance.isEmpty
            && session.repository.hasPrefix("/") && session.worktree.hasPrefix("/")
            && (botReference == nil || (botReference?.namespace == namespace && botReference?.botID == job.botAssignment?.botID))
    }

    public init(session: CodingSession, job: UUID, opening: UUID, phase: Phase = .prepared, providerSession: String? = nil, botReference: BotReference? = nil) {
        self.session = session; self.job = job; self.opening = opening
        self.phase = phase; self.providerSession = providerSession
        self.botReference = botReference
    }
}

public struct SwarmRequestOrigin: Codable, Equatable, Sendable {
    public let job: UUID
    public let opening: UUID
    public let specialist: SwarmSpecialist
    public let requestID: UUID
}
