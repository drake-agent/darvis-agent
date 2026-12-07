import Foundation

extension SelfTest {
    @MainActor static let modeSlot01: [SelfTestMode] = [
        SelfTestMode("--answer-reactions", ci: [.laneE]) { try await MainActor.run { try answerReactionsCheck() } },
        SelfTestMode("--audio-path", ci: []) { try audioPathCheck() },
        SelfTestMode("--bot-profiles", ci: [.laneE]) { try await botProfileCheck() },
    ]
}
