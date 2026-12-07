import Foundation

extension SelfTest {
    @MainActor static let modeSlot14: [SelfTestMode] = [
        SelfTestMode("--dictation", ci: []) { try await dictationCheck() },
        SelfTestMode("--call-wrapup", ci: [.laneB, .traceIsolation]) { try await callWrapCheck() },
        SelfTestMode("--call-stt", ci: [.laneE]) { try await callSttCheck() },
        SelfTestMode("--call-visible", ci: [.laneB, .traceIsolation]) { try await callVisibleCheck() },
        SelfTestMode("--call-intake", ci: [.laneB]) { try await callIntakeCheck() },
        SelfTestMode("--call-turn-taking", ci: [.laneB]) { try await callTurnTakingCheck() },
        SelfTestMode("--health-check", ci: [.laneD]) { try await healthCheckCheck() },
        SelfTestMode("--health-check-regress", ci: [.laneD]) { try await healthCheckRegressCheck() },
        SelfTestMode("--health-login-quiet", ci: [.laneD]) { try await healthLoginQuietCheck() },
    ]
}
