import Foundation

extension SelfTest {
    @MainActor static let modeSlot33: [SelfTestMode] = [
        SelfTestMode("--codex-input", ci: [.laneB]) { try await codexInputCheck() },
    ]
}
