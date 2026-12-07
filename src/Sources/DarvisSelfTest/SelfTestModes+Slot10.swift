import Foundation

extension SelfTest {
    @MainActor static let modeSlot10: [SelfTestMode] = [
        SelfTestMode("--credential-filter", ci: [.laneE]) { try credentialFilterCheck() },
        SelfTestMode("--store-protection", ci: [.pinsC]) { try storeProtectionCheck(); try await sessionFileProtectionCheck() },
        SelfTestMode("--task-store-archive-regress", ci: [.pinsC]) { try await taskStoreArchiveRegressCheck() },
        SelfTestMode("--task-store-archive", ci: [.pinsC]) { try await taskStoreArchiveCheck() },
        SelfTestMode("--secret-vectors", ci: []) { try await secretVectorsCheck() },
        SelfTestMode("--secret-rule", ci: [.laneE]) { try await secretRuleCheck() },
        SelfTestMode("--fixed-bug-properties", ci: [.laneE]) { try fixedBugPropertiesCheck() },
        SelfTestMode("--coding-secret", ci: [.laneE]) { try await codingSecretCheck() },
        SelfTestMode("--task-migration", ci: [.pinsC]) { try await taskMigrationCheck() },
        SelfTestMode("--storage-startup", ci: [.laneE]) { try await storageStartupCheck() },
    ]
}
