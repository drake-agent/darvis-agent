import Foundation

public enum CodexTaskThreads {
    public static func latest(in records: [TaskRecord], kind: TaskKind = .codex) -> [TaskRecord] {
        let codex = records.filter { $0.kind == kind }
        let superseded = Set(codex.compactMap(\.parentTaskID))
        let keys = TaskChain.keys(in: codex)
        var seen = Set<String>()
        return codex.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString > $1.id.uuidString
        }.filter { !superseded.contains($0.id) && seen.insert(keys[$0.id] ?? "task:" + $0.id.uuidString).inserted }
    }

    public static func isLatest(_ id: UUID, in records: [TaskRecord], kind: TaskKind = .codex) -> Bool {
        latest(in: records, kind: kind).contains { $0.id == id }
    }
}
