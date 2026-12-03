import Foundation
import DarvisCore

extension HostClient {
    @discardableResult
    public func autoContinuePass(now: Date = Date(), usage: PlanUsageSnapshot = .empty) async -> [TaskRecord] {
        guard !autoContinuePassing else { return [] }
        autoContinuePassing = true
        defer { autoContinuePassing = false }
        if (try? await store.endOverdueWaits(now: now)) == true { notifyChanged() }
        var continued: [TaskRecord] = []
        var tries = 0
        for candidate in AutoContinue.due(await store.all(), now: now, usage: usage, limit: .max) where tries < AutoContinue.perPass {
            guard AutoContinue.waits(candidate, in: await store.all()) else { continue }
            do {
                tries += 1
                let record = try await continueRun(candidate.id, answer: nil, requestID: AutoContinue.requestID(for: candidate.id), automatic: true)
                if record.id != candidate.id { continued.append(record) }
            } catch {
                let reason = error.localizedDescription
                if reason.contains(Self.autoContinueProjectHeld) { tries -= 1 }
                if Self.autoContinueRetries.contains(where: reason.contains) { continue }
                if (try? await store.failAutoContinue(candidate.id, reason: AutoContinue.failureReason(reason))) == true { notifyChanged() }
            }
        }
        return continued
    }

    static let autoContinueRetries = ["작업 기록 준비하는 중", "이전 실행 종료·기록 저장 먼저 확인", autoContinueProjectHeld,
                                      AutoContinue.cancelledLine]
    static let autoContinueProjectHeld = "허용 안 된 프로젝트"

    public func cancelAutoContinue(_ id: UUID, requestID: UUID) async throws -> TaskRecord {
        try beginMigrationOperation(admission: true)
        defer { migrationOperations -= 1 }
        let record = try await store.cancelAutoContinue(id)
        notifyChanged()
        return acknowledged(record)
    }
}
