import Foundation

extension SelfTest {
    @MainActor static let modeSlot34: [SelfTestMode] = [
        SelfTestMode("--chrome-tab", ci: [.laneD]) { try await chromeTabCheck() },
        SelfTestMode("--chrome-bridge-auth", ci: []) { try await chromeBridgeAuthCheck() },
        SelfTestMode("--reader", ci: [.laneE]) { try await readerCheck() },
        SelfTestMode("--browser", ci: [.laneE]) { try await browserCheck() },
        SelfTestMode("--transport", ci: [.laneD]) { try await transportCheck() },
        SelfTestMode("--rpc", ci: [.laneD]) { try await rpcCheck() },
        SelfTestMode("--invariants", ci: [.laneD]) { try await invariantsCheck() },
        SelfTestMode("--decision-tray", ci: [.laneE]) { try await decisionTrayCheck() },
        SelfTestMode("--canvas-deliverable", ci: [.laneE]) { try await canvasDeliverableCheck() },
        SelfTestMode("--canvas-browser", ci: [.laneE]) { try await canvasBrowserCheck() },
        SelfTestMode("--dasks-triage", ci: [.laneE]) { try await dasksBatchTriageCheck() },
        SelfTestMode("--external-connectors", ci: []) { try await externalConnectorsCheck() },
        SelfTestMode("--background-ax", ci: []) { try await backgroundAXCheck() },
        SelfTestMode("--instant-orchestrator", ci: [.laneE]) { try await instantOrchestratorCheck() },
    ]
}
