import Foundation
import DarvisCore

package actor TaskListSnapshots {
    private struct Snapshot {
        let expires: ContinuousClock.Instant
        let pages: [TaskSnapshotPage]
        let cursors: [UUID]
        let bytes: Int
    }
    private var snapshots: [Snapshot] = []
    private let byteLimit: Int
    private let pageBytes: Int
    private let pageCount: Int

    package init(byteLimit: Int = 64_000_000, pageBytes: Int = 3_800_000, pageCount: Int = 100) {
        self.byteLimit = byteLimit
        self.pageBytes = pageBytes
        self.pageCount = pageCount
    }

    package func start(_ records: [TaskRecord], now: ContinuousClock.Instant = .now) throws -> TaskSnapshotPage {
        snapshots.removeAll { $0.expires <= now }
        guard records.count <= 2_000 else { throw DarvisError.invalidRequest }
        var chunks: [[TaskRecord]] = []
        var chunk: [TaskRecord] = []
        var chunkBytes = 0
        var totalBytes = 0
        for record in records {
            let safe = ReplyFrame.fit(record)
            let size = ReplyFrame.encoded(safe)
            guard size < pageBytes else { throw DarvisError.invalidRequest }
            totalBytes += size
            guard totalBytes <= byteLimit else {
                throw DarvisError.unsupported("작업 목록 너무 큼 · Mac에서 작업 기록 확인")
            }
            if chunk.count >= pageCount || chunkBytes + size > pageBytes {
                chunks.append(chunk); chunk = []; chunkBytes = 0
            }
            chunk.append(safe); chunkBytes += size
        }
        if !chunk.isEmpty || chunks.isEmpty { chunks.append(chunk) }
        let id = UUID()
        let cursors = chunks.map { _ in UUID() }
        let pages = chunks.enumerated().map { index, records in
            TaskSnapshotPage(snapshotID: id, records: records, nextCursor: index + 1 < chunks.count ? cursors[index + 1] : nil)
        }
        totalBytes = try pages.reduce(0) { count, page in
            let bytes = try JSONEncoder().encode(HostReply.taskSnapshot(page)).count
            guard bytes < PairedTransport.maxReplyBytes else { throw DarvisError.invalidRequest }
            return count + bytes
        }
        guard totalBytes <= byteLimit else { throw DarvisError.invalidRequest }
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
        var copy = PhoneTaskFilter.record(record)
        if encoded(copy) < pageBudget { return copy }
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
        if encoded(copy) < pageBudget { return copy }
        if var approval = copy.pendingApproval {
            approval.files = approval.files.map { var file = $0; file.diff = clip(file.diff); return file }
            approval.reason = approval.reason.map(clip)
            copy.pendingApproval = approval
        }
        copy.result = copy.result.map(clip)
        copy.prompt = clip(copy.prompt)
        copy.error = copy.error.map(clip)
        if encoded(copy) < pageBudget { return copy }
        return stub(record)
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
            return .taskSnapshot(TaskSnapshotPage(snapshotID: page.snapshotID, records: page.records.map(fit), nextCursor: page.nextCursor))
        default: return reply
        }
    }
}
