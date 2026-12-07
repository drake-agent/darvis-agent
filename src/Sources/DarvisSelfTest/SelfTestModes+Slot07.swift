import Foundation

extension SelfTest {
    @MainActor static let modeSlot07: [SelfTestMode] = [
        SelfTestMode("--intent", ci: [.laneE]) { try await intentCheck() },
    ]
}
