import Foundation

extension SelfTest {
    @MainActor static let modeSlot24: [SelfTestMode] = [
        SelfTestMode("--coding-fan-in", ci: []) { try await codingFanInCheck() },
        SelfTestMode("--coding-variants", ci: [.laneE]) { try await codingVariantsCheck() },
        SelfTestMode("--compare-run", ci: []) { try await compareRunCheck() },
        SelfTestMode("--local-ask", ci: []) { try await localAskCheck() },
        SelfTestMode("--agent-inbox", ci: []) { try await agentInboxCheck() },
        SelfTestMode("--phone-task-list", ci: []) { try phoneTaskListCheck() },
        SelfTestMode("--phone-duo-split", ci: []) { try phoneDuoSplitCheck() },
        SelfTestMode("--phone-today", ci: []) { try await phoneTodayCheck() },
        SelfTestMode("--phone-chat-cards", ci: []) { try await phoneChatCardsCheck() },
        SelfTestMode("--agent-permission", ci: []) { try await agentPermissionCheck() },
        SelfTestMode("--agent-hook-ask-done", ci: []) { try await agentHookAskDoneCheck() },
        SelfTestMode("--agent-push", ci: []) { try await agentPushCheck() },
        SelfTestMode("--task-activity-push", ci: []) { try await taskActivityPushCheck() },
        SelfTestMode("--received-resume", ci: []) { try await receivedResumeCheck() },
        SelfTestMode("--soul-note", ci: []) { try await soulNoteCheck() },
        SelfTestMode("--phone-outbox", ci: []) { try await phoneOutboxCheck() },
    ]
}
