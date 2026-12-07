import Foundation

extension SelfTest {
    @MainActor static let modeSlot12: [SelfTestMode] = [
        SelfTestMode("--trace-cli", ci: []) { try await traceCLICheck() },
    ]
}
