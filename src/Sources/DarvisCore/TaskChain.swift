import Foundation

enum TaskChain {
    static func key(for record: TaskRecord, in records: [UUID: TaskRecord]) -> String {
        var current = record
        var visited = Set<UUID>()
        while visited.insert(current.id).inserted {
            if let thread = current.threadID, !thread.isEmpty { return "thread:" + thread.lowercased() }
            guard let parentID = current.parentTaskID, let parent = records[parentID] else { break }
            current = parent
        }
        return "task:" + current.id.uuidString
    }

    static func keys(in records: [TaskRecord]) -> [UUID: String] {
        var indexByID: [UUID: Int] = [:]
        indexByID.reserveCapacity(records.count)
        for (index, record) in records.enumerated() where indexByID[record.id] == nil {
            indexByID[record.id] = index
        }
        var resolved = [String?](repeating: nil, count: records.count)
        var path: [Int] = []
        var onPath = Set<Int>()
        for start in records.indices {
            if resolved[start] != nil { continue }
            path.removeAll(keepingCapacity: true)
            onPath.removeAll(keepingCapacity: true)
            var current = start
            var result: String?
            while true {
                if let cached = resolved[current] { result = cached; break }
                if let thread = records[current].threadID, !thread.isEmpty {
                    path.append(current)
                    result = "thread:" + thread.lowercased()
                    break
                }
                if !onPath.insert(current).inserted {
                    result = "task:" + records[current].id.uuidString
                    break
                }
                path.append(current)
                guard let parentID = records[current].parentTaskID, let next = indexByID[parentID] else {
                    result = "task:" + records[current].id.uuidString
                    break
                }
                current = next
            }
            if let result, onPath.isEmpty || !onPath.contains(current) {
                for node in path { resolved[node] = result }
            } else {
                var visited = Set<Int>()
                var walk = start
                var last = start
                while visited.insert(walk).inserted {
                    if let thread = records[walk].threadID, !thread.isEmpty {
                        resolved[start] = "thread:" + thread.lowercased()
                        break
                    }
                    last = walk
                    guard let parentID = records[walk].parentTaskID, let next = indexByID[parentID] else { break }
                    walk = next
                }
                if resolved[start] == nil { resolved[start] = "task:" + records[last].id.uuidString }
            }
        }
        var out: [UUID: String] = [:]
        out.reserveCapacity(indexByID.count)
        for (id, index) in indexByID {
            out[id] = resolved[index] ?? "task:" + id.uuidString
        }
        return out
    }
}
