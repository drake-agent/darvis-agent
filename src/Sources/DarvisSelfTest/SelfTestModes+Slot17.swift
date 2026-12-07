import Foundation

extension SelfTest {
    @MainActor static let modeSlot17: [SelfTestMode] = [
        SelfTestMode("--guest-learn", ci: [.laneE]) { try await guestLearnCheck() },
        SelfTestMode("--voice-settings", ci: [.laneE]) { try await voiceSettingsCheck() },
        SelfTestMode("--dasks-window", ci: [.laneE]) { try await dasksWindowCheck() },
        SelfTestMode("--dasks-turns", ci: [.laneB]) { try await dasksTurnsCheck() },
        SelfTestMode("--dasks-questions", ci: [.laneB]) { try await dasksQuestionsCheck() },
        SelfTestMode("--decision-ping", ci: []) { try await decisionPingCheck() },
        SelfTestMode("--decision-push", ci: []) { try await decisionPushCheck() },
        SelfTestMode("--home-deck", ci: [.laneE]) { try await homeDeckCheck() },
        SelfTestMode("--dasks-report-back", ci: [.laneE]) { try await dasksReportBackCheck() },
        SelfTestMode("--sub-sessions", ci: [.laneE]) { try await subSessionsCheck() },
    ]
}
