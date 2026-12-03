#if os(macOS)
import Foundation
import Darwin

public enum ChildProcess {
    public struct Command: Sendable, Equatable {
        public let executable: URL
        public let arguments: [String]
        public let environment: [String: String]
        public let input: Data
        package var inputFile: URL?
        package var discardsStderr = false
        package var directory: URL?
        public init(executable: URL, arguments: [String], environment: [String: String], input: Data) {
            self.executable = executable; self.arguments = arguments; self.environment = environment; self.input = input
        }
    }
    public typealias Run = @Sendable (Command, TimeInterval) async -> (status: Int32, output: String)

    package static func sshOptions(connectTimeout: Int) -> [String] {
        ["-o", "BatchMode=yes", "-o", "ConnectTimeout=\(connectTimeout)"]
    }

    package static func stop(_ process: Process, grace: TimeInterval = 2) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

extension ChildProcess {
    static let outputLimit = 16 * 1024 * 1024

    package static func executeEstate(_ command: Command, timeout: TimeInterval) async -> (status: Int32, output: String) {
        guard DarvisProfile.allowsEstate("estate:\(command.executable.lastPathComponent)") else { return (-1, "guest build: estate disabled") }
        return await spawn(command, timeout: timeout)
    }

    package static func executeOnMachine(_ command: Command, timeout: TimeInterval) async -> (status: Int32, output: String) {
        await spawn(command, timeout: timeout)
    }

    package static func executeLocal(_ command: Command, timeout: TimeInterval) async -> (status: Int32, output: String) {
        await spawn(command, timeout: timeout)
    }

    package static func spawn(_ command: Command, timeout: TimeInterval) async -> (status: Int32, output: String) {
        let box = SpawnBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.arm(continuation)
                DispatchQueue.global().async { Self.run(command, timeout: timeout, box: box) }
            }
        } onCancel: { box.terminate() }
    }

    package static func spawnBlocking(_ command: Command, timeout: TimeInterval) -> (status: Int32, output: String) {
        let box = SpawnBox()
        run(command, timeout: timeout, box: box)
        return box.result ?? (status: -1, output: "cancelled")
    }

    private static func run(_ command: Command, timeout: TimeInterval, box: SpawnBox) {
        let process = Process()
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = command.environment
        if let directory = command.directory { process.currentDirectoryURL = directory }
        let stdin = Pipe(), output = Pipe()
        let file: FileHandle?
        if let path = command.inputFile {
            do { file = try FileHandle(forReadingFrom: path) }
            catch { box.resume((status: -1, output: error.localizedDescription)); return }
            process.standardInput = file
        } else {
            file = nil
            process.standardInput = stdin
        }
        defer { try? file?.close() }
        process.standardOutput = output
        process.standardError = command.discardsStderr ? FileHandle.nullDevice : output
        let text = SpawnOutput()
        let stop = SpawnStop()
        let reader = DispatchGroup()
        reader.enter()
        let readEnd = output.fileHandleForReading.fileDescriptor
        DispatchQueue.global().async {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            var slot = pollfd(fd: readEnd, events: Int16(POLLIN), revents: 0)
            while !stop.isSet {
                let ready = poll(&slot, 1, 100)
                if ready < 0 { if errno == EINTR { continue } else { break } }
                if ready == 0 { continue }
                let count = buffer.withUnsafeMutableBytes { read(readEnd, $0.baseAddress, $0.count) }
                if count < 0 { if errno == EINTR || errno == EAGAIN { continue } else { break } }
                if count == 0 { break }
                if !text.append(Data(buffer[0..<count])) { box.overflow() }
            }
            reader.leave()
        }
        func finishReading() {
            if reader.wait(timeout: .now() + 2) == .timedOut {
                stop.set()
                reader.wait()
            }
            try? output.fileHandleForReading.close()
        }
        process.terminationHandler = { _ in box.exited() }
        do { try process.run() }
        catch {
            try? output.fileHandleForWriting.close()
            finishReading()
            box.resume((status: -1, output: error.localizedDescription))
            return
        }
        let deadline = Deadline(seconds: timeout)
        if box.claim() {
            if file == nil {
                let input = stdin.fileHandleForWriting, data = command.input
                DispatchQueue.global().async {
                    do {
                        try ChildPipe.ignoreSigpipe(input)
                        try input.write(contentsOf: data)
                        try input.close()
                    } catch { try? input.close() }
                }
            } else {
                try? stdin.fileHandleForWriting.close()
            }
            box.waitForExitOrCancel(until: deadline)
            if !box.hasExited && !box.isOverflowed { box.terminate() }
        } else {
            try? stdin.fileHandleForWriting.close()
        }
        let cancelled = box.isCancelled
        if !box.hasExited {
            if process.isRunning { process.terminate() }
            if !box.waitForExit(seconds: 2) {
                kill(process.processIdentifier, SIGKILL)
                _ = box.waitForExit(seconds: 2)
            }
        }
        try? output.fileHandleForWriting.close()
        finishReading()
        if cancelled { box.resume((status: -1, output: "cancelled")) }
        else if text.isOver { box.resume((status: -1, output: "output too large")) }
        else { box.resume((status: process.terminationStatus, output: text.text)) }
    }

    private final class SpawnStop: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        func set() { lock.withLock { stopped = true } }
        var isSet: Bool { lock.withLock { stopped } }
    }

    private final class SpawnOutput: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var over = false
        func append(_ chunk: Data) -> Bool {
            lock.withLock {
                if over { return false }
                if data.count + chunk.count > ChildProcess.outputLimit {
                    over = true
                    data = Data()
                    return false
                }
                data.append(chunk)
                return true
            }
        }
        var isOver: Bool { lock.withLock { over } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }

    private final class SpawnBox: @unchecked Sendable {
        private let lock = NSLock()
        private let event = DispatchSemaphore(value: 0)
        private var continuation: CheckedContinuation<(status: Int32, output: String), Never>?
        private var resumed = false
        private var cancelled = false
        private var exitSeen = false
        private var overflowed = false
        private var pending: (status: Int32, output: String)?

        func arm(_ continuation: CheckedContinuation<(status: Int32, output: String), Never>) {
            lock.lock()
            if resumed, let pending {
                self.pending = nil
                lock.unlock()
                continuation.resume(returning: pending)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func claim() -> Bool { lock.withLock { !(cancelled || resumed || pending != nil) } }

        func terminate() {
            lock.withLock { cancelled = true }
            event.signal()
        }

        func overflow() {
            lock.withLock { overflowed = true }
            event.signal()
        }

        func exited() {
            lock.withLock { exitSeen = true }
            event.signal()
        }

        var isCancelled: Bool { lock.withLock { cancelled } }
        var result: (status: Int32, output: String)? { lock.withLock { pending } }
        var hasExited: Bool { lock.withLock { exitSeen } }
        var isOverflowed: Bool { lock.withLock { overflowed } }

        func waitForExitOrCancel(until deadline: Deadline) {
            _ = ChildProcess.wait(on: event, until: deadline) { lock.withLock { exitSeen || cancelled || overflowed } }
        }

        func waitForExit(seconds: TimeInterval) -> Bool {
            let deadline = DispatchTime.now() + seconds
            while !hasExited {
                if event.wait(timeout: deadline) == .timedOut { return hasExited }
            }
            return true
        }

        func resume(_ value: (status: Int32, output: String)) {
            lock.lock()
            if resumed { lock.unlock(); return }
            resumed = true
            let continuation = self.continuation
            self.continuation = nil
            if continuation == nil { pending = value }
            lock.unlock()
            continuation?.resume(returning: value)
        }
    }
}

extension ChildProcess {
    package enum PipeRead: Equatable { case data(Data), end, gaveUp }

    package static func wait(on event: DispatchSemaphore, until deadline: Deadline, step: Duration = .milliseconds(500),
                             done: () -> Bool) -> Bool {
        while !done() {
            let left = min(deadline.remaining, step)
            guard left > .zero else { return done() }
            _ = event.wait(timeout: .now() + left.inSeconds)
        }
        return true
    }

    package static func readSome(_ handle: FileHandle, until deadline: DispatchTime, stop: () -> Bool = { false }) -> PipeRead {
        let descriptor = handle.fileDescriptor
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var slot = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        while DispatchTime.now() < deadline {
            let ready = poll(&slot, 1, 100)
            if ready < 0 { if errno == EINTR { continue } else { return .end } }
            if ready == 0 { if stop() { break } else { continue } }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 { if errno == EINTR || errno == EAGAIN { continue } else { return .end } }
            return count == 0 ? .end : .data(Data(buffer[0..<count]))
        }
        return .gaveUp
    }

    package static func writeAll(_ handle: FileHandle, _ data: Data, until deadline: DispatchTime, stop: () -> Bool = { false }) -> Bool {
        let descriptor = handle.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else { return false }
        var offset = 0
        var slot = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        while offset < data.count {
            guard DispatchTime.now() < deadline else { return false }
            let ready = poll(&slot, 1, 100)
            if ready < 0 { if errno == EINTR { continue } else { return false } }
            if ready == 0 { if stop() { return false } else { continue } }
            let count = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress! + offset, data.count - offset) }
            if count < 0 { if errno == EINTR || errno == EAGAIN { continue } else { return false } }
            offset += count
        }
        return true
    }

    package final class ExitWatch: @unchecked Sendable {
        private let lock = NSLock()
        private let event = DispatchSemaphore(value: 0)
        private var exitedAt: DispatchTime?

        package init(_ process: Process) {
            process.terminationHandler = { [self] _ in
                lock.withLock { exitedAt = .now() }
                event.signal()
            }
        }

        package func exited(for seconds: TimeInterval = 0) -> Bool {
            guard let at = lock.withLock({ exitedAt }) else { return false }
            return DispatchTime.now() >= at + seconds
        }

        package func wait(until deadline: DispatchTime) -> Bool {
            while !exited() {
                if event.wait(timeout: deadline) == .timedOut { return exited() }
            }
            return true
        }
    }
}

package enum ChildExit {
    package final class Gate: @unchecked Sendable {
        private let process: Process
        private let lock = NSLock()
        private enum Life { case pending, started, abandoned }
        private var life: Life = .pending
        private var lifeWaiters: [DispatchSemaphore] = []
        private enum Reap { case idle, working, finished }
        private var reap: Reap = .idle
        private var reapWaiters: [DispatchSemaphore] = []

        package init(_ process: Process) { self.process = process }

        package func markStarted() { settle(.started) }

        package func abandon() { settle(.abandoned) }

        package func requestStop(grace: TimeInterval = 2) {
            waitUntilSettled()
            lock.lock()
            let reaped = reap == .finished
            let abandoned = life == .abandoned
            lock.unlock()
            if reaped || abandoned { return }
            let pid = process.processIdentifier
            if pid > 1, process.isRunning {
                Darwin.kill(pid, SIGTERM)
                let deadline = Deadline(seconds: grace)
                while process.isRunning, !deadline.expired {
                    _ = usleep(50_000)
                }
                if process.isRunning {
                    Darwin.kill(pid, SIGKILL)
                }
            }
            if process.processIdentifier > 1 { join() }
        }

        package func join() {
            lock.lock()
            switch reap {
            case .finished:
                lock.unlock()
                return
            case .working:
                let waiter = DispatchSemaphore(value: 0)
                reapWaiters.append(waiter)
                lock.unlock()
                waiter.wait()
                return
            case .idle:
                let pid = process.processIdentifier
                if pid <= 1 {
                    lock.unlock()
                    return
                }
                reap = .working
                lock.unlock()
                process.waitUntilExit() // pattern-ok:
                lock.lock()
                reap = .finished
                let pending = reapWaiters
                reapWaiters.removeAll()
                lock.unlock()
                for waiter in pending { waiter.signal() }
            }
        }

        private func settle(_ next: Life) {
            lock.lock()
            if life == .pending { life = next }
            let pending = lifeWaiters
            lifeWaiters.removeAll()
            lock.unlock()
            for waiter in pending { waiter.signal() }
        }

        private func waitUntilSettled() {
            lock.lock()
            if life != .pending {
                lock.unlock()
                return
            }
            let waiter = DispatchSemaphore(value: 0)
            lifeWaiters.append(waiter)
            lock.unlock()
            waiter.wait()
        }
    }
}
#endif
