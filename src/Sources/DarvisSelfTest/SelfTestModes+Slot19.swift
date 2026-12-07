import Foundation

extension SelfTest {
    @MainActor static let modeSlot19: [SelfTestMode] = [
        SelfTestMode("--acp-worker", ci: [.laneE]) { try await acpWorkerCheck() },
        SelfTestMode("--running-sessions", ci: []) { try await runningSessionsCheck() },
        SelfTestMode("--claude-steer", ci: []) { try await claudeSteerCheck() },
        SelfTestMode("--session-adopt", ci: []) { try await sessionAdoptCheck() },
        SelfTestMode("--live-codex-sessions", ci: []) { try await liveCodexSessionsCheck() },
        SelfTestMode("--signal-watch", ci: [.laneE]) { try await signalWatchCheck() },
        SelfTestMode("--task-pr-follow", ci: []) { try await taskPRFollowCheck() },
        SelfTestMode("--task-detail", ci: []) { try await taskDetailCheck() },
        SelfTestMode("--pr-ci-cards", ci: []) { try await prCICardCheck() },
        SelfTestMode("--chat-status-cards", ci: []) { try await chatStatusCardCheck() },
        SelfTestMode("--pr-line-note", ci: []) { try await prLineNoteCheck() },
        SelfTestMode("--plate-offers", ci: []) { try await plateOffersCheck() },
        SelfTestMode("--plan-usage", ci: []) { try await planUsageCheck() },
        SelfTestMode("--keychain", ci: []) { try await keychainCheck() },
        SelfTestMode("--agent-connect", ci: [.laneE]) { try await agentConnectCheck() },
        SelfTestMode("--main-convo-model", ci: [.laneE]) { try await mainConvoModelCheck() },
        SelfTestMode("--model-pick", ci: [.laneE]) { try await modelPickCheck() },
        SelfTestMode("--claude-project-folder", ci: []) { try await claudeProjectFolderCheck() },
        SelfTestMode("--screen-ocr", ci: []) { try screenOCRCheck() },
    ]
}
