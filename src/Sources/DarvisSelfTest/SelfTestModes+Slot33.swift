import Foundation

extension SelfTest {
    @MainActor static let modeSlot33: [SelfTestMode] = [
        SelfTestMode("--codex-input", ci: [.laneB]) { try await codexInputCheck() },
        SelfTestMode("--ui-words", ci: []) { try uiWordsCheck() },
        SelfTestMode("--hold-to-talk-copy", ci: []) { try holdToTalkCopyCheck() },
    ]
}
