import Foundation

extension TaskStore {
    public func markSteerAfterSentInSession(_ id: UUID, noteID: UUID) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }),
              let noteIndex = records[index].steerNotes?.firstIndex(where: { $0.id == noteID }) else { throw DarvisError.missingTask }
        let note = records[index].steerNotes![noteIndex]
        guard records[index].kind == .acp, note.isWaiting, note.deliveryStartedAt == nil else { return false }
        var next = records
        let now = Date()
        next[index].steerNotes?[noteIndex].deliveryStartedAt = now
        next[index].steerNotes?[noteIndex].sentAt = now
        next[index].updatedAt = now
        try persist(next)
        records = next
        return true
    }
}
