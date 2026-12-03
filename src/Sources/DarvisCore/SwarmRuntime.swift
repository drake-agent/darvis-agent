import Foundation
import Observation

public enum SwarmSpecialist: String, CaseIterable, Equatable, Sendable, Codable {
    case research
    case coding

    init(lane: CallJobLane) {
        switch lane {
        case .research: self = .research
        case .coding: self = .coding
        }
    }
}

public struct SwarmHandoff: Equatable, Sendable {
    public let jobID: String
    public let openingID: UUID
    public let identity: SwarmJobIdentity?
    public let specialist: SwarmSpecialist
    public let plan: CallJobStart
}

public enum SwarmMessage: Equatable, Sendable {
    case handoff(SwarmHandoff)
    case reply(jobID: String, specialist: SwarmSpecialist, state: CallJobState, taskID: UUID?)
}

public struct SwarmAgent: Equatable, Sendable, Codable {
    public let id: SwarmSpecialist
    public internal(set) var contextTaskID: UUID?
    public fileprivate(set) var lastCompletedJobID: String?
    public internal(set) var contextArtifact: SwarmArtifact?
    public internal(set) var contextBotID: UUID?
}

@MainActor
@Observable
public final class SwarmRuntime {
    public static let historyLimit = 128
    public internal(set) var namespace: UUID?
    public private(set) var research = SwarmAgent(id: .research)
    public private(set) var coding = SwarmAgent(id: .coding)
    public private(set) var messages: [SwarmMessage] = []
    @ObservationIgnored private var handedOff: Set<String> = []

    public init() {}

    func restore(research: SwarmAgent, coding: SwarmAgent) {
        self.research = research
        self.coding = coding
    }

    func context(for botID: UUID?) -> UUID? {
        if let owner = research.contextBotID { return owner == botID ? research.contextTaskID : nil }
        return botID == nil || botID == BotCatalog.researchID ? research.contextTaskID : nil
    }

    func plan(for lane: CallJobLane, botID: UUID? = nil) -> CallJobStart {
        switch lane {
        case .research:
            if let parent = context(for: botID) { return .followUpResearch(parent) }
            return .freshResearch
        case .coding:
            return .coding
        }
    }

    func handoff(_ job: CallJob, plan: CallJobStart? = nil) -> SwarmHandoff? {
        guard job.state == .running, handedOff.insert(job.id).inserted else { return nil }
        let message = SwarmHandoff(jobID: job.id, openingID: job.openingID, identity: namespace.map { SwarmJobIdentity(namespace: $0, job: job.durableID) }, specialist: SwarmSpecialist(lane: job.lane), plan: plan ?? self.plan(for: job.lane, botID: job.botAssignment?.botID))
        append(.handoff(message))
        return message
    }

    func hasHandoff(_ id: String) -> Bool { handedOff.contains(id) }

    func reopen(_ id: String) {
        handedOff.remove(id)
    }

    func restoreResearchContext(_ taskID: UUID) {
        research.contextTaskID = taskID
        research.contextBotID = nil
    }

    func finish(_ job: CallJob) {
        handedOff.remove(job.id)
        let specialist = SwarmSpecialist(lane: job.lane)
        if job.state == .done {
            switch specialist {
            case .research:
                if let taskID = job.taskID { research.contextTaskID = taskID; research.contextBotID = job.botAssignment?.botID }
                research.lastCompletedJobID = job.id
            case .coding:
                coding.lastCompletedJobID = job.id
            }
        }
        append(.reply(jobID: job.id, specialist: specialist, state: job.state, taskID: job.taskID))
    }

    private func append(_ message: SwarmMessage) {
        messages.append(message)
        if messages.count > Self.historyLimit {
            messages.removeFirst(messages.count - Self.historyLimit)
        }
    }
}
