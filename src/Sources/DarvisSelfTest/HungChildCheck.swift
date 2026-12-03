import Foundation
import Darwin
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func hungChildCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-hung-child-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    var failures: [String] = []
    func check(_ row: String, _ ok: Bool, _ why: @autoclosure () -> String) {
        if ok { print("hung-child: \(row) PASS") }
        else { let line = "hung-child: \(row) FAIL: \(why())"; print(line); failures.append(line) }
    }
    func script(_ name: String, _ body: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }
    func reap(_ file: URL) {
        let text = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let group = pid_t(text), group > 1, group != getpgrp() else { return }
        kill(-group, SIGKILL)
    }
    func holder(_ name: String, _ rest: String) throws -> (URL, URL) {
        let group = root.appendingPathComponent("\(name).pgid")
        let url = try script("\(name).sh", "set -m\n(sleep 120) &\nps -o pgid= -p $! > '\(group.path)'\nset +m\n\(rest)")
        return (url, group)
    }
    let clock = ContinuousClock()
    let audio = root.appendingPathComponent("talk.caf")
    try Data(repeating: 1, count: 4_096).write(to: audio)

    do {
        let (claude, group) = try holder("claude", "exit 0")
        let start = clock.now
        let ended = await within(3 + 10) {
            do {
                for try await _ in ClaudeConversation.lines(executable: claude, arguments: [], input: "", directory: root, timeout: 3,
                                                            log: ProcessLog(directory: root.appendingPathComponent("log"), name: "claude")) {}
            } catch {}
            return true
        }
        check("H1 ClaudeConversation.lines", ended == true, "the stream did not end within 13 s (took \(clock.now - start))")
        reap(group)
    }

    do {
        let ps = try script("ps.sh", "sleep 600")
        let sessions = ClaudeDesktopSessions(home: root, ps: ps, psTimeout: 1)
        let result = await within(1 + 10) { await Task.detached { sessions.runningCommands() == nil }.value }
        check("H2 ClaudeDesktopSessions ps", result == true, "expected nil within 11 s, got \(String(describing: result))")
    }

    do {
        let (mdfind, group) = try holder("mdfind", "echo \"$2/notes.txt\"\nsleep 600")
        let driver = SystemMacPresenceDriver()
        let result = await within(5 + 10) { (try? await driver.spotlight("notes", limit: 10, mdfind: mdfind, timeout: 5))?.count }
        check("H3 SystemMacPresenceDriver.spotlight", result == 0, "expected no hits within 15 s, got \(String(describing: result))")
        reap(group)
    }

    do {
        let afconvert = try script("afconvert-xai.sh", "sleep 600")
        let folder = root.appendingPathComponent("xai", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let result = await within(1 + 10) { () -> String in
            do { _ = try await XAISpeechTranscriber.convert(audio, into: folder, afconvert: afconvert, timeout: 1); return "converted" }
            catch { return String(describing: error) }
        }
        check("H4 XAISpeechTranscriber.convert", result == String(describing: CloudVoiceFailure.format),
              "expected the format failure within 11 s, got \(result ?? "nothing")")
    }

    do {
        let afconvert = try script("afconvert-whisper.sh", "sleep 600")
        let result = await within(1 + 10) { await RemoteWhisperTranscriber.compact(audio, afconvert: afconvert, timeout: 1) == nil }
        check("H5 RemoteWhisperTranscriber.compact", result == true, "expected nil (send the original) within 11 s, got \(String(describing: result))")
    }

    do {
        let (whisper, group) = try holder("whisper", "cat > /dev/null\necho '{\"text\": \"안녕하세요\"}'\nexit 0")
        let transcriber = RemoteWhisperTranscriber()
        transcriber.executable = whisper
        transcriber.afconvert = URL(fileURLWithPath: "/usr/bin/false")
        transcriber.limits = (plain: 6, words: 6)
        let result = await within(6 + 10) { () -> String in
            await withCheckedContinuation { continuation in
                transcriber.transcribe(audio) { result in
                    switch result {
                    case .success(let text): continuation.resume(returning: text)
                    case .failure(let error): continuation.resume(returning: "failed: \(error)")
                    }
                }
            }
        }
        check("H6 RemoteWhisperTranscriber.transcribe", result == "안녕하세요", "expected the transcript within 16 s, got \(result ?? "nothing")")
        transcriber.cancel()
        reap(group)
    }

    do {
        let qwen = try script("qwen.sh", "exec 1>&-\ntrap '' TERM\nsleep 60")
        let resources = root.appendingPathComponent("Voice", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try Data("pass\n".utf8).write(to: resources.appendingPathComponent("qwen-speech.py"))
        try Data(repeating: 0, count: 64).write(to: resources.appendingPathComponent("clear-midhigh.wav"))
        let generator = MachineQwenGenerator(resources: resources)
        generator.executable = qwen
        let start = clock.now
        let result = await within(10) { () -> Bool in
            await withCheckedContinuation { continuation in
                generator.generate("안녕하세요", onChunk: { _ in }) { result in
                    if case .failure = result { continuation.resume(returning: true) } else { continuation.resume(returning: false) }
                }
            }
        }
        check("H7 MachineQwenGenerator closed stdout", result == true, "expected the failure within 10 s, got \(String(describing: result)) after \(clock.now - start)")
        generator.cancel()
    }

    do {
        let (claude, group) = try holder("claude-stdin", "exit 0")
        let start = clock.now
        let ended = await within(1 + 10) {
            do {
                for try await _ in ClaudeConversation.lines(executable: claude, arguments: [], input: String(repeating: "x", count: 1_000_000),
                                                            directory: root, timeout: 1,
                                                            log: ProcessLog(directory: root.appendingPathComponent("log"), name: "claude-stdin")) {}
            } catch {}
            return true
        }
        check("H8 ClaudeConversation.lines big prompt", ended == true, "the stream did not end within 11 s (took \(clock.now - start))")
        reap(group)
    }

    do {
        let pidFile = root.appendingPathComponent("qwen-term.pid")
        let qwen = try script("qwen-term.sh", "echo $$ > '\(pidFile.path)'\ntrap '' TERM\nexec sleep 120")
        let resources = root.appendingPathComponent("Voice", isDirectory: true)
        let generator = MachineQwenGenerator(resources: resources)
        generator.executable = qwen
        generator.generate("안녕하세요", onChunk: { _ in }) { _ in }
        var pid: pid_t = 0
        for _ in 0..<50 where pid == 0 {
            pid = pid_t((try? String(contentsOf: pidFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
            if pid == 0 { try? await Task.sleep(for: .milliseconds(100)) }
        }
        generator.cancel()
        var gone = false
        for _ in 0..<50 where pid > 0 && !gone {
            try? await Task.sleep(for: .milliseconds(100))
            gone = kill(pid, 0) != 0
        }
        check("H9 MachineQwenGenerator child ignoring SIGTERM", gone, "pid \(pid) still running 5 s after the session was cancelled")
        if pid > 0 && !gone { kill(pid, SIGKILL) }
    }

    do {
        let (ssh, group) = try holder("studio-ssh", "sleep 600")
        let start = clock.now
        let result = await within(1 + 10) { () -> String in
            let (reachable, whisper, ds4) = await RemoteProbe.check(ssh: ssh, timeout: 1, host: "probe-host")
            return "\(reachable),\(whisper),\(ds4)"
        }
        let started = FileManager.default.fileExists(atPath: group.path)
        check("H10 RemoteProbe.check", started && result == "false,false,false",
              "expected false,false,false within 11 s from a started helper (started: \(started)), got \(result ?? "nothing") after \(clock.now - start)")
        reap(group)
    }

    guard failures.isEmpty else { throw CheckError.failed(failures.joined(separator: "\n")) }
    print("HUNG_CHILD_OK")
}

@MainActor
private func within<T: Sendable>(_ seconds: Double, _ work: @escaping @MainActor () async -> T) async -> T? {
    await withCheckedContinuation { continuation in
        let once = ResumeOnce(continuation)
        Task { @MainActor in once.resume(await work()) }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { once.resume(nil) }
    }
}

private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?
    init(_ continuation: CheckedContinuation<T?, Never>) { self.continuation = continuation }
    func resume(_ value: T?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
