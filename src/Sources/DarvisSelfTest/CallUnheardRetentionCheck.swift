import Foundation
import DarvisCore

@MainActor
func callUnheardRetentionCheck() async throws {
    let fm = FileManager.default
    func scratch(_ name: String) throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent("darvis-unheard-\(name)-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func open(_ folder: URL, quota: Int? = nil) throws -> (CallJobRegistry, SwarmStore) {
        let store = try quota.map { try SwarmStore(directory: folder, quota: $0) } ?? SwarmStore(directory: folder)
        let jobs = CallJobRegistry()
        try jobs.attach(store)
        return (jobs, store)
    }
    func reopen(_ jobs: CallJobRegistry, _ folder: URL, quota: Int? = nil) throws -> (CallJobRegistry, SwarmStore) {
        jobs.closePersistence()
        return try open(folder, quota: quota)
    }
    func start(_ jobs: CallJobRegistry) throws -> String {
        let job = jobs.add(text: "테스트 수정해 줘")
        guard job.lane == .coding, jobs.handoff(for: job.id) != nil else {
            throw CheckError.failed("unheard retention: coding job \(job.id) could not start")
        }
        return job.id
    }
    func answer(_ jobs: CallJobRegistry) throws -> String {
        let id = try start(jobs)
        guard jobs.finishCoding(id, summary: "answer \(id)"), jobs.persistenceError == nil else {
            throw CheckError.failed("unheard retention: answer \(id) was not saved")
        }
        return id
    }
    func bytesOnDisk(_ folder: URL) throws -> Int {
        let swarm = folder.appendingPathComponent("swarm-v2")
        let files = try fm.contentsOfDirectory(at: swarm.appendingPathComponent("artifacts"), includingPropertiesForKeys: [.fileSizeKey])
        return try files.reduce(Data(contentsOf: swarm.appendingPathComponent("manifest.json")).count) {
            $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
    }
    func pending(_ jobs: CallJobRegistry) -> [String: CallJob] {
        Dictionary(CallJobWrap.pending(jobs.jobs).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    do {
        let folder = try scratch("pile-up")
        defer { try? fm.removeItem(at: folder) }
        var (jobs, store) = try open(folder)
        let count = SwarmStore.retainedTerminalJobs + 8
        var ids: [String] = []
        var failed = Set<String>()
        for index in 0..<count {
            if index < 8 {
                let id = try start(jobs)
                jobs.fail(id, "boom")
                failed.insert(id)
                ids.append(id)
            } else {
                ids.append(try answer(jobs))
            }
        }
        try require(jobs.persistenceError == nil, "A: \(count) unheard endings save without an error")
        func holdsA(_ jobs: CallJobRegistry) -> Bool {
            let waiting = pending(jobs)
            return CallJobWrap.pending(jobs.jobs).count == ids.count && Set(waiting.keys) == Set(ids) && waiting.values.allSatisfy { job in
                failed.contains(job.id) ? job.state == .failed && job.summary == "boom"
                                        : job.state == .done && job.result == "answer \(job.id)"
            }
        }
        (jobs, store) = try reopen(jobs, folder)
        try require(holdsA(jobs), "A: after a reopen every one of the \(count) unheard answers is still waiting, with its text")

        let newest = ids[ids.count - 1]
        store.beforeWrite = { if $0 == .manifest { throw CocoaError(.fileWriteOutOfSpace) } }
        try require(!jobs.markDelivered(newest) && jobs.job(newest)?.resultDelivered == false,
                    "D: a heard mark that was not saved stays off in memory")
        store.beforeWrite = nil
        (jobs, store) = try reopen(jobs, folder)
        try require(holdsA(jobs), "D: after a reopen the same \(count) answers are waiting, with their text")

        let unsaved = ids.filter { !jobs.markDelivered($0) }
        try require(unsaved.isEmpty, "B: every waiting answer is marked heard (not saved: \(unsaved))")
        let extra = try answer(jobs)
        try require(jobs.markDelivered(extra), "B: one more answer is marked heard")
        (jobs, store) = try reopen(jobs, folder)
        try require(CallJobWrap.pending(jobs.jobs).isEmpty
                    && (SwarmStore.retainedTerminalJobs...SwarmStore.retainedTerminalJobs + 1).contains(store.entries.count),
                    "B: once heard, answers are bounded to the kept slots again (\(store.entries.count) entries)")
        jobs.closePersistence()
    }

    do {
        let folder = try scratch("quota-fills")
        defer { try? fm.removeItem(at: folder) }
        let quota = 64 * 1024
        var (jobs, _) = try open(folder, quota: quota)
        var recorded: [String: String] = [:]
        var interruptedID: String?
        for _ in 0..<40 {
            let job = jobs.add(text: "테스트 수정해 줘")
            if jobs.persistenceError != nil { break }
            guard jobs.handoff(for: job.id) != nil, jobs.persistenceError == nil else { break }
            let prefix = "answer \(job.id) "
            let text = prefix + String(repeating: "x", count: 8_000 - prefix.utf8.count)
            let finished = jobs.finishCoding(job.id, summary: text)
            if finished && jobs.persistenceError == nil {
                recorded[job.id] = text
            } else {
                interruptedID = job.id
                break
            }
        }
        try require(jobs.persistenceError != nil, "C: a 64 KB store fills up while answers wait unheard")
        try require(recorded.count >= 3, "C: at least 3 long answers were saved before it filled (\(recorded.count))")
        (jobs, _) = try reopen(jobs, folder, quota: quota)
        let waiting = pending(jobs)
        var expected = Set(recorded.keys)
        if let interruptedID { expected.insert(interruptedID) }
        let answersKept = recorded.allSatisfy { id, text in waiting[id]?.state == .done && waiting[id]?.result == text }
        let interruptedShown = interruptedID.map { waiting[$0]?.state == .failed && waiting[$0]?.interrupted == true } ?? true
        try require(Set(waiting.keys) == expected && answersKept && interruptedShown,
                    "C: after a reopen every saved answer waits with its exact text, and a refused finish shows as interrupted")
        jobs.closePersistence()
    }

    do {
        let folder = try scratch("full-hang-up")
        defer { try? fm.removeItem(at: folder) }
        var (jobs, _) = try open(folder)
        let ids = try (0..<3).map { _ in try answer(jobs) }
        jobs.closePersistence()
        let full = try bytesOnDisk(folder)
        (jobs, _) = try open(folder, quota: full)
        try require(jobs.markDelivered(ids[0]) && jobs.persistenceError == nil,
                    "F: at an exactly full store the oldest answer can still be marked heard")
        (jobs, _) = try reopen(jobs, folder, quota: full)
        let waiting = pending(jobs)
        try require(Set(waiting.keys) == Set(ids.dropFirst()) && ids.dropFirst().allSatisfy { waiting[$0]?.result == "answer \($0)" },
                    "F: after a reopen the heard answer is gone from the list and the other two wait with their text")
        jobs.closePersistence()
    }

    do {
        let folder = try scratch("full-stop")
        defer { try? fm.removeItem(at: folder) }
        var (jobs, _) = try open(folder)
        let ids = try (0..<3).map { _ in try answer(jobs) }
        let running = try start(jobs)
        jobs.closePersistence()
        let full = try bytesOnDisk(folder)
        (jobs, _) = try open(folder, quota: full)
        try require(jobs.persistenceError == nil, "G: reopening an exactly full store needs no write")
        let waiting = pending(jobs)
        try require(Set(waiting.keys) == Set(ids + [running]) && ids.allSatisfy { waiting[$0]?.result == "answer \($0)" }
                    && waiting[running]?.state == .failed && waiting[running]?.interrupted == true,
                    "G: the three answers wait with their text and the stopped job shows as interrupted")
        jobs.closePersistence()
    }

    do {
        let folder = try scratch("redo-quit")
        defer { try? fm.removeItem(at: folder) }
        var (jobs, _) = try open(folder)
        let ids = try (0..<2).map { _ in try answer(jobs) }
        try require(jobs.reopen(ids[1]) != nil, "H: the redo of the newest answer is accepted")
        (jobs, _) = try reopen(jobs, folder)
        let waiting = pending(jobs)
        try require(Set(waiting.keys) == Set(ids) && waiting[ids[1]]?.state == .failed && waiting[ids[1]]?.interrupted == true
                    && waiting[ids[0]]?.state == .done && waiting[ids[0]]?.result == "answer \(ids[0])",
                    "H: the redone job shows as interrupted and the other answer waits with its text")
        jobs.closePersistence()
    }

    do {
        let folder = try scratch("sync-fails")
        defer { try? fm.removeItem(at: folder) }
        let (jobs, store) = try open(folder)
        let ids = try (0..<34).map { _ in try answer(jobs) }
        let unsaved = ids.dropFirst().filter { !jobs.markDelivered($0) }
        try require(unsaved.isEmpty, "E: the newest 33 answers are marked heard (not saved: \(unsaved))")
        let oldest = ids[0]
        store.beforeWrite = { if $0 == .directorySync { throw CocoaError(.fileWriteOutOfSpace) } }
        _ = jobs.markDelivered(oldest)
        store.beforeWrite = nil
        let saved = store.entries.first { $0.job.id == oldest }
        try require(jobs.persistenceError != nil && saved?.job.resultDelivered == true
                    && jobs.job(oldest)?.resultDelivered == true && jobs.job(oldest)?.result == "answer \(oldest)",
                    "E: a heard mark past the rename is in the saved manifest and in memory, and the answer is still there")
        jobs.closePersistence()
    }
}
