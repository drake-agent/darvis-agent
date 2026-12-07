import Foundation

extension TaskStore {
    public struct FanInWrite: Sendable, Equatable {
        public let lineRecord: UUID?
        public let chain: UUID?
    }

    public func fanInPending() -> Bool {
        records.contains { $0.dispatchedBy != nil && $0.reviewOf == nil && $0.compare == nil && $0.fanIn == nil && $0.createdAt >= CodingFanIn.since }
    }

    public func summarizeFanIn(turn: UUID, tasks: [UUID], line: String, noteID: UUID, now: Date = Date()) throws -> FanInWrite? {
        guard !line.isEmpty, line.utf8.count <= 1_000 else { throw DarvisError.invalidRequest }
        let members = records.indices.filter { records[$0].dispatchedBy == turn && records[$0].reviewOf == nil && records[$0].compare == nil }
        guard !members.isEmpty, Set(members.map { records[$0].id }) == Set(tasks),
              members.allSatisfy({ records[$0].fanIn == nil }) else { return nil }
        var next = records
        for index in members { next[index].fanIn = FanInMark(summarizedAt: now) }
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
    public func markFanInShown(turn: UUID, now: Date = Date()) throws -> Bool {
        let members = records.indices.filter { records[$0].dispatchedBy == turn && records[$0].reviewOf == nil && records[$0].compare == nil }
        guard !members.isEmpty, members.contains(where: { records[$0].fanIn != nil }),
              !members.contains(where: { records[$0].fanIn?.shownAt != nil }) else { return false }
        var next = records
        for index in members {
            next[index].fanIn = FanInMark(summarizedAt: next[index].fanIn?.summarizedAt ?? now, shownAt: now)
        }
        try persist(next)
        records = next
        return true
    }

    public func appendReportNote(_ id: UUID, text: String, contextLine: String, messageID: UUID = UUID(),
                                 now: Date = Date()) throws -> FanInWrite? {
        guard !text.isEmpty, text.utf8.count <= 4_000, !contextLine.isEmpty, contextLine.utf8.count <= 1_000 else {
            throw DarvisError.invalidRequest
        }
        let targetIndex: Int
        let targetChain: UUID?
        if let existingIndex = records.firstIndex(where: { record in
            record.kind == .conversation && (
                record.messages.contains(where: { $0.id == messageID }) ||
                (record.contextNotes ?? []).contains(where: { $0.id == messageID })
            )
        }) {
            targetIndex = existingIndex
            targetChain = lineTarget(turn: records[existingIndex].id)?.chain
        } else if let target = lineTarget(turn: id), let index = records.firstIndex(where: { $0.id == target.record }) {
            targetIndex = index
            targetChain = target.chain
        } else {
            return nil
        }
        let recordID = records[targetIndex].id
        let hasDisplay = records[targetIndex].messages.contains(where: { $0.id == messageID })
        let hasContext = (records[targetIndex].contextNotes ?? []).contains(where: { $0.id == messageID })
        if hasDisplay && hasContext {
            return FanInWrite(lineRecord: recordID, chain: targetChain)
        }
        var next = records
        if !hasDisplay {
            next[targetIndex].messages.append(ConversationMessage(id: messageID, role: .system, text: text, createdAt: now))
        }
        if !hasContext {
            let note = ConversationMessage(id: messageID, role: .system, text: contextLine, createdAt: now)
            next[targetIndex].contextNotes = (next[targetIndex].contextNotes ?? []) + [note]
        }
        try persist(next)
        records = next
        return FanInWrite(lineRecord: recordID, chain: targetChain)
    }

    func lineTarget(turn: UUID) -> (record: UUID, chain: UUID)? {
        guard let dispatching = records.first(where: { $0.id == turn }), dispatching.kind == .conversation else { return nil }
        var target: UUID?, current = dispatching
        for _ in 0..<256 {
            if target == nil, current.canFollowUp { target = current.id }
            guard let parent = current.parentTaskID else { return (target ?? turn, current.id) }
            guard let next = records.first(where: { $0.id == parent }), next.kind == .conversation else { return nil }
            current = next
        }
        return nil
    }
}
