import Foundation

extension TaskStore {
    public func setCodexSummary(_ id: UUID, result: String, summary: CodexSummary) throws {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw DarvisError.missingTask }
        guard records[index].kind == .codex, records[index].status == .completed, records[index].result == result,
              (summary.text?.utf8.count ?? 0) <= 6000, (summary.model?.utf8.count ?? 0) <= 200,
              (summary.note?.utf8.count ?? 0) <= 1024 else { throw DarvisError.invalidTransition }
        var next = records
        next[index].codexSummary = summary
        next[index].updatedAt = Date()
        try persist(next)
        records = next
    }
}
