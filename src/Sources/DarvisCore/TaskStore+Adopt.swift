import Foundation

extension TaskStore {
    public func adoptClaudeSession(source: String, title: String, project: String) throws -> TaskRecord {
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        guard UUID(uuidString: source) != nil, !project.isEmpty, project.utf8.count <= 4096 else { throw DarvisError.invalidRequest }
        let source = source.lowercased()
        if let existing = records.last(where: { $0.kind == .claude && $0.forkedFrom == source && $0.projectPath == project }),
           existing.canFollowUp, !records.contains(where: { $0.parentTaskID == existing.id }) {
            return existing
        }
        guard records.count < 2000 else { throw DarvisError.invalidRequest }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var record = TaskRecord(kind: .claude, title: String((name.isEmpty ? "이어받은 Claude 세션" : name).prefix(48)), // copy:fixture
                                prompt: name.isEmpty ? "이어받은 Claude 세션" : name, target: CodingAgent.claude.title, // copy:fixture
                                projectPath: project, status: .completed, progress: "이어받음 · 다음 말부터 Darvis에서 이어 가요", // copy:prompt
                                threadID: UUID().uuidString.lowercased())
        record.forkedFrom = source
        let next = records + [record]
        try persist(next); records = next
        return record
    }
}
