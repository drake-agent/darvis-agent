import Foundation

extension SelfTest {
    @MainActor static let modeSlot04: [SelfTestMode] = [
        SelfTestMode("--screen-grounding", ci: []) { try await screenGroundingCheck() },
    ]
}
