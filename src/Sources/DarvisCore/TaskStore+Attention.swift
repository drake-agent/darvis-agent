import Foundation

extension TaskStore {
    @discardableResult
    public func setAttention(_ id: UUID, verdict: AttentionVerdict) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        let current = records[index]
        guard Attention.eligible(current), current.attention == nil else { return false }
        guard (verdict.kind == .look) == (verdict.reason != nil), verdict.answer == nil, verdict.judgedAt != nil else { throw DarvisError.invalidRequest }
        var next = records
        next[index].attention = verdict
        try persist(next)
        records = next
        return true
    }

    @discardableResult
    public func answerSpot(_ id: UUID, answer: AttentionVerdict.Answer, now: Date = Date()) throws -> Bool {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard var verdict = records[index].attention, verdict.kind == .spot, verdict.answer == nil else { return false }
        verdict.answer = answer
        verdict.answeredAt = now
        var next = records
        next[index].attention = verdict
        try persist(next)
        records = next
        return true
    }
}
