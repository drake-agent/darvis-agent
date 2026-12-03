import Foundation
import AppKit
import Darwin
import DarvisCore

public enum TerminalHandoff {
    static let folderName = "terminal-handoff"
    static let startGrace: TimeInterval = 120
    static let claimGrace: TimeInterval = 600

    static func folder(_ logDirectory: URL) -> URL { logDirectory.appendingPathComponent(folderName, isDirectory: true) }

    static func lockName(session: String, state: String, token: String) -> String { "\(session).\(state).\(token)" }

    public static func isHeld(_ logDirectory: URL, session: String, now: Date = Date()) -> Bool {
        guard let id = try? TerminalResume.sessionID(session) else { return false }
        let directory = folder(logDirectory)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return false }
        for name in names where name.hasPrefix(id + ".wait.") || name.hasPrefix(id + ".run.") {
            let file = directory.appendingPathComponent(name)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) else {
                return true
            }
            let written = (attributes[.modificationDate] as? Date) ?? now
            let held: Bool
            if name.hasPrefix(id + ".wait.") {
                held = now.timeIntervalSince(written) < startGrace
            } else {
                guard let data = try? Data(contentsOf: file) else { return true }
                let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if let pid = Int32(text), pid > 1 { held = processAlive(pid, startedBy: written) }
                else { held = text.isEmpty && now.timeIntervalSince(changed(file) ?? now) < claimGrace }
            }
            if held { return true }
            if unlink(file.path) != 0, errno == ENOENT, name.hasPrefix(id + ".wait.") { return true }
        }
        return false
    }

    static func changed(_ file: URL) -> Date? {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_ctimespec.tv_sec) + TimeInterval(info.st_ctimespec.tv_nsec) / 1_000_000_000)
    }

    static func processAlive(_ pid: Int32, startedBy date: Date) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return false }
        let start = info.kp_proc.p_starttime
        let started = Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
        return started <= date.addingTimeInterval(1)
    }

    static func prepare(_ logDirectory: URL, session: String, folder: String, arguments: [String]) throws -> (script: URL, wait: URL) {
        let directory = Self.folder(logDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let token = UUID().uuidString.lowercased()
        let wait = directory.appendingPathComponent(lockName(session: session, state: "wait", token: token))
        let run = directory.appendingPathComponent(lockName(session: session, state: "run", token: token))
        guard FileManager.default.createFile(atPath: wait.path, contents: Data(), attributes: [.posixPermissions: 0o600]) else {
            throw DarvisError.unsupported(TerminalResume.noFolder)
        }
        let file = directory.appendingPathComponent("\(token).command")
        let text = TerminalResume.script(folder: folder, arguments: arguments, wait: wait.path, run: run.path)
        guard FileManager.default.createFile(atPath: file.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o700]) else {
            try? FileManager.default.removeItem(at: wait)
            throw DarvisError.unsupported(TerminalResume.noFolder)
        }
        return (file, wait)
    }

    @MainActor static func openInTerminal(_ script: URL) async throws {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw DarvisError.unsupported(TerminalResume.noTerminal)
        }
        let config = NSWorkspace.OpenConfiguration(); config.activates = true
        let _: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.open([script], withApplicationAt: app, configuration: config) { opened, error in
                if let error { continuation.resume(throwing: error) }
                else if let opened { continuation.resume(returning: opened) }
                else { continuation.resume(throwing: DarvisError.unsupported(TerminalResume.noTerminal)) }
            }
        }
    }
}

extension HostClient {
    public func openInTerminal(_ id: UUID) async throws -> TaskRecord {
        guard let record = await store.get(id) else { throw DarvisError.missingTask }
        try await refuseOpen(record)
        if record.agentConversation != true, record.externalAgentSession == nil { try validateProject(record.projectPath) }
        let session = try TerminalResume.sessionID(record.threadID)
        let folder = try await terminalDirectory(record)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw DarvisError.unsupported(TerminalResume.noFolder)
        }
        let executable = (record.kind == .claude ? claudeExecutable : codexExecutable)?.path ?? record.kind.rawValue
        let arguments = try TerminalResume.arguments(kind: record.kind, executable: executable, session: session)
        let current = try await refuseOpen(record)
        let prepared = try TerminalHandoff.prepare(logDirectory, session: session, folder: folder.path, arguments: arguments)
        do { try await TerminalHandoff.openInTerminal(prepared.script) } catch {
            try? FileManager.default.removeItem(at: prepared.script)
            try? FileManager.default.removeItem(at: prepared.wait)
            throw error
        }
        return current
    }

    @discardableResult private func refuseOpen(_ record: TaskRecord) async throws -> TaskRecord {
        let tasks = await store.all()
        guard let current = tasks.first(where: { $0.id == record.id }) else { throw DarvisError.missingTask }
        let live = Set(running.filter { $0.value.claude != nil || $0.value.codex != nil }.map(\.key))
        let busy = TerminalResume.busy(current, in: tasks, live: live)
        let held = current.threadID.map { TerminalHandoff.isHeld(logDirectory, session: $0) } ?? false
        if let reason = TerminalResume.refusal(current, busy: busy, held: held) { throw DarvisError.unsupported(reason) }
        return current
    }

    package func refuseTerminalHeld(_ session: String?) throws {
        guard let session, TerminalHandoff.isHeld(logDirectory, session: session) else { return }
        throw DarvisError.unsupported(TerminalResume.heldInTerminal)
    }
}
