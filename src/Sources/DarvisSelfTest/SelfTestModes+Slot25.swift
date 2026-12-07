import Foundation

extension SelfTest {
    @MainActor static let modeSlot25: [SelfTestMode] = [
        SelfTestMode("--agent-workspace", ci: []) { try await agentWorkspaceCheck() },
        SelfTestMode("--agent-control-plane", ci: [.laneB]) { try await agentControlPlaneCheck() },
        SelfTestMode("--machine-handoff", ci: [.laneB]) { try await machineHandoffCheck() },
        SelfTestMode("--restore-point", ci: []) { try await restorePointCheck() },
        SelfTestMode("--terminal-handoff", ci: []) { try await terminalHandoffCheck() },
    ]
}
