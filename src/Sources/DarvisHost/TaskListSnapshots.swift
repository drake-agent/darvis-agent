import Foundation
import DarvisCore

package actor TaskListSnapshots {
    private struct Snapshot {
        let expires: ContinuousClock.Instant
        let pages: [TaskSnapshotPage]
        let cursors: [UUID]
        let bytes: Int
    }
    private struct ProjectedEntry {
        let original: TaskRecord
        let fitted: TaskRecord
        let bytes: Int
        var revision: UInt64
    }
    private var snapshots: [Snapshot] = []
    private var projected: [UUID: ProjectedEntry] = [:]
    private var currentRevision: UInt64 = 0
    private var minTrackedRevision: UInt64 = 1
    private var removedLog: [(id: UUID, revision: UInt64)] = []
    private let byteLimit: Int
    private let pageBytes: Int
    private let pageCount: Int

    package init(byteLimit: Int = 64_000_000, pageBytes: Int = 3_800_000, pageCount: Int = 100) {
        self.byteLimit = byteLimit
        self.pageBytes = pageBytes
        self.pageCount = pageCount
    }

    private func syncProjection(_ records: [TaskRecord]) -> [ProjectedEntry] {
        var present = Set<UUID>(minimumCapacity: records.count)
        var changedIDs: [UUID] = []
        var updatedEntries: [UUID: ProjectedEntry] = [:]
        updatedEntries.reserveCapacity(records.count)

        for record in records {
            present.insert(record.id)
            if let existing = projected[record.id], existing.original == record {
                updatedEntries[record.id] = existing
            } else {
                let (fitted, bytes) = ReplyFrame.fitWithSize(record)
                updatedEntries[record.id] = ProjectedEntry(original: record, fitted: fitted, bytes: bytes, revision: 0)
                changedIDs.append(record.id)
            }
        }

        var removedIDs: [UUID] = []
        for id in projected.keys where !present.contains(id) {
            removedIDs.append(id)
        }

        if currentRevision == 0 || !changedIDs.isEmpty || !removedIDs.isEmpty {
            currentRevision += 1
            for id in changedIDs {
                updatedEntries[id]?.revision = currentRevision
            }
            if !removedIDs.isEmpty {
                for id in removedIDs {
                    removedLog.append((id: id, revision: currentRevision))
                }
                if removedLog.count > 256 {
                    let dropCount = removedLog.count - 256
                    let droppedMax = removedLog[dropCount - 1].revision
                    removedLog.removeFirst(dropCount)
                    minTrackedRevision = max(minTrackedRevision, droppedMax + 1)
                }
            }
        }

        projected = updatedEntries
        return records.compactMap { projected[$0.id] }
    }

    package func delta(_ records: [TaskRecord], sinceRevision: UInt64?) throws -> TaskDeltaReply {
        guard records.count <= 2_000 else { throw DarvisError.invalidRequest }
        let ordered = syncProjection(records)
        guard let since = sinceRevision, since >= minTrackedRevision, since <= currentRevision else {
            return TaskDeltaReply(revision: currentRevision, fullRequired: true)
        }
        if since == currentRevision {
            return TaskDeltaReply(revision: currentRevision, unchanged: true)
        }
        var upserted: [TaskRecord] = []
        var deltaBytes = 0
        for entry in ordered where entry.revision > since {
            deltaBytes += entry.bytes + 2
            if deltaBytes > pageBytes {
                return TaskDeltaReply(revision: currentRevision, fullRequired: true)
            }
            upserted.append(entry.fitted)
        }
        var removedSet = Set<UUID>()
        var removed: [UUID] = []
        for item in removedLog where item.revision > since && projected[item.id] == nil {
            if removedSet.insert(item.id).inserted { removed.append(item.id) }
        }
        return TaskDeltaReply(revision: currentRevision, unchanged: false, fullRequired: false,
                              upserted: upserted, removed: removed)
    }

    package func start(_ records: [TaskRecord], now: ContinuousClock.Instant = .now) throws -> TaskSnapshotPage {
        snapshots.removeAll { $0.expires <= now }
        guard records.count <= 2_000 else { throw DarvisError.invalidRequest }
        let ordered = syncProjection(records)
        var chunks: [[TaskRecord]] = []
        var chunk: [TaskRecord] = []
        var chunkBytes = 0
        var totalBytes = 0
        for entry in ordered {
            let size = entry.bytes
            guard size < pageBytes else { throw DarvisError.invalidRequest }
            totalBytes += size
            guard totalBytes <= byteLimit else {
                throw DarvisError.unsupported("작업 목록 너무 큼 · Mac에서 작업 기록 확인")
            }
            if chunk.count >= pageCount || chunkBytes + size > pageBytes {
                chunks.append(chunk); chunk = []; chunkBytes = 0
            }
            chunk.append(entry.fitted); chunkBytes += size
        }
        if !chunk.isEmpty || chunks.isEmpty { chunks.append(chunk) }
        let id = UUID()
        let cursors = chunks.map { _ in UUID() }
        let rev = currentRevision
        let pages = chunks.enumerated().map { index, records in
            TaskSnapshotPage(snapshotID: id, records: records,
                             nextCursor: index + 1 < chunks.count ? cursors[index + 1] : nil,
                             revision: rev)
        }
        let estimatedTotal = totalBytes + chunks.count * 256
        if estimatedTotal > byteLimit - 16_384 || chunks.contains(where: { $0.count > 0 && estimatedTotal > PairedTransport.maxReplyBytes - 16_384 }) {
            let exactTotal = try pages.reduce(0) { count, page in
                let bytes = try JSONEncoder().encode(HostReply.taskSnapshot(page)).count
                guard bytes < PairedTransport.maxReplyBytes else { throw DarvisError.invalidRequest }
                return count + bytes
            }
            guard exactTotal <= byteLimit else { throw DarvisError.invalidRequest }
            totalBytes = exactTotal
        } else {
            totalBytes = estimatedTotal
        }
        while !snapshots.isEmpty && (snapshots.count >= 4 || snapshots.reduce(0, { $0 + $1.bytes }) + totalBytes > byteLimit) {
            snapshots.removeFirst()
        }
        snapshots.append(Snapshot(expires: now.advanced(by: .seconds(60)), pages: pages, cursors: cursors, bytes: totalBytes))
        return pages[0]
    }

    package func next(_ cursor: UUID, now: ContinuousClock.Instant = .now) throws -> TaskSnapshotPage {
        snapshots.removeAll { $0.expires <= now }
        for snapshot in snapshots {
            if let index = snapshot.cursors.firstIndex(of: cursor) { return snapshot.pages[index] }
        }
        throw DarvisError.unsupported("작업 목록 시간 지남 · 목록 다시 열기")
    }
}

package enum ReplyFrame {
    package static let pageBudget = 3_800_000
    static let notice = "기록이 너무 커서 폰에는 줄여 보냈어요. Mac에서 확인해 주세요."

    package static func data(_ reply: HostReply) throws -> Data {
        let reply = PhoneTaskFilter.reply(reply)
        let encoder = JSONEncoder()
        let raw = try encoder.encode(reply)
        if raw.count <= PairedTransport.maxReplyBytes { return raw }
        let again = try encoder.encode(shrink(reply))
        if again.count <= PairedTransport.maxReplyBytes { return again }
        return try encoder.encode(HostReply.failure(notice))
    }

    package static func fit(_ record: TaskRecord) -> TaskRecord {
        fitWithSize(record).record
    }

    package static func fitWithSize(_ record: TaskRecord) -> (record: TaskRecord, bytes: Int) {
        var copy = PhoneTaskFilter.record(record)
        let size0 = encoded(copy)
        if size0 < pageBudget { return (copy, size0) }
        copy.approvalHistory = nil
        copy.inputHistory = nil
        copy.research = nil
        copy.page = nil
        copy.mission = nil
        copy.workPlan = nil
        copy.attachments = nil
        copy.messages = []
        copy.codexPrompt = nil
        copy.codexSummary = nil
        copy.brief = nil
        copy.steerNotes = nil
        copy.conversationSteps = nil
        copy.conversationPlan = nil
        copy.agentPlan = nil
        copy.steps = nil
        let size1 = encoded(copy)
        if size1 < pageBudget { return (copy, size1) }
        if var approval = copy.pendingApproval {
            approval.files = approval.files.map { var file = $0; file.diff = clip(file.diff); return file }
            approval.reason = approval.reason.map(clip)
            copy.pendingApproval = approval
        }
        copy.result = copy.result.map(clip)
        copy.prompt = clip(copy.prompt)
        copy.error = copy.error.map(clip)
        let size2 = encoded(copy)
        if size2 < pageBudget { return (copy, size2) }
        let fallback = stub(record)
        return (fallback, encoded(fallback))
    }

    package static func encoded(_ record: TaskRecord) -> Int {
        (try? JSONEncoder().encode(record).count) ?? pageBudget
    }

    private static func clip(_ text: String) -> String {
        text.utf8.count <= 8_000 ? text : notice
    }

    private static func stub(_ record: TaskRecord) -> TaskRecord {
        var bare = TaskRecord(id: record.id, requestID: record.requestID, kind: record.kind, title: notice, prompt: notice,
                              target: "Mac", status: record.status, createdAt: record.createdAt, updatedAt: record.updatedAt,
                              generation: record.generation)
        if encoded(bare) < pageBudget { return bare }
        bare.prompt = "."
        bare.title = "."
        return bare
    }

    private static func shrink(_ reply: HostReply) -> HostReply {
        switch reply {
        case .task(let record): return .task(fit(record))
        case .tasks(let records, let next): return .tasks(records.map(fit), nextOffset: next)
        case .taskSnapshot(let page):
            return .taskSnapshot(TaskSnapshotPage(snapshotID: page.snapshotID, records: page.records.map(fit),
                                                  nextCursor: page.nextCursor, revision: page.revision))
        case .taskDelta(let delta):
            return .taskDelta(TaskDeltaReply(revision: delta.revision, unchanged: delta.unchanged, fullRequired: delta.fullRequired,
                                             upserted: delta.upserted.map(fit), removed: delta.removed))
        default: return reply
        }
    }
}
