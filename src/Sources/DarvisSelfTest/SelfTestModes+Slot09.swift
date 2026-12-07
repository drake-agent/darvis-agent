import Foundation

extension SelfTest {
    @MainActor static let modeSlot09: [SelfTestMode] = [
        SelfTestMode("--secure-form", ci: []) { try await secureFormCheck() },
        SelfTestMode("--agent-conversation", ci: [.laneE]) { try await agentConversationCheck() },
        SelfTestMode("--agent-session-bridge", ci: [.laneE]) { try await agentSessionBridgeCheck() },
        SelfTestMode("--standing-approval", ci: [.laneE]) { try await standingApprovalCheck() },
        SelfTestMode("--approval-scope", ci: [.laneE]) { try await approvalScopeCheck() },
        SelfTestMode("--claude-approval", ci: [.laneB]) { try await claudeApprovalCheck() },
    ]
}
