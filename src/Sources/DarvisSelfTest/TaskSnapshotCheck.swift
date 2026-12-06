import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func taskSnapshotCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-snapshot-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TaskStore(directory: root)
        let host = HostClient(store: store, codexExecutable: nil, allowedProjects: [root], approvalDirectory: root)
        var originals: [TaskRecord] = []
        for index in 0..<101 {
            originals.append(try await store.submit(.init(kind: .conversation, prompt: "snapshot \(index)", target: "Darvis")))
        }
        let expected = try await host.listTasks()
        let endpoint = try PairingEndpoint.generate(host: "127.0.0.1", port: try freeLoopbackPort(), name: "Snapshot fixture")
        let mutation = SnapshotMutation(host: host, store: store, changedID: originals[0].id)
        let remote = RemoteClient(endpoint: endpoint, transport: { data, _ in try await mutation.reply(data) })
        let listed = try await remote.listTasks()
        try require(listed.map(\.id) == expected.map(\.id) && listed.allSatisfy { $0.result == nil },
                    "snapshot pages stay fixed across concurrent task insertion and update")
        let refreshed = try await remote.listTasks()
        try require(refreshed.count == 102 && refreshed.first(where: { $0.id == originals[0].id })?.result == "changed after page one",
                    "a fresh snapshot includes new records and updated results")

        let now = ContinuousClock.now
        let cache = TaskListSnapshots(pageCount: 1)
        let first = try await cache.start(Array(originals.prefix(2)), now: now)
        guard let cursor = first.nextCursor else { throw CheckError.failed("expected second page") }
        let next = try await cache.next(cursor, now: now)
        let retry = try await cache.next(cursor, now: now)
        try require(next.snapshotID == first.snapshotID && next.records.map(\.id) == retry.records.map(\.id),
                    "snapshot cursor retry returns the same page")
        do { _ = try await cache.next(cursor, now: now.advanced(by: .seconds(61))); throw CheckError.failed("expired snapshot accepted") }
        catch is CheckError { throw CheckError.failed("expired snapshot accepted") }
        catch { print("PASS: expired snapshot requires refresh") }
        do { _ = try await TaskListSnapshots().next(cursor); throw CheckError.failed("foreign cursor accepted") }
        catch is CheckError { throw CheckError.failed("foreign cursor accepted") }
        catch { print("PASS: cursor from another host cache refused") }

        let evicted = try await cache.start(Array(originals.prefix(2)))
        for _ in 0..<4 { _ = try await cache.start(Array(originals.prefix(2))) }
        do { _ = try await cache.next(evicted.nextCursor!); throw CheckError.failed("evicted cursor accepted") }
        catch is CheckError { throw CheckError.failed("evicted cursor accepted") }
        catch { print("PASS: retained snapshot count is bounded") }
        do { _ = try await TaskListSnapshots(byteLimit: 1).start(originals); throw CheckError.failed("oversized snapshot accepted") }
        catch is CheckError { throw CheckError.failed("oversized snapshot accepted") }
        catch { print("PASS: retained snapshot byte budget enforced") }

        let id = UUID(), token = UUID()
        let good = TaskSnapshotPage(snapshotID: id, records: [originals[0]], nextCursor: token)
        let badPages: [TaskSnapshotPage] = [
            .init(snapshotID: UUID(), records: [originals[1]], nextCursor: nil),
            .init(snapshotID: id, records: [originals[0]], nextCursor: nil),
            .init(snapshotID: id, records: [originals[1]], nextCursor: token),
            .init(snapshotID: id, records: [], nextCursor: UUID())
        ]
        for bad in badPages {
            let script = SnapshotReplyScript([.taskSnapshot(good), .taskSnapshot(bad)])
            let client = RemoteClient(endpoint: endpoint, transport: { data, _ in try await script.reply(data) })
            do { _ = try await client.listTasks(); throw CheckError.failed("inconsistent snapshot accepted") }
            catch is CheckError { throw CheckError.failed("inconsistent snapshot accepted") }
            catch {}
        }
        print("PASS: mixed snapshots, duplicate records, repeated cursor and empty continuation refused")
        let expired = SnapshotReplyScript([.taskSnapshot(good), .failure("expired")])
        let failedClient = RemoteClient(endpoint: endpoint, transport: { data, _ in try await expired.reply(data) })
        do { _ = try await failedClient.listTasks(); throw CheckError.failed("partial snapshot returned") }
        catch is CheckError { throw CheckError.failed("partial snapshot returned") }
        catch { print("PASS: failed continuation never returns partial success") }
        let oldHost = SnapshotReplyScript([.tasks([originals[0]], nextOffset: nil)], supportsSnapshot: false)
        let legacy = RemoteClient(endpoint: endpoint, transport: { data, _ in try await oldHost.reply(data) })
        try require(try await legacy.listTasks().map(\.id) == [originals[0].id], "old host uses legacy list protocol")
        let emptyHost = SnapshotReplyScript([.taskSnapshot(.init(snapshotID: UUID(), records: [], nextCursor: nil))])
        let empty = RemoteClient(endpoint: endpoint, transport: { data, _ in try await emptyHost.reply(data) })
        try require(try await empty.listTasks().isEmpty, "empty snapshot is a complete valid list")

        let deltaClient = RemoteClient(endpoint: endpoint, transport: { data, _ in try await HostRPC.handle(data, client: host) })
        let initial = try await deltaClient.syncTasks(sinceRevision: nil)
        guard case .full(let rev0?, let initialRecords) = initial, initialRecords.count == 102 else {
            throw CheckError.failed("delta sync initial full snapshot failed")
        }
        let unchanged = try await deltaClient.syncTasks(sinceRevision: rev0)
        guard case .unchanged(let rev1) = unchanged, rev1 == rev0 else {
            throw CheckError.failed("delta sync unchanged failed")
        }
        _ = try await store.update(originals[1].id, generation: 0, status: .completed, result: "delta updated")
        let delta = try await deltaClient.syncTasks(sinceRevision: rev1)
        guard case .delta(let rev2, let upserted, let removed) = delta,
              rev2 > rev1, upserted.count == 1, upserted[0].id == originals[1].id,
              upserted[0].result == "delta updated", removed.isEmpty else {
            throw CheckError.failed("delta sync single-record upsert failed")
        }
        let fallback = try await deltaClient.syncTasks(sinceRevision: rev2 + 99)
        guard case .full(let rev3?, let fullRecords) = fallback, rev3 == rev2, fullRecords.count == 102 else {
            throw CheckError.failed("delta sync unknown revision fallback failed")
        }
        print("PASS: task delta sync (unchanged, single-record upsert, unknown-revision fallback)")
        print("TASK_SNAPSHOT_OK")
    }
}

private actor SnapshotMutation {
    let host: HostClient
    let store: TaskStore
    let changedID: UUID
    var mutated = false
    init(host: HostClient, store: TaskStore, changedID: UUID) {
        self.host = host; self.store = store; self.changedID = changedID
    }
    func reply(_ data: Data) async throws -> Data {
        let call = try JSONDecoder().decode(HostCall.self, from: data)
        let result = try await HostRPC.handle(data, client: host)
        if case .taskSnapshot(cursor: nil) = call, !mutated {
            mutated = true
            _ = try await store.submit(.init(kind: .conversation, prompt: "added during read", target: "Darvis"))
            _ = try await store.update(changedID, generation: 0, status: .completed, result: "changed after page one")
        }
        return result
    }
}

private actor SnapshotReplyScript {
    var replies: [HostReply]
    let supportsSnapshot: Bool
    init(_ replies: [HostReply], supportsSnapshot: Bool = true) { self.replies = replies; self.supportsSnapshot = supportsSnapshot }
    func reply(_ data: Data) throws -> Data {
        let call = try JSONDecoder().decode(HostCall.self, from: data)
        if case .info = call {
            return try JSONEncoder().encode(HostReply.info(.init(name: "Fixture", projectPath: nil, supportsTaskSnapshot: supportsSnapshot ? true : nil)))
        }
        switch call {
        case .taskSnapshot where supportsSnapshot: break
        case .list where !supportsSnapshot: break
        default: throw DarvisError.invalidRequest
        }
        guard !replies.isEmpty else { throw DarvisError.invalidRequest }
        return try JSONEncoder().encode(replies.removeFirst())
    }
}
