import Foundation

extension SelfTest {
    @MainActor static let modeSlot31: [SelfTestMode] = [
        SelfTestMode("--keep-going", ci: [.laneD]) { try await keepGoingCheck() },
        SelfTestMode("--steer", ci: [.laneE]) { try await steerCheck() },
        SelfTestMode("--design-rules", ci: []) { try await designRulesCheck() },
        SelfTestMode("--character-cpu-frame", ci: [.laneE]) { try characterCPUFrameCheck() },
        SelfTestMode("--trace-timeline", ci: [.laneE]) { try traceTimelineCheck() },
        SelfTestMode("--prompt-parts", ci: [.laneE]) { try promptPartsCheck(); print("DARVIS_PROMPT_PARTS_OK") },
        SelfTestMode("--inactivity", ci: [.laneD]) { try await inactivityCheck() },
    ]
}
