import Foundation

extension SelfTest {
    @MainActor static let modeSlot15: [SelfTestMode] = [
        SelfTestMode("--call-stop", ci: [.laneB, .traceIsolation]) { try await callStopCheck() },
        SelfTestMode("--turn-deadline", ci: []) { try turnDeadlineCheck() },
        SelfTestMode("--luna-confirm-lock", ci: []) { try await lunaConfirmLockCheck() },
        SelfTestMode("--luna-timeout-card", ci: []) { try await lunaTimeoutCardCheck() },
        SelfTestMode("--luna-stale-accept", ci: []) { try await lunaStaleAcceptCheck() },
        SelfTestMode("--luna-tools-ran", ci: []) { try await lunaToolsRanCheck() },
        SelfTestMode("--accessibility-grant", ci: [.laneD]) { try accessibilityGrantCheck() },
        SelfTestMode("--vm-faults", ci: [.laneE]) { try await viewModelFaultsCheck() },
        SelfTestMode("--front-desk", ci: [.laneB, .traceIsolation]) { try await frontDeskCheck() },
        SelfTestMode("--composer-light", ci: [.laneE]) { try composerLightCheck() },
        SelfTestMode("--notch-follow-target", ci: [.laneE]) { try await MainActor.run { try notchFollowTargetCheck() } },
        SelfTestMode("--thought-memo", ci: [.laneE]) { try await thoughtMemoCheck() },
        SelfTestMode("--thought-transcript-render", ci: []) { try thoughtTranscriptRenderCheck() },
        SelfTestMode("--engine-writers", ci: [.laneD]) { try await engineWritersCheck() },
        SelfTestMode("--phone-thoughts", ci: [.laneD]) { try await phoneThoughtsCheck() },
        SelfTestMode("--meeting-record", ci: []) { try await meetingRecordCheck() },
        SelfTestMode("--meeting-copilot", ci: [.laneE]) { try await meetingCopilotCheck() },
        SelfTestMode("--call-recap", ci: [.laneE]) { try callRecapCheck(); try await callJobSummaryHoldCheck(); try await callRecapNamedLineCheck() },
    ]
}
