import Foundation

extension SelfTest {
    @MainActor static let modeSlot23: [SelfTestMode] = [
        SelfTestMode("--work-receipt", ci: []) { try await workReceiptCheck() },
        SelfTestMode("--work-receipt-write", ci: []) { try await workReceiptWriteCheck() },
        SelfTestMode("--task-outputs", ci: [.laneE]) { try await taskOutputsCheck() },
        SelfTestMode("--attention", ci: []) { try await attentionCheck() },
    ]
}
