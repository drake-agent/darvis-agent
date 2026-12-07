import Foundation

extension SelfTest {
    @MainActor static let modeSlot03: [SelfTestMode] = [
        SelfTestMode("--mission", ci: [.laneB]) { try await missionCheck() },
        SelfTestMode("--mission-window", ci: [.laneB]) { try await missionWindowCheck() },
        SelfTestMode("--preview-actions", ci: [.laneD]) { try await previewActionsCheck() },
        SelfTestMode("--mission-redirect", ci: [.laneE]) { try await missionRedirectCheck() },
        SelfTestMode("--mission-url-policy", ci: [.laneE]) { try missionURLPolicyRegressCheck(); try await missionURLPolicyCheck() },
        SelfTestMode("--mission-child", ci: []) { try await missionChildRegressCheck(); try await missionChildCheck() },
        SelfTestMode("--work-plan", ci: [.laneE]) { try await workPlanCheck() },
        SelfTestMode("--bot-reference", ci: [.laneE]) { try await botReferenceCheck() },
        SelfTestMode("--bot-conversation", ci: [.laneB]) { try await botConversationCheck() },
        SelfTestMode("--reading-focus", ci: [.laneB]) { try await nativeReadingFocusRulesCheck() },
    ]
}
