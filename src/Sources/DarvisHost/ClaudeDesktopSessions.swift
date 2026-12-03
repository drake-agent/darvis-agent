import Foundation
import DarvisCore

public struct ClaudeDesktopSessions: Sendable {
    private let home: URL
    private let ps: URL
    private let psTimeout: TimeInterval
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.init(home: home, ps: URL(fileURLWithPath: "/bin/ps")) }
    package init(home: URL, ps: URL, psTimeout: TimeInterval = 10) { self.home = home; self.ps = ps; self.psTimeout = psTimeout }

    public func list() throws -> [AgentSession] {
        let root = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey], options: [.skipsHiddenFiles])
        var candidates: [(URL, Date)] = []
        while let file = files?.nextObject() as? URL {
            guard file.lastPathComponent.hasPrefix("local_"), file.pathExtension == "json",
                  file.resolvingSymlinksInPath().path == file.standardizedFileURL.path,
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]), values.isRegularFile == true else { continue }
            candidates.append((file, values.contentModificationDate ?? .distantPast))
        }
        let running = runningCommands()
        var seen = Set<String>()
        return candidates.sorted { $0.1 > $1.1 }.prefix(500).compactMap { file, date in
            guard let data = try? Data(contentsOf: file), data.count <= 512_000,
                  let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  row["isArchived"] as? Bool != true,
                  let id = row["cliSessionId"] as? String, UUID(uuidString: id) != nil,
                  let cwd = row["cwd"] as? String, cwd.hasPrefix("/"), cwd.utf8.count <= 4096,
                  let session = row["sessionId"] as? String, session == file.deletingPathExtension().lastPathComponent,
                  let title = row["title"] as? String, !title.isEmpty,
                  let transcript = transcript(id: id, cwd: cwd), seen.insert(id).inserted else { return nil }
            let reason: String?
            if running == nil { reason = "앱의 실행 상태를 확인하지 못했어요. 다시 불러와 주세요." }
            else if running!.contains(where: { $0.localizedCaseInsensitiveContains(id) && $0.contains("claude") }) {
                reason = "Claude에서 이 대화를 닫은 뒤 다시 불러와 주세요."
            } else if !hasCompletedReply(transcript) { reason = "대화의 종료를 확인하지 못했어요. Claude에서 완료 상태를 확인해 주세요." }
            else { reason = nil }
            return AgentSession(kind: .claude, threadID: id, title: String(title.prefix(160)), directory: cwd,
                                updatedAt: date, unavailableReason: reason)
        }.prefix(100).map { $0 }
    }

    public func hasDesktopSession(cliSessionID: String) -> Bool {
        let root = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        var checked = 0
        while let file = files?.nextObject() as? URL, checked < 2000 {
            guard file.lastPathComponent.hasPrefix("local_"), file.pathExtension == "json" else { continue }
            checked += 1
            guard let data = try? Data(contentsOf: file), data.count <= 512_000,
                  let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if row["cliSessionId"] as? String == cliSessionID { return true }
        }
        return false
    }

    public func resolve(_ id: String) throws -> AgentSession {
        guard let session = try list().first(where: { $0.threadID == id }) else {
            throw DarvisError.unsupported("Claude Code 대화 없음 · 목록 새로 불러오기")
        }
        if let reason = session.unavailableReason { throw DarvisError.unsupported(reason) }
        return session
    }

    private func transcript(id: String, cwd: String) -> URL? {
        let directory = URL(fileURLWithPath: cwd).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard directory.resolvingSymlinksInPath().path == directory.path,
              FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        let file = CodingAgent.claude.transcriptRoot(home: home)
            .appendingPathComponent("\(ClaudeTranscripts.projectFolder(cwd))/\(id).jsonl")
        guard file.resolvingSymlinksInPath().path == file.standardizedFileURL.path,
              FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }

    private func hasCompletedReply(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), (try? handle.seek(toOffset: size > 512_000 ? size - 512_000 : 0)) != nil,
              let data = try? handle.readToEnd() else { return false } // pattern-ok:
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n").reversed() {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let type = row["type"] as? String else { continue }
            if type == "user" { return false }
            if type == "assistant" {
                guard let message = row["message"] as? [String: Any], let content = message["content"] as? [[String: Any]] else { return false }
                return !content.contains { $0["type"] as? String == "tool_use" } && content.contains { $0["type"] as? String == "text" }
            }
        }
        return false
    }

    package func runningCommands() -> [String]? {
        var command = ChildProcess.Command(executable: ps, arguments: ["-axo", "args="],
                                           environment: ProcessInfo.processInfo.environment, input: Data())
        command.discardsStderr = true
        let (status, output) = ChildProcess.spawnBlocking(command, timeout: psTimeout)
        guard status == 0 else { return nil }
        return output.split(separator: "\n").map(String.init)
    }
}
