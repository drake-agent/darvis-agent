import Foundation

extension SelfTest {
    @MainActor static let modeSlot26: [SelfTestMode] = [
        SelfTestMode("--conversation", ci: [.laneE]) { try await conversationCheck() },
        SelfTestMode("--conversation-streaming", ci: [.laneE]) { try await conversationStreamingCheck() },
        SelfTestMode("--conversation-context", ci: []) { try await conversationContextCheck() },
        SelfTestMode("--app-control", ci: [.laneD]) { try await appControlCheck() },
        SelfTestMode("--window-tiling", ci: [.laneD]) { try await windowTilingCheck() },
        SelfTestMode("--network-server-headless", ci: [.laneE]) { try networkServerHeadlessCheck() },
        SelfTestMode("--network-server", ci: []) { try await networkServerCheck() },
        SelfTestMode("--timing", ci: [.laneD]) { try await timingCheck() },
        SelfTestMode("--claude", ci: [.laneB]) { try await claudeCheck() },
        SelfTestMode("--claude-failure-reasons", ci: [.laneB]) { try await claudeFailureReasonCheck() },
        SelfTestMode("--instruction-changes", ci: [.laneB]) { try await instructionChangesCheck() },
        SelfTestMode("--agent-modes", ci: [.laneB]) { try await agentModesCheck() },
        SelfTestMode("--halo-plugins", ci: []) { try await haloPluginsCheck() },
    ]
}
