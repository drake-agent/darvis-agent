import Foundation

extension SelfTest {
    @MainActor static let modeSlot05: [SelfTestMode] = [
        SelfTestMode("--work-draft", ci: [.laneE]) { try await workDraftCheck() },
        SelfTestMode("--work-plan-text", ci: [.laneE]) { try await workPlanTextCheck() },
        SelfTestMode("--phone-voice", ci: [.laneD]) { try await phoneVoiceCheck() },
        SelfTestMode("--phone-voice-network", ci: [.laneD]) { try await phoneVoiceNetworkCheck() },
        SelfTestMode("--xai-reconnect-policy", ci: [.laneD]) { try await xaiReconnectPolicyCheck() },
        SelfTestMode("--phone-call-wake", ci: [.laneD]) { try await phoneCallWakeCheck() },
        SelfTestMode("--phone-understanding", ci: [.laneD]) { try await phoneUnderstandingCheck() },
        SelfTestMode("--phone-addressee", ci: [.laneD]) { try await phoneAddresseeCheck() },
        SelfTestMode("--bluey", ci: [.laneE]) { try await blueyCheck() },
        SelfTestMode("--mac-presence", ci: [.laneB, .traceIsolation]) { try await macPresenceCheck() },
        SelfTestMode("--capture-selection", ci: [.laneD]) { try captureSelectionModeCheck() },
    ]
}
