import Foundation

extension SelfTest {
    @MainActor static let modeSlot20: [SelfTestMode] = [
        SelfTestMode("--memory", ci: [.laneE]) { try await memoryCheck() },
        SelfTestMode("--child-process", ci: []) { try await childProcessCheck() },
        SelfTestMode("--session-readers", ci: [.laneE]) { try await sessionReaderPoolCheck() },
        SelfTestMode("--hung-child", ci: []) { try await hungChildCheck() },
        SelfTestMode("--live-pages", ci: []) { try await livePagesCheck() },
    ]
}
