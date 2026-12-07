import Foundation

extension SelfTest {
    @MainActor static let modeSlot22: [SelfTestMode] = [
        SelfTestMode("--cross-review", ci: []) { try await crossReviewCheck() },
        SelfTestMode("--team-run", ci: [.laneD]) { try await teamRunCheck() },
    ]
}
