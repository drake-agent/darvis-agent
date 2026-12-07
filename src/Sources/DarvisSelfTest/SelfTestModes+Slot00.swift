import Foundation

extension SelfTest {
    @MainActor static let modeSlot00: [SelfTestMode] = [
        SelfTestMode("--runtime-p1", ci: [.laneE]) { try await runtimeP1Check() },
        SelfTestMode("--call-submit-retry", ci: [.laneE]) { try await callSubmitRetryCheck() },
        SelfTestMode("--task-index", ci: []) { try await taskIndexCheck() },
        SelfTestMode("--detached-dock", ci: []) { try detachedDockCheck() },
        SelfTestMode("--composer-mode", ci: []) { try await composerModeCheck() },
    ]
}
