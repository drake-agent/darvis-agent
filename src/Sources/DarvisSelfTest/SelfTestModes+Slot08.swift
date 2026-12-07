import Foundation

extension SelfTest {
    @MainActor static let modeSlot08: [SelfTestMode] = [
        SelfTestMode("--model-choice", ci: [.laneE]) { try await modelChoiceCheck() },
        SelfTestMode("--machine-registry", ci: [.laneD]) { try await machineRegistryCheck() },
        SelfTestMode("--guest-profile", ci: [.laneE]) { try await guestProfileCheck() },
        SelfTestMode("--user-profile", ci: [.laneE]) { try await userProfileCheck() },
        SelfTestMode("--chrome-connect", ci: [.laneE]) { try await chromeConnectCheck() },
        SelfTestMode("--chrome-interaction", ci: [.laneE]) { try await chromeInteractionCheck() },
    ]
}
