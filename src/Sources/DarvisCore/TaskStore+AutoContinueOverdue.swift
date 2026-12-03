import Foundation

extension TaskStore {
    public func endOverdueWaits(now: Date) throws -> Bool {
        let overdue = Set(AutoContinue.overdue(records, now: now).filter { $0.autoContinueStored != true }.map(\.id))
        guard !overdue.isEmpty else { return false }
        var next = records
        for index in next.indices where overdue.contains(next[index].id) {
            next[index].autoContinueFailure = AutoContinue.overdueReason
            next[index].updatedAt = Date()
        }
        try persist(next)
        records = next
        return true
    }
}
