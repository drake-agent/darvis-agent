import Foundation

extension SelfTest {
    @MainActor static let modeSlot13: [SelfTestMode] = [
        SelfTestMode("--trace", ci: [.traceIsolation]) { try await traceCheck() },
        SelfTestMode("--call-work", ci: [.laneB, .traceIsolation]) { try await callWorkCheck() },
        SelfTestMode("--call-lite", ci: [.laneE]) { try await callLiteCheck() },
        SelfTestMode("--call-canvas", ci: [.laneE]) { try await callCanvasCheck() },
        SelfTestMode("--canvas-top-bar", ci: []) { try await callCanvasTopBarCheck() },
        SelfTestMode("--canvas-detail", ci: []) { try await canvasDetailCheck() },
        SelfTestMode("--canvas-node-shape", ci: [.laneE]) { try await canvasNodeShapeCheck() },
        SelfTestMode("--canvas-element-edit", ci: [.laneE]) { try canvasElementEditCheck() },
        SelfTestMode("--canvas-ask", ci: [.laneE]) { try await canvasAskCheck() },
        SelfTestMode("--canvas-viewport", ci: [.laneE]) { try await canvasViewportCheck() },
        SelfTestMode("--canvas-skeleton", ci: [.laneE]) { try await canvasSkeletonCheck() },
        SelfTestMode("--app-preview", ci: [.laneE]) { try await appPreviewCheck() },
        SelfTestMode("--code-trace", ci: [.laneD]) { try await codeTraceCheck() },
        SelfTestMode("--canvas-diagram", ci: []) { try await canvasDiagramCheck() },
        SelfTestMode("--canvas-diagram-examples", ci: []) { try await canvasDiagramExamplesCheck() },
        SelfTestMode("--canvas-mark", ci: []) { try canvasMarkCheck(); try canvasTextMarkCheck(); try await cardWorktreeCheck() },
        SelfTestMode("--call-jobs", ci: [.laneB, .traceIsolation]) { try await callJobsCheck() },
        SelfTestMode("--call-pool", ci: [.laneB, .traceIsolation]) { try await callPoolCheck() },
        SelfTestMode("--swarm-persistence", ci: [.laneE]) { try await swarmPersistenceFailureCheck() },
        SelfTestMode("--swarm", ci: []) { try await swarmCheck() },
        SelfTestMode("--swarm-restart", ci: [.laneE]) { try await swarmRestartCheck() },
        SelfTestMode("--swarm-commit", ci: [.laneE]) { try await swarmCommitBoundaryCheck() },
        SelfTestMode("--call-steer", ci: [.laneB, .traceIsolation]) { try await callSteerCheck() },
        SelfTestMode("--call-results", ci: [.laneB, .traceIsolation]) { try await callResultsCheck(); try await callUnheardRetentionCheck(); try await callSpeechCheck() },
        SelfTestMode("--call-speech", ci: [.laneB, .traceIsolation]) { try await callSpeechCheck() },
        SelfTestMode("--voice-state", ci: [.laneB]) { try await voiceStateCheck() },
        SelfTestMode("--barge-in-duck", ci: [.laneD]) { try await bargeInDuckCheck() },
        SelfTestMode("--live-dictation", ci: [.laneB]) { try await liveDictationCheck() },
    ]
}
