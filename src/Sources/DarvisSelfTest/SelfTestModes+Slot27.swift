import Foundation

extension SelfTest {
    @MainActor static let modeSlot27: [SelfTestMode] = [
        SelfTestMode("--computer-actions", ci: []) { try await computerActionsCheck() },
        SelfTestMode("--computer-lease", ci: []) { try await computerLeaseCheck() },
        SelfTestMode("--screen-lease", ci: []) { try await screenLeaseCheck() },
        SelfTestMode("--screen-lease-reentry", ci: []) { try await screenLeaseReentryCheck() },
        SelfTestMode("--codex-flow", ci: [.laneB]) { try await codexFlowCheck() },
        SelfTestMode("--research-open", ci: [.laneD]) { try await researchOpenCheck() },
    ]
}
