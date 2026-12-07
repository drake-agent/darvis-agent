import Foundation

extension SelfTest {
    @MainActor static let modeSlot02: [SelfTestMode] = [
        SelfTestMode("--action-ledger", ci: [.laneD]) { try await actionLedgerCheck() },
        SelfTestMode("--approval-binding", ci: [.laneD]) { try await approvalBindingCheck() },
        SelfTestMode("--approval-races", ci: [.laneD]) { try await approvalRacesCheck() },
    ]
}
