import Foundation

extension TaskStore {
    public func comparePending() -> Bool {
        records.contains { $0.compare != nil && $0.compareOutcome == nil }
    }

    public func summarizeCompare(group: UUID, tasks: [UUID], synthesis: String, recommended: Int?, line: String, noteID: UUID,
                                 now: Date = Date()) throws -> FanInWrite? {
        guard !synthesis.isEmpty, synthesis.utf8.count <= 2_000, !line.isEmpty, line.utf8.count <= 3_000 else { throw DarvisError.invalidRequest }
        let members = records.indices.filter { records[$0].compare?.group == group && records[$0].dispatchedBy != nil }
        guard let turn = members.first.flatMap({ records[$0].dispatchedBy }), Set(members.map { records[$0].id }) == Set(tasks),
              members.allSatisfy({ records[$0].compareOutcome == nil && records[$0].status.isTerminal }) else { return nil }
        var next = records
        for index in members { next[index].compareOutcome = CompareOutcome(synthesis: synthesis, recommended: recommended, summarizedAt: now) }
        var write = FanInWrite(lineRecord: nil, chain: nil)
        if let target = lineTarget(turn: turn), let index = next.firstIndex(where: { $0.id == target.record }) {
            let note = ConversationMessage(id: noteID, role: .system, text: line, createdAt: now)
            next[index].messages.append(note)
            next[index].contextNotes = (next[index].contextNotes ?? []) + [note]
            write = FanInWrite(lineRecord: target.record, chain: target.chain)
        }
        try persist(next)
        records = next
        return write
    }

    @discardableResult
    public func markCompareShown(group: UUID, now: Date = Date()) throws -> Bool {
        let members = records.indices.filter { records[$0].compare?.group == group }
        guard !members.isEmpty, members.allSatisfy({ records[$0].compareOutcome != nil }),
              !members.contains(where: { records[$0].compareOutcome?.shownAt != nil }) else { return false }
        var next = records
        for index in members { next[index].compareOutcome?.shownAt = now }
        try persist(next)
        records = next
        return true
    }

    public func pickCompare(group: UUID, slot: Int, now: Date = Date()) throws -> Bool {
        let members = records.indices.filter { records[$0].compare?.group == group }
        guard !members.isEmpty, members.contains(where: { records[$0].compare?.slot == slot }),
              members.allSatisfy({ records[$0].compareOutcome != nil }) else { return false }
        let picked = Set(members.compactMap { records[$0].compareOutcome?.picked })
        if picked == [slot] { return true }
        guard picked.isEmpty else { return false }
        var next = records
        for index in members {
            next[index].compareOutcome?.picked = slot
            next[index].compareOutcome?.pickedAt = now
        }
        try persist(next)
        records = next
        return true
    }

    public func markCompareDiscarded(_ tasks: Set<UUID>) throws {
        guard !tasks.isEmpty else { return }
        var next = records
        for index in next.indices where tasks.contains(next[index].id) && next[index].compareOutcome?.picked != nil {
            next[index].compareOutcome?.discarded = true
        }
        try persist(next)
        records = next
    }
}
