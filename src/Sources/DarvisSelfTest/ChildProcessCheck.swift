import Foundation
import Darwin
import DarvisCore
import DarvisHost

func childProcessCheck() async throws {
    setbuf(stdout, nil)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-child-process-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    var failures: [String] = []
    func check(_ row: String, _ ok: Bool, _ why: @autoclosure () -> String) {
        if ok { print("child-process: \(row) PASS") }
        else { let line = "child-process: \(row) FAIL: \(why())"; print(line); failures.append(line) }
    }
    func script(_ name: String, _ body: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
    func folder(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }
    func command(_ url: URL, _ arguments: [String] = [], input: Data = Data()) -> ChildProcess.Command {
        ChildProcess.Command(executable: url, arguments: arguments, environment: ProcessInfo.processInfo.environment, input: input)
    }
    let clock = ContinuousClock()
    func reap(_ file: URL) {
        let text = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let group = pid_t(text), group > 1, group != getpgrp() else { return }
        kill(-group, SIGKILL)
    }

    do {
        let dir = try folder("p1")
        let url = try script("p1.sh", "echo $$ > \"$1/p1.pid\"\nps -o pgid= -p $$ > \"$1/p1.pgid\"\ntrap '' TERM\nsleep 30")
        let start = clock.now
        let result = await ChildProcess.executeLocal(command(url, [dir.path]), timeout: 1)
        let elapsed = clock.now - start
        let pidText = (try? String(contentsOf: dir.appendingPathComponent("p1.pid"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var gone = false
        if let pid = pid_t(pidText) { gone = kill(pid, 0) == -1 && errno == ESRCH }
        check("P1", elapsed < .seconds(8) && result.status == -1 && result.output == "cancelled" && gone,
              "took \(elapsed), result (\(result.status), \(result.output.prefix(80))), child gone \(gone)")
        reap(dir.appendingPathComponent("p1.pgid"))
    }

    do {
        let dir = try folder("p2")
        let url = try script("p2.sh", "set -m\n(sleep 30) &\nps -o pgid= -p $! > \"$1/p2.pgid\"\nsleep 30 &\nps -o pgid= -p $! > \"$1/p2-wait.pgid\"\nwait")
        let start = clock.now
        let result = await ChildProcess.executeLocal(command(url, [dir.path]), timeout: 1)
        let elapsed = clock.now - start
        check("P2", elapsed < .seconds(8) && result.status == -1 && result.output == "cancelled",
              "took \(elapsed), result (\(result.status), \(result.output.prefix(80)))")
        reap(dir.appendingPathComponent("p2.pgid"))
        reap(dir.appendingPathComponent("p2-wait.pgid"))
    }

    do {
        let dir = try folder("p7")
        let url = try script("p7.sh", "set -m\n(sleep 60) &\nps -o pgid= -p $! > \"$1/p7-$2.pgid\"\nsleep 60 &\nps -o pgid= -p $! > \"$1/p7-$2-wait.pgid\"\nwait")
        let groups = (0..<5).flatMap { [dir.appendingPathComponent("p7-\($0).pgid"), dir.appendingPathComponent("p7-\($0)-wait.pgid")] }
        defer { groups.forEach(reap) }
        let before = openDescriptorCount(), threadsBefore = threadCount()
        var bad: [String] = []
        for index in 0..<5 {
            let start = clock.now
            let result = await ChildProcess.executeLocal(command(url, [dir.path, String(index)]), timeout: 1)
            let elapsed = clock.now - start
            if !(elapsed < .seconds(8) && result.status == -1 && result.output == "cancelled") {
                bad.append("call \(index) took \(elapsed), result (\(result.status), \(result.output.prefix(80)))")
            }
        }
        let after = openDescriptorCount(), threadsAfter = threadCount()
        let alive = groups.filter { file in
            let text = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let group = pid_t(text), group > 1 else { return false }
            return kill(-group, 0) == 0
        }.count
        print("child-process: P7 descriptors before \(before) after \(after); threads before \(threadsBefore) after \(threadsAfter); grandchild groups alive \(alive) of \(groups.count)")
        check("P7", bad.isEmpty && after <= before + 2 && alive == groups.count,
              "descriptors \(before) -> \(after) (allowed \(before + 2)), grandchild groups alive \(alive) of \(groups.count); \(bad.isEmpty ? "calls ok" : bad.joined(separator: "; "))")
    }

    do {
        let url = try script("p3.sh", "sleep 30")
        let start = clock.now
        let result = await ChildProcess.executeLocal(command(url, input: Data(repeating: UInt8(ascii: "x"), count: 1_000_000)), timeout: 1)
        let elapsed = clock.now - start
        check("P3", elapsed < .seconds(8) && result.status == -1 && result.output == "cancelled",
              "took \(elapsed), result (\(result.status), \(result.output.prefix(80)))")
    }

    do {
        let markers = try folder("p4")
        let url = try script("p4.sh", "touch \"$1/started-$2\"\nsleep 8")
        let count = max(8, 2 * ProcessInfo.processInfo.activeProcessorCount)
        let runs = Task { () -> [Int32] in
            await withTaskGroup(of: Int32.self) { group in
                for index in 0..<count {
                    group.addTask { await ChildProcess.executeLocal(command(url, [markers.path, String(index)]), timeout: 20).status }
                }
                var statuses: [Int32] = []
                for await status in group { statuses.append(status) }
                return statuses
            }
        }
        let probe: String? = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var started = 0
                let deadline = Date().addingTimeInterval(5)
                while true {
                    started = ((try? FileManager.default.contentsOfDirectory(atPath: markers.path)) ?? []).filter { $0.hasPrefix("started-") }.count
                    if started >= count || Date() >= deadline { break }
                    usleep(50_000)
                }
                guard started >= count else { continuation.resume(returning: "only \(started) of \(count) children started in 5 s"); return }
                let t0 = ContinuousClock.now
                let stamp = Stamp()
                let ran = DispatchSemaphore(value: 0)
                Task.detached { stamp.set(ContinuousClock.now); ran.signal() }
                guard ran.wait(timeout: .now() + 10) == .success, let t1: ContinuousClock.Instant = stamp.get() else {
                    continuation.resume(returning: "a detached task did not run within 10 s"); return
                }
                let delay = t1 - t0
                continuation.resume(returning: delay < .milliseconds(500) ? nil : "a detached task waited \(delay) for a thread")
            }
        }
        let statuses = await runs.value
        let bad = statuses.filter { $0 != 0 }.count
        check("P4", probe == nil && statuses.count == count && bad == 0,
              "\(probe ?? "probe ok"); \(bad) of \(statuses.count) runs had a non-zero status")
    }

    do {
        let echo = await ChildProcess.executeLocal(command(URL(fileURLWithPath: "/bin/echo"), ["hi"]), timeout: 10)
        let payload = Data(repeating: UInt8(ascii: "y"), count: 200_000)
        let cat = await ChildProcess.executeLocal(command(URL(fileURLWithPath: "/bin/cat"), input: payload), timeout: 10)
        let exit3 = await ChildProcess.executeLocal(command(URL(fileURLWithPath: "/bin/sh"), ["-c", "exit 3"]), timeout: 10)
        check("P5", echo.status == 0 && echo.output == "hi\n" && cat.status == 0 && cat.output == String(decoding: payload, as: UTF8.self) && exit3.status == 3,
              "echo (\(echo.status), \(echo.output.debugDescription)), cat (\(cat.status), \(cat.output.utf8.count) bytes), exit (\(exit3.status))")
    }

    do {
        let dir = try folder("p6")
        let url = try script("p6.sh", "touch \"$1/started\"\nsleep 30")
        let run = Task { await ChildProcess.executeLocal(command(url, [dir.path]), timeout: 60) }
        let marker = dir.appendingPathComponent("started")
        let deadline = clock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: marker.path) && clock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let started = FileManager.default.fileExists(atPath: marker.path)
        try await Task.sleep(for: .milliseconds(300))
        let cancelledAt = clock.now
        run.cancel()
        let result = await run.value
        let elapsed = clock.now - cancelledAt
        check("P6", started && elapsed < .seconds(7) && result.status == -1 && result.output == "cancelled",
              "started \(started), took \(elapsed) after cancel, result (\(result.status), \(result.output.prefix(80)))")
    }

    do {
        let me = URL(fileURLWithPath: CommandLine.arguments[0])
        let result = await ChildProcess.executeLocal(command(me, ["--qwen-pipe-probe"]), timeout: 10)
        check("Q1", result.status == 0 && result.output.contains("QWEN_PIPE_PROBE_OK"),
              "probe status \(result.status), output \(result.output.suffix(120).debugDescription)")
    }

    do {
        let pipe = Pipe()
        let total = 1_000_000
        let received = Stamp()
        let eof = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            var count = 0
            let handle = pipe.fileHandleForReading
            while true {
                guard let chunk = try? handle.read(upToCount: 16_384), !chunk.isEmpty else { break }
                count += chunk.count
                usleep(1_000)
            }
            received.set(count)
            eof.signal()
        }
        let errored = Stamp()
        let writer = ChildPipeWriter(pipe.fileHandleForWriting)
        writer.send(Data(repeating: UInt8(ascii: "z"), count: total)) { error in errored.set(String(describing: error)) }
        writer.close()
        let ended = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: eof.wait(timeout: .now() + 10) == .success) }
        }
        let got: Int? = received.get()
        let error: String? = errored.get()
        check("Q2", ended && got == total && error == nil,
              "EOF \(ended), read \(got.map(String.init) ?? "nothing") of \(total) bytes, onError \(error ?? "not called")")
    }

    guard failures.isEmpty else { throw CheckError.failed(failures.joined(separator: "\n")) }
    print("CHILD_PROCESS_OK")
}

func qwenPipeProbe() {
    let pipe = Pipe()
    try? pipe.fileHandleForReading.close()
    let called = DispatchSemaphore(value: 0)
    let writer = ChildPipeWriter(pipe.fileHandleForWriting)
    writer.send(Data(repeating: UInt8(ascii: "q"), count: 200_000)) { _ in called.signal() }
    print(called.wait(timeout: .now() + 3) == .success ? "QWEN_PIPE_PROBE_OK" : "QWEN_PIPE_PROBE_NO_ERROR")
    fflush(stdout)
    exit(0)
}

private func openDescriptorCount() -> Int {
    ((try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")) ?? []).count
}

private func threadCount() -> Int {
    var threads: thread_act_array_t?
    var count: mach_msg_type_number_t = 0
    guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return -1 }
    for index in 0..<Int(count) { mach_port_deallocate(mach_task_self_, threads[index]) }
    vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)), vm_size_t(Int(count) * MemoryLayout<thread_t>.stride))
    return Int(count)
}

private final class Stamp: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Any?
    func set(_ value: Any) { lock.withLock { stored = value } }
    func get<T>() -> T? { lock.withLock { stored as? T } }
}
