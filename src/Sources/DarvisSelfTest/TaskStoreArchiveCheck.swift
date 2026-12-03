import Foundation
import DarvisCore

extension SelfTest {
    static func taskStoreArchiveCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-task-store-archive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date()
        let old = now.addingTimeInterval(-10 * 24 * 60 * 60)
        let recent = now.addingTimeInterval(-60 * 60)

        func record(_ index: Int, kind: TaskKind = .conversation, status: TaskStatus = .completed, updated: Date? = nil,
                    thread: String? = nil, parent: UUID? = nil, result: String? = "답") -> TaskRecord {
            let updatedAt = updated ?? old
            var item = TaskRecord(kind: kind, title: "기록 \(index)", prompt: "기록 \(index)", target: "Mac", status: status,
                                    createdAt: updatedAt.addingTimeInterval(Double(index) / 1000 - 3600), updatedAt: updatedAt,
                                    threadID: thread)
            item.result = result
            item.parentTaskID = parent
            return item
        }
        func singles(_ count: Int, status: TaskStatus = .completed) -> [TaskRecord] {
            (0..<count).map { record($0, status: status) }
        }
        func fixture(_ name: String, _ records: [TaskRecord]) throws -> URL {
            let directory = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(records).write(to: directory.appendingPathComponent("tasks.json"))
            return directory
        }
        func stored(_ directory: URL) throws -> [TaskRecord] {
            try JSONDecoder().decode([TaskRecord].self, from: Data(contentsOf: directory.appendingPathComponent("tasks.json")))
        }
        func archiveFiles(_ directory: URL) -> [URL] {
            let archive = directory.appendingPathComponent("tasks-archive")
            let names = (try? FileManager.default.contentsOfDirectory(atPath: archive.path)) ?? []
            return names.filter { $0.hasPrefix("tasks-archive-") && $0.hasSuffix(".json") }.sorted()
                .map { archive.appendingPathComponent($0) }
        }
        func archived(_ directory: URL) throws -> [TaskRecord] {
            try archiveFiles(directory).flatMap { try JSONDecoder().decode([TaskRecord].self, from: Data(contentsOf: $0)) }
        }
        func mode(_ url: URL) -> Int? {
            (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        }
        func archiveExists(_ directory: URL) -> Bool {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("tasks-archive").path)
        }
        func refusesLimit(_ store: TaskStore) async -> Bool {
            do { _ = try await store.submit(.init(kind: .conversation, prompt: "한도 확인")); return false }
            catch DarvisError.transport { return true }
            catch { return false }
        }

        let fullFixture = singles(2000)
        let fullIDs = Set(fullFixture.map(\.id))
        let a = try fixture("a", fullFixture)
        let storeA = try TaskStore(directory: a)
        let accepted = try? await storeA.submit(.init(kind: .conversation, prompt: "새 요청"))
        try require(accepted != nil, "(a) a store of 2000 finished records older than 24 h accepts a new task")
        let keptA = await storeA.all()
        try require(keptA.count <= 1501, "(a) store holds \(keptA.count) ≤ 1501 records after the new task")
        let filesA = archiveFiles(a)
        try require(filesA.count == 1, "(a) exactly one tasks-archive/tasks-archive-*.json (\(filesA.count))")
        try require(mode(filesA[0]) == 0o600, "(a) archive file mode 0600")
        try require(mode(a.appendingPathComponent("tasks-archive")) == 0o700, "(a) tasks-archive directory mode 0700")
        let storedA = Set(try stored(a).map(\.id)), archivedA = Set(try archived(a).map(\.id))
        try require(storedA.union(archivedA) == fullIDs.union([accepted!.id]),
                    "(a) ids: tasks.json \(storedA.count) + archive \(archivedA.count) == fixture 2000 + 1 new")
        try require(storedA.isDisjoint(with: archivedA), "(a) no id is in both tasks.json and the archive")

        let b = try fixture("b", fullFixture)
        let storeB = try TaskStore(directory: b)
        let openedB = await storeB.all().count
        try require(openedB <= 1500, "(b) right after open the store holds \(openedB) ≤ 1500 records")

        var protectedC: [TaskRecord] = (0..<5).map { record(2000 + $0, status: .unknown) }
        let chainParent = record(2010)
        protectedC.append(chainParent)
        protectedC.append(record(2011, updated: recent, parent: chainParent.id))
        let referenced = record(2020, kind: .codex)
        protectedC.append(referenced)
        protectedC.append(record(2021, kind: .codex, updated: recent, thread: UUID().uuidString, parent: referenced.id))
        protectedC.append(record(2030, updated: recent))
        let c = try fixture("c", singles(1795) + protectedC)
        let storeC = try TaskStore(directory: c)
        let keptC = Set(await storeC.all().map(\.id))
        try require(!archiveFiles(c).isEmpty, "(c) the fixture of \(1795 + protectedC.count) records was archived")
        try require(protectedC.allSatisfy { keptC.contains($0.id) },
                    "(c) all \(protectedC.count) protected records (unknown, young chain member, referenced parent, recent) stay")

        let d = try fixture("d", singles(1799))
        let storeD = try TaskStore(directory: d)
        let waiting = try await storeD.submit(.init(kind: .codex, prompt: "승인 대기"))
        _ = try await storeD.update(waiting.id, generation: 0, status: .running)
        let approval = CodexApprovalRequest(kind: .command, command: "ls", cwd: "/tmp")
        try await storeD.awaitApproval(waiting.id, generation: 0, approval: approval)
        _ = try await storeD.submit(.init(kind: .conversation, prompt: "다음 요청"))
        let countD = await storeD.all().count
        try require(countD <= 1501 && !archiveFiles(d).isEmpty, "(d) the next request archived the store down to \(countD)")
        let waitingAfter = await storeD.get(waiting.id)
        try require(waitingAfter?.pendingApproval != nil, "(d) the record waiting on an approval is still there with it")
        let claimed = try await storeD.claimApproval(waiting.id, generation: 0,
                                                     submission: .init(approval: waitingAfter!.pendingApproval!, decision: .accept))
        try require(claimed, "(d) claimApproval for the waiting record returns true")

        let e = try fixture("e", singles(1799))
        let storeE = try TaskStore(directory: e)
        _ = try await storeE.submit(.init(kind: .conversation, prompt: "한 개 더"))
        let countE = await storeE.all().count
        try require(!archiveExists(e) && countE == 1800, "(e) 1799 + 1 records: no tasks-archive and \(countE) == 1800")

        let f = try fixture("f", singles(2000, status: .unknown))
        let bytesF = try Data(contentsOf: f.appendingPathComponent("tasks.json"))
        let refusedF = try await refusesLimit(TaskStore(directory: f))
        try require(refusedF, "(f) 2000 unknown records: submit is refused with the limit error")
        try require(try Data(contentsOf: f.appendingPathComponent("tasks.json")) == bytesF && !archiveExists(f),
                    "(f) tasks.json byte-identical (\(bytesF.count) bytes), no tasks-archive")

        let g = try fixture("g", fullFixture)
        try Data("not a directory".utf8).write(to: g.appendingPathComponent("tasks-archive"))
        let bytesG = try Data(contentsOf: g.appendingPathComponent("tasks.json"))
        let refusedG = try await refusesLimit(TaskStore(directory: g))
        try require(refusedG, "(g) archive path blocked by a file: submit is refused with the limit error")
        try require(try Data(contentsOf: g.appendingPathComponent("tasks.json")) == bytesG,
                    "(g) tasks.json byte-identical (\(bytesG.count) bytes)")
        try require(try FileManager.default.contentsOfDirectory(atPath: g.path).sorted() == ["tasks-archive", "tasks.json"],
                    "(g) no temporary or partial file left")

        let large = (0..<30).map { record($0, result: String(repeating: "a", count: 900_000)) }
        let h = try fixture("h", large)
        _ = try TaskStore(directory: h)
        let bytesH = try Data(contentsOf: h.appendingPathComponent("tasks.json")).count
        let movedH = Set(large.map(\.id)).subtracting(try stored(h).map(\.id))
        let archivedH = Set(try archived(h).map(\.id))
        try require(bytesH <= 16_000_000, "(h) tasks.json is \(bytesH) ≤ 16,000,000 bytes")
        try require(!movedH.isEmpty && movedH.isSubset(of: archivedH), "(h) all \(movedH.count) moved ids are in the archive")

        var chains: [TaskRecord] = []
        for chain in 0..<600 {
            let thread = UUID().uuidString
            var parent: UUID?
            for step in 0..<3 {
                let next = record(chain * 3 + step, kind: .codex, thread: thread, parent: parent)
                chains.append(next); parent = next.id
            }
        }
        let recentThread = UUID().uuidString
        let recentRoot = record(5000, kind: .codex, updated: recent, thread: recentThread)
        chains.append(recentRoot)
        chains.append(record(5001, kind: .codex, updated: recent, thread: recentThread, parent: recentRoot.id))
        let i = try fixture("i", chains)
        let storeI = try TaskStore(directory: i)
        let keptI = await storeI.all()
        let keptThreads = Set(keptI.compactMap(\.threadID)), archivedThreads = Set(try archived(i).compactMap(\.threadID))
        try require(!archivedThreads.isEmpty && keptThreads.isDisjoint(with: archivedThreads) && keptThreads.contains(recentThread),
                    "(i) no chain split: \(keptThreads.count) threads kept, \(archivedThreads.count) archived whole")
        try require(Set(keptI.map(\.id)).union(try archived(i).map(\.id)) == Set(chains.map(\.id)),
                    "(i) ids: kept \(keptI.count) + archived == fixture \(chains.count)")
        let reopenedStoreI = try TaskStore(directory: i)
        let reopenedI = await reopenedStoreI.all()
        try require(reopenedI.map(\.id) == keptI.map(\.id), "(i) reopened store holds the same \(reopenedI.count) records")
        let latestBefore = Set(CodexTaskThreads.latest(in: chains).map(\.id))
        let latestKept = Set(CodexTaskThreads.latest(in: keptI).map(\.id))
        let latestReopened = Set(CodexTaskThreads.latest(in: reopenedI).map(\.id))
        try require(keptI.allSatisfy { latestBefore.contains($0.id) == latestKept.contains($0.id)
                        && latestKept.contains($0.id) == latestReopened.contains($0.id) },
                    "(i) isLatest is the same for every kept record before archival, after it and after reopen")

        print("DARVIS_TASK_STORE_ARCHIVE_OK")
    }
}
