import Foundation

extension SelfTest {
    @MainActor static let modeSlot29: [SelfTestMode] = [
        SelfTestMode("--approval", ci: [.laneB]) { try await approvalCheck() },
        SelfTestMode("--approval-rules", ci: [.traceIsolation]) { try await approvalRulesCheck() },
    ]
}
