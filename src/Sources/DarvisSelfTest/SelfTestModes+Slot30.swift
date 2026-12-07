import Foundation

extension SelfTest {
    @MainActor static let modeSlot30: [SelfTestMode] = [
        SelfTestMode("--routines", ci: [.laneE]) { try await routinesCheck() },
        SelfTestMode("--routine-quiet", ci: []) { try await routineQuietCheck() },
        SelfTestMode("--goals", ci: []) { try await goalsCheck() },
        SelfTestMode("--darvis-self", ci: []) { try await darvisSelfCheck() },
        SelfTestMode("--playbooks", ci: []) { try await playbooksCheck() },
        SelfTestMode("--routine-history", ci: []) { try await routineHistoryCheck() },
        SelfTestMode("--agent-waits", ci: []) { try await agentWaitsCheck() },
        SelfTestMode("--triggers", ci: []) { try await triggersCheck(); try await triggerReviewCheck() },
        SelfTestMode("--gate-p1", ci: [.laneE]) { try await gateP1Check() },
        SelfTestMode("--steer-after", ci: [.laneE]) { try await steerAfterCheck() },
    ]
}
