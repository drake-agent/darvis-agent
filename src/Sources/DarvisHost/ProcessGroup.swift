import Foundation
import Darwin
import DarvisCore

package enum ProcessGroup {
    package struct Spawned: Sendable {
        package let pid: pid_t
        package let stdin: Int32
        package let stdout: Int32
        package let stderr: Int32
    }

    package static func spawn(executable: URL, arguments: [String], environment: [String: String], directory: URL,
                              failure: String) throws -> Spawned {
        var input: [Int32] = [0, 0]
        var output: [Int32] = [0, 0]
        var errorPipe: [Int32] = [0, 0]
        guard pipe(&input) == 0 else { throw DarvisError.transport(failure) }
        guard pipe(&output) == 0 else {
            close(input[0]); close(input[1])
            throw DarvisError.transport(failure)
        }
        guard pipe(&errorPipe) == 0 else {
            close(input[0]); close(input[1]); close(output[0]); close(output[1])
            throw DarvisError.transport(failure)
        }
        var actions = posix_spawn_file_actions_t(bitPattern: 0)
        var attributes = posix_spawnattr_t(bitPattern: 0)
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_adddup2(&actions, input[0], 0)
        posix_spawn_file_actions_adddup2(&actions, output[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errorPipe[1], 2)
        for descriptor in [input[0], input[1], output[0], output[1], errorPipe[0], errorPipe[1]] {
            posix_spawn_file_actions_addclose(&actions, descriptor)
        }
        posix_spawn_file_actions_addchdir_np(&actions, directory.path)
        var mask = sigset_t(), defaults = sigset_t()
        sigemptyset(&mask)
        sigfillset(&defaults)
        sigdelset(&defaults, SIGKILL); sigdelset(&defaults, SIGSTOP)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        posix_spawnattr_setpgroup(&attributes, 0)
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var child: pid_t = 0
        let status = posix_spawn(&child, executable.path, &actions, &attributes, argv, envp)
        close(input[0]); close(output[1]); close(errorPipe[1])
        guard status == 0, child > 1 else {
            close(input[1]); close(output[0]); close(errorPipe[0])
            throw DarvisError.transport(failure)
        }
        _ = fcntl(input[1], F_SETNOSIGPIPE, 1)
        return Spawned(pid: child, stdin: input[1], stdout: output[0], stderr: errorPipe[0])
    }

    @discardableResult
    package static func stop(pid: pid_t, grace: TimeInterval = 2) async -> Bool {
        guard pid > 1, pid != getpgrp() else { return false }
        Darwin.kill(-pid, SIGTERM)
        _ = await exited(pid, within: grace)
        await killed(group: pid, within: 1)
        return await reaped(pid, within: 2)
    }

    private static func killed(group pid: pid_t, within limit: TimeInterval) async {
        let deadline = Deadline(seconds: limit)
        await Task.detached {
            repeat {
                Darwin.kill(-pid, SIGKILL)
                if members(of: pid).allSatisfy({ $0 == pid }) { return }
                usleep(20_000)
            } while !deadline.expired
        }.value
    }

    private static func members(of pgid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 256)
        let bytes = pids.withUnsafeMutableBytes { buffer in
            proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(pgid), buffer.baseAddress, Int32(buffer.count))
        }
        guard bytes > 0 else { return [] }
        return pids.prefix(Int(bytes) / MemoryLayout<pid_t>.stride).filter { $0 > 0 }
    }

    package static func liveMembers(of pgid: pid_t) -> [pid_t] {
        members(of: pgid).filter { pid in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
            return info.pbi_status != UInt32(SZOMB) && info.pbi_pgid == UInt32(pgid)
        }
    }

    package static func exitStatus(_ pid: pid_t) async -> Int32? {
        await OffPool.run {
            var info = siginfo_t()
            while true {
                if waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == 0 { return info.si_pid == pid ? info.si_status : nil }
                if errno != EINTR { return nil }
            }
        }
    }

    package static func exited(_ pid: pid_t, within grace: TimeInterval) async -> Bool {
        let deadline = Deadline(seconds: grace)
        return await Task.detached {
            while !deadline.expired {
                if gone(pid) { return true }
                usleep(50_000)
            }
            return gone(pid)
        }.value
    }

    package static func gone(_ pid: pid_t) -> Bool {
        var info = siginfo_t()
        let result = waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT)
        if result == 0 { return info.si_pid == pid }
        return errno != EINTR
    }

    package static func alive(_ pid: pid_t) -> Bool {
        guard pid > 1 else { return false }
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    private static func reaped(_ pid: pid_t, within grace: TimeInterval) async -> Bool {
        let deadline = Deadline(seconds: grace)
        return await Task.detached {
            while !deadline.expired {
                if let done = harvest(pid) { return done }
                usleep(50_000)
            }
            return harvest(pid) ?? false
        }.value
    }

    private static func harvest(_ pid: pid_t) -> Bool? {
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid { return true }
        if result < 0 && errno != EINTR { return false }
        return nil
    }
}

package enum ResidentProcess {
    private final class Box {
        weak var server: CodexConversationServer?
        init(_ server: CodexConversationServer) { self.server = server }
    }

    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var boxes: [Box] = []
    }

    private static let store = Store()

    package static func register(_ server: CodexConversationServer) {
        store.lock.withLock {
            store.boxes.removeAll { $0.server == nil }
            store.boxes.append(Box(server))
        }
    }

    package static func stopAll() async {
        let servers = store.lock.withLock { () -> [CodexConversationServer] in
            let live = store.boxes.compactMap(\.server)
            store.boxes.removeAll()
            return live
        }
        for server in servers {
            await server.stop()
        }
    }
}
