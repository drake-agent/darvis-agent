import Foundation

extension SelfTest {
    @MainActor static let modeSlot21: [SelfTestMode] = [
        SelfTestMode("--coding-intent", ci: [.laneE]) { try codingIntentCheck() },
        SelfTestMode("--coding-question", ci: []) { try codingQuestionCheck() },
        SelfTestMode("--call-route-fix", ci: []) { try await callRouteFixCheck() },
        SelfTestMode("--codex-decline", ci: []) { try await codexDeclineCheck() },
        SelfTestMode("--canvas-board", ci: []) { try await canvasBoardCheck() },
        SelfTestMode("--canvas-brief", ci: []) { try canvasBoardBriefCheck() },
        SelfTestMode("--canvas-layout", ci: []) { try canvasLayoutContextCheck() },
        SelfTestMode("--canvas-since-look", ci: [.laneD]) { try canvasSinceLookCheck() },
        SelfTestMode("--conversation-tools", ci: [.laneE]) { try await conversationToolsCheck() },
        SelfTestMode("--memory-tool-gate", ci: [.laneE]) { try await memoryToolGateCheck() },
        SelfTestMode("--memory-provider", ci: [.laneE]) { try await memoryProviderCheck() },
        SelfTestMode("--irreversible-gate", ci: [.laneE]) { try await irreversibleGateCheck() },
        SelfTestMode("--own-window-click", ci: [.laneD]) { try await ownWindowClickCheck() },
        SelfTestMode("--outbound-refusal", ci: [.laneB]) { try await outboundRefusalCheck() },
        SelfTestMode("--settings-pin", ci: [.laneE]) { try await settingsPinCheck() },
        SelfTestMode("--settings-index", ci: [.laneE]) { try settingsIndexCheck() },
        SelfTestMode("--coding-stop-cascade", ci: [.laneB]) { try await codingStopCascadeCheck() },
        SelfTestMode("--worker-ledger", ci: [.laneB]) { try await workerLedgerCheck() },
        SelfTestMode("--stop-cascade", ci: [.laneE]) { try await stopCascadeCheck() },
        SelfTestMode("--soul-file", ci: []) { try soulFileCheck() },
        SelfTestMode("--memory-tidy", ci: []) { try memoryTidyCheck() },
        SelfTestMode("--copy-lint-write-baseline", ci: []) { try copyLintCheck(writeBaseline: true) },
        SelfTestMode("--copy-lint", ci: []) { try copyLintCheck() },
        SelfTestMode("--question-gate", ci: []) { try await questionGateCheck() },
        SelfTestMode("--agent-outcome", ci: []) { try await agentOutcomeCheck() },
    ]
}
