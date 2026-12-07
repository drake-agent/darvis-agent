import Foundation

extension SelfTest {
    @MainActor static let modeSlot28: [SelfTestMode] = [
        SelfTestMode("--research-followup", ci: []) { try await researchFollowUpCheck() },
        SelfTestMode("--aside", ci: []) { try await asideCheck() },
        SelfTestMode("--public-page-pin", ci: []) { try await publicPagePinCheck() },
        SelfTestMode("--local-research", ci: []) { try await localResearchCheck() },
        SelfTestMode("--research", ci: [.laneE]) { try await researchCheck() },
    ]
}
