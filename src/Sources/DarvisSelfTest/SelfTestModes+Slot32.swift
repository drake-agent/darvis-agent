import Foundation

extension SelfTest {
    @MainActor static let modeSlot32: [SelfTestMode] = [
        SelfTestMode("--recovery", ci: [.laneD]) { try await recoveryCheck() },
        SelfTestMode("--continue-run", ci: [.laneD]) { try await continueRunCheck() },
        SelfTestMode("--auto-continue", ci: [.laneD]) { try await autoContinueCheck() },
    ]
}
