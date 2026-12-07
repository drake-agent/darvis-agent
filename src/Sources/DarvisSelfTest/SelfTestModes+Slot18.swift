import Foundation

extension SelfTest {
    @MainActor static let modeSlot18: [SelfTestMode] = [
        SelfTestMode("--dispatch-coding", ci: [.laneE]) { try await dispatchCodingCheck() },
    ]
}
