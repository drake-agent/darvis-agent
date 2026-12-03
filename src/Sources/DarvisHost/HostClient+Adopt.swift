import Foundation
import DarvisCore

extension HostClient {
    public func adoptClaudeSession(_ sessionID: String, cwd: String, title: String) async throws -> TaskRecord {
        try beginMigrationOperation(admission: true)
        defer { migrationOperations -= 1 }
        guard UUID(uuidString: sessionID) != nil, !cwd.isEmpty else { throw DarvisError.invalidRequest }
        guard claudeExecutable != nil else { throw DarvisError.unsupported("Claude Code CLI 없음") }
        let folder = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().standardizedFileURL.path
        try validateProject(folder, kind: .claude)
        guard LiveClaudeSessions.transcript(sessionID: sessionID.lowercased(), home: claudeHome) != nil else {
            throw DarvisError.unsupported("세션 기록 없음 · 그 앱에서 한 번 말한 뒤 다시")
        }
        let record = try await store.adoptClaudeSession(source: sessionID, title: title, project: folder)
        notifyChanged()
        return record
    }

    func adoptedForkSource(_ record: TaskRecord, thread: String?) async -> String? {
        guard let thread, let parentID = record.parentTaskID, let parent = await store.get(parentID),
              let source = parent.forkedFrom, parent.threadID == thread else { return nil }
        return LiveClaudeSessions.transcript(sessionID: thread, home: claudeHome) == nil ? source : nil
    }
}
