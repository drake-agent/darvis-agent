import Foundation

extension SelfTest {
    @MainActor static let modeSlot06: [SelfTestMode] = [
        SelfTestMode("--point-ask", ci: [.laneD]) { try await pointAskCheck() },
        SelfTestMode("--redline", ci: []) { try redlineCheck(); try redlineCallCheck(); try await redlinePasteCheck() },
        SelfTestMode("--fast-intent", ci: []) { try await fastIntentCheck() },
    ]
}
