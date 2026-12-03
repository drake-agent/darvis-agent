import Foundation
import Darwin
import DarvisCore

public final class WorkerLedger: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var task: UUID
        public var generation: Int
        public var pid: Int32
        public var pgid: Int32
        public var started: UInt64
        public var executable: String
    }

    public struct Locked: Error, LocalizedError {
        public var errorDescription: String? { "다른 Darvis가 이미 작업 목록을 열고 있어요. 먼저 그 Darvis를 끝내 주세요." }
    }

    public struct Stopped: Sendable, Equatable {
        public let task: UUID
        public let generation: Int
        public init(task: UUID, generation: Int) { self.task = task; self.generation = generation }
    }

    private let file: URL
    private let descriptor: Int32
    private let lock = NSLock()
    private var entries: [Entry]

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        file = directory.appendingPathComponent("workers.json")
        descriptor = open(directory.appendingPathComponent("workers.json.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw DarvisError.transport("작업 프로세스 기록 열기 실패") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); throw Locked() }
        entries = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    deinit { close(descriptor) }

    public var recorded: [Entry] { lock.withLock { entries } }

    package func record(task: UUID, generation: Int, pid: pid_t) {
        guard let identity = Self.identity(pid) else { return }
        let entry = Entry(task: task, generation: generation, pid: pid, pgid: pid, started: identity.started, executable: identity.name)
        lock.withLock {
            entries.removeAll { $0.pid == pid }
            entries.append(entry)
            save()
        }
        Task.detached { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.settleName(pid)
        }
    }

    package func remove(pid: pid_t) {
        lock.withLock {
            guard entries.contains(where: { $0.pid == pid }) else { return }
            entries.removeAll { $0.pid == pid }
            save()
        }
    }

    package func settleName(_ pid: pid_t) {
        lock.withLock {
            guard let index = entries.firstIndex(where: { $0.pid == pid }), let identity = Self.identity(pid),
                  identity.started == entries[index].started, identity.name != entries[index].executable else { return }
            entries[index].executable = identity.name
            save()
        }
    }

    public func sweep(grace: TimeInterval = 2) async -> [Stopped] {
        let found = lock.withLock { entries }
        guard !found.isEmpty else { return [] }
        let stopped = await withTaskGroup(of: Stopped?.self) { group in
            for entry in found {
                group.addTask { await Self.stop(entry, grace: grace) ? Stopped(task: entry.task, generation: entry.generation) : nil }
            }
            var result: [Stopped] = []
            for await item in group { if let item { result.append(item) } }
            return result
        }
        lock.withLock {
            entries.removeAll { entry in found.contains { $0.pid == entry.pid && $0.started == entry.started } }
            save()
        }
        return stopped
    }

    private static func stop(_ entry: Entry, grace: TimeInterval) async -> Bool {
        guard matches(entry) else { return false }
        await OffPool.run {
            guard matches(entry) else { return }
            Darwin.kill(-entry.pgid, SIGTERM)
            let soft = Deadline(seconds: grace)
            while !soft.expired, !ProcessGroup.liveMembers(of: entry.pgid).isEmpty { usleep(50_000) }
            let hard = Deadline(seconds: 1)
            while !ProcessGroup.liveMembers(of: entry.pgid).isEmpty, !hard.expired {
                Darwin.kill(-entry.pgid, SIGKILL)
                usleep(20_000)
            }
        }
        return true
    }

    package static func matches(_ entry: Entry) -> Bool {
        guard entry.pid > 1, entry.pgid == entry.pid, entry.pid != getpid(), entry.pgid != getpgrp(),
              let identity = identity(entry.pid) else { return false }
        return identity.started == entry.started && identity.name == entry.executable && getpgid(entry.pid) == entry.pgid
    }

    package static func identity(_ pid: pid_t) -> (started: UInt64, name: String)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }
        let name = withUnsafeBytes(of: info.pbi_comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return (UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec), name)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        do { try ProtectedFile.replace(file, with: data, protectionClass: ProtectedFile.untilFirstUnlock) } catch {}
    }
}

package struct WorkerTag: Sendable {
    package let ledger: WorkerLedger
    package let task: UUID
    package let generation: Int
    package init(ledger: WorkerLedger, task: UUID, generation: Int) {
        self.ledger = ledger; self.task = task; self.generation = generation
    }
    package func spawned(_ pid: pid_t) { ledger.record(task: task, generation: generation, pid: pid) }
    package func ended(_ pid: pid_t, reaped: Bool) { if reaped { ledger.remove(pid: pid) } }
}
