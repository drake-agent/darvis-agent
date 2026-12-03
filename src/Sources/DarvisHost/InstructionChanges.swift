import Foundation
import CryptoKit
import Darwin
import DarvisCore

struct InstructionSnapshot: Sendable {
    enum State: Sendable, Equatable {
        case content(digest: Data, text: String?)
        case unread(size: Int64, modified: Double)
        case unreadable
    }

    static let names: Set<String> = ["agents.md", "claude.md", "agents.override.md", "claude.local.md"]
    static let maxBytes = 1_048_576
    static let maxFiles = 50

    let root: String
    var files: [String: State] = [:]
    var readable: Set<String> = []
    var blind: [String] = []

    static func take(_ directory: URL, after start: InstructionSnapshot? = nil) -> InstructionSnapshot? {
        guard let root = realPath(directory.path) else { return nil }
        if let start, start.root != root { return nil }
        var snapshot = InstructionSnapshot(root: root)
        let (keys, blind) = watched(root: root)
        snapshot.blind = blind
        if let start {
            for key in keys where start.files[key] != nil && start.readable.contains(key) { snapshot.readable.insert(key) }
            for key in keys where start.files[key] == nil && snapshot.readable.count < maxFiles { snapshot.readable.insert(key) }
        } else {
            snapshot.readable = Set(keys.prefix(maxFiles))
        }
        for key in keys { snapshot.files[key] = state(root + "/" + key, root: root, read: snapshot.readable.contains(key)) }
        return snapshot
    }

    static func watched(root: String) -> (keys: [String], blind: [String]) {
        var keys = Set<String>()
        var blind: [String] = []
        let base = URL(fileURLWithPath: root, isDirectory: true)
        let properties: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: properties, options: []) { url, _ in
            if let relative = relativePath(url.path, root: root) { blind.append(relative) }
            return true
        }
        while let url = walker?.nextObject() as? URL {
            guard let relative = relativePath(url.path, root: root) else { continue }
            let name = url.lastPathComponent.lowercased()
            let values = try? url.resourceValues(forKeys: Set(properties))
            if values?.isSymbolicLink != true, values?.isDirectory == true {
                guard isInternal(name) else { continue }
                walker?.skipDescendants()
                if name == claudeFolder {
                    guard let children = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { blind.append(relative); continue }
                    for child in children where names.contains(child.lowercased()) {
                        if let key = key(root + "/" + relative + "/" + child, relative: relative + "/" + child, root: root) { keys.insert(key) }
                    }
                }
                continue
            }
            guard names.contains(name), let key = key(root + "/" + relative, relative: relative, root: root) else { continue }
            keys.insert(key)
        }
        let ordered = keys.sorted { lhs, rhs in
            let left = lhs.split(separator: "/").count, right = rhs.split(separator: "/").count
            return left != right ? left < right : lhs.lowercased() < rhs.lowercased()
        }
        return (ordered, blind)
    }

    static func key(_ path: String, relative: String, root: String) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return relative
        case S_IFLNK:
            guard let target = realPath(path), let inside = relativePath(target, root: root),
                  watchedFolder(inside.split(separator: "/").dropLast().map { $0.lowercased() }),
                  names.contains((inside.split(separator: "/").last.map(String.init) ?? "").lowercased()),
                  lstat(target, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            return inside
        default: return nil
        }
    }

    static let claudeFolder = ".claude"

    static func watchedFolder(_ folders: [String]) -> Bool {
        var outer = folders[...]
        if outer.last == claudeFolder { outer = outer.dropLast() }
        return !outer.contains(where: isInternal)
    }

    static func isInternal(_ name: String) -> Bool { ProtectedPaths.folders.contains(name) || name.hasPrefix(".env.") }

    static func relativePath(_ path: String, root: String) -> String? {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix), path.count > prefix.count else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func state(_ path: String, root: String, read: Bool) -> State {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return .unreadable }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .unreadable }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0, relativePath(String(cString: buffer), root: root) != nil else { return .unreadable }
        let unread = State.unread(size: Int64(info.st_size),
                                  modified: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        guard read, info.st_size <= maxBytes else { return unread }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while data.count <= maxBytes {
            let count = Darwin.read(descriptor, &chunk, chunk.count)
            if count < 0 { if errno == EINTR { continue }; return .unreadable }
            if count == 0 { break }
            data.append(chunk, count: count)
        }
        guard data.count <= maxBytes else { return unread }
        let text = String(data: data, encoding: .utf8).map(SecretText.scrub)
        return .content(digest: Data(SHA256.hash(data: data)), text: text)
    }

    func changes(to end: InstructionSnapshot) -> [InstructionChange] {
        func under(_ folders: [String], _ key: String) -> Bool { folders.contains { key.hasPrefix($0 + "/") } }
        var rows: [InstructionChange] = []
        for key in Set(files.keys).union(end.files.keys).sorted() {
            switch (files[key], end.files[key]) {
            case (nil, .content(_, let text)?):
                guard !under(blind, key) else { continue }
                rows.append(InstructionDiff.row(key, kind: .created, old: "", new: text))
            case (nil, .unread?):
                guard !under(blind, key) else { continue }
                rows.append(.init(path: key, kind: .created, note: .tooLarge))
            case (.content(_, let text)?, nil):
                guard !under(end.blind, key) else { continue }
                rows.append(InstructionDiff.row(key, kind: .deleted, old: text, new: ""))
            case (.unread?, nil):
                guard !under(end.blind, key) else { continue }
                rows.append(.init(path: key, kind: .deleted, note: .tooLarge))
            case (.content(let old, let oldText)?, .content(let new, let newText)?):
                guard old != new else { continue }
                rows.append(InstructionDiff.row(key, kind: .modified, old: oldText, new: newText))
            case (.unread(let size, let time)?, .unread(let newSize, let newTime)?):
                guard size != newSize || time != newTime else { continue }
                rows.append(.init(path: key, kind: .modified, note: .tooLarge))
            case (.content?, .unread?), (.unread?, .content?):
                rows.append(.init(path: key, kind: .modified, note: .tooLarge))
            default:
                continue
            }
        }
        return rows
    }
}

enum InstructionDiff {
    static let context = 2

    static func row(_ path: String, kind: InstructionChange.Kind, old: String?, new: String?) -> InstructionChange {
        guard let old, let new else { return .init(path: path, kind: kind, note: .notText) }
        let marks = diff(lines(old), lines(new))
        let added = marks.filter { $0.mark == .added }.count, removed = marks.filter { $0.mark == .removed }.count
        let (limited, dropped) = limitBlocks(marks)
        let shown = trimmed(limited)
        let kept = Array(shown.prefix(InstructionChange.maxLines))
        let hidden = dropped + shown.dropFirst(kept.count).filter { $0.mark == .added || $0.mark == .removed }.count
        return .init(path: path, kind: kind, added: added, removed: removed, lines: kept, hiddenLines: hidden > 0 ? hidden : nil)
    }

    static let blockSide = 40

    static func limitBlocks(_ marks: [InstructionChange.Line]) -> ([InstructionChange.Line], Int) {
        var result: [InstructionChange.Line] = []
        var dropped = 0
        var seen: [InstructionChange.Line.Mark: Int] = [:]
        for line in marks {
            guard line.mark == .added || line.mark == .removed else { seen = [:]; result.append(line); continue }
            let count = seen[line.mark, default: 0]
            seen[line.mark] = count + 1
            if count < blockSide { result.append(line) }
            else {
                dropped += 1
                if count == blockSide { result.append(.init(.gap, "")) }
            }
        }
        return (result, dropped)
    }

    static func lines(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if character == "\n" || character == "\r\n" { result.append(current); current = "" }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    static func shown(_ line: String) -> String {
        var text = line
        while let last = text.last, last == "\n" || last == "\r\n" || last == "\r" { text.removeLast() }
        return text
    }

    static func diff(_ old: [String], _ new: [String]) -> [InstructionChange.Line] {
        var head = 0
        while head < old.count, head < new.count, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < new.count - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let a = Array(old[head..<(old.count - tail)]), b = Array(new[head..<(new.count - tail)])
        var middle: [InstructionChange.Line] = []
        if a.count * b.count <= 4_000_000 {
            let width = b.count + 1
            var table = [Int32](repeating: 0, count: (a.count + 1) * width)
            for i in stride(from: a.count - 1, through: 0, by: -1) {
                for j in stride(from: b.count - 1, through: 0, by: -1) {
                    table[i * width + j] = a[i] == b[j] ? table[(i + 1) * width + j + 1] + 1
                        : max(table[(i + 1) * width + j], table[i * width + j + 1])
                }
            }
            var i = 0, j = 0
            while i < a.count || j < b.count {
                if i < a.count, j < b.count, a[i] == b[j] { middle.append(.init(.context, shown(a[i]))); i += 1; j += 1 }
                else if i < a.count, j == b.count || table[(i + 1) * width + j] >= table[i * width + j + 1] {
                    middle.append(.init(.removed, shown(a[i]))); i += 1
                } else { middle.append(.init(.added, shown(b[j]))); j += 1 }
            }
        } else {
            middle = shortestEdit(a, b) ?? (a.map { .init(.removed, shown($0)) } + b.map { .init(.added, shown($0)) })
        }
        return old[..<head].map { .init(.context, shown($0)) } + middle + old[(old.count - tail)...].map { .init(.context, shown($0)) }
    }

    static let maxEdits = 1_000

    static func shortestEdit(_ a: [String], _ b: [String]) -> [InstructionChange.Line]? {
        let n = a.count, m = b.count, offset = maxEdits + 1
        var v = [Int](repeating: 0, count: 2 * maxEdits + 3)
        var trace: [[Int]] = []
        for d in 0...maxEdits {
            trace.append(v)
            for k in stride(from: -d, through: d, by: 2) {
                var x = k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]) ? v[offset + k + 1] : v[offset + k - 1] + 1
                var y = x - k
                while x < n, y < m, a[x] == b[y] { x += 1; y += 1 }
                v[offset + k] = x
                guard x >= n, y >= m else { continue }
                var result: [InstructionChange.Line] = []
                var i = n, j = m
                for step in stride(from: d, to: 0, by: -1) {
                    let before = trace[step], diagonal = i - j
                    let down = diagonal == -step || (diagonal != step && before[offset + diagonal - 1] < before[offset + diagonal + 1])
                    let previous = down ? diagonal + 1 : diagonal - 1
                    let fromX = before[offset + previous], fromY = fromX - previous
                    while i > fromX, j > fromY { i -= 1; j -= 1; result.append(.init(.context, shown(a[i]))) }
                    if down { j -= 1; result.append(.init(.added, shown(b[j]))) } else { i -= 1; result.append(.init(.removed, shown(a[i]))) }
                }
                while i > 0, j > 0 { i -= 1; j -= 1; result.append(.init(.context, shown(a[i]))) }
                return result.reversed()
            }
        }
        return nil
    }

    static func trimmed(_ marks: [InstructionChange.Line]) -> [InstructionChange.Line] {
        let changed = marks.indices.filter { marks[$0].mark != .context }
        var keep = Set<Int>()
        for index in changed { for near in max(0, index - context)...min(marks.count - 1, index + context) { keep.insert(near) } }
        var result: [InstructionChange.Line] = []
        var skipped = false
        for index in marks.indices {
            if keep.contains(index) {
                if skipped { result.append(.init(.gap, "")); skipped = false }
                result.append(marks[index])
            } else { skipped = true }
        }
        if skipped, !result.isEmpty { result.append(.init(.gap, "")) }
        return result
    }
}

struct InstructionWindows {
    struct Window { let root: String; let start: Int; var end: Int? }
    private var tick = 0
    private var windows: [UUID: Window] = [:]
    private var open: [UUID: UUID] = [:]

    mutating func begin(_ task: UUID, root: String) {
        _ = end(task)
        tick += 1
        let id = UUID()
        windows[id] = Window(root: root, start: tick, end: nil)
        open[task] = id
    }

    mutating func end(_ task: UUID) -> Bool {
        guard let id = open.removeValue(forKey: task), var window = windows[id] else { return false }
        tick += 1
        window.end = tick
        windows[id] = window
        let overlapped = windows.contains { other, run in
            other != id && run.start < tick && window.start < (run.end ?? Int.max) && Self.related(run.root, window.root)
        }
        let earliest = open.values.compactMap { windows[$0]?.start }.min() ?? Int.max
        windows = windows.filter { $0.value.end.map { $0 > earliest } ?? true }
        return overlapped
    }

    static func related(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/") }
}

struct InstructionChangeStore {
    let folder: URL

    init(directory: URL) { folder = directory.appendingPathComponent("instruction-changes", isDirectory: true) }

    func save(_ id: UUID, _ rows: [InstructionChange]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(folder.path, 0o700) == 0 else { throw DarvisError.transport("지시 파일 변경 저장 실패") }
        try ProtectedFile.replace(file(id), with: JSONEncoder().encode(rows), permissions: 0o600)
    }

    func load(keeping tasks: Set<UUID>) -> [UUID: [InstructionChange]] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [:] }
        var result: [UUID: [InstructionChange]] = [:]
        for name in names where name.hasSuffix(".json") {
            guard let id = UUID(uuidString: String(name.dropLast(5))) else { continue }
            guard tasks.contains(id) else { continue }
            let file = folder.appendingPathComponent(name)
            if let data = try? Data(contentsOf: file), let rows = try? JSONDecoder().decode([InstructionChange].self, from: data), !rows.isEmpty {
                result[id] = rows
            }
        }
        return result
    }

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString.lowercased() + ".json") }
}

extension HostClient {
    static func watchesInstructions(_ record: TaskRecord) -> Bool {
        record.kind.isCodingAgent && (record.agentConversation != true || record.externalAgentSession != nil)
    }

    func beginInstructionWatch(_ record: TaskRecord, directory: URL) async {
        guard Self.watchesInstructions(record), let root = InstructionSnapshot.realPath(directory.path) else { return }
        instructionStarting.insert(record.id)
        instructionWindows.begin(record.id, root: root)
        let snapshot = await Task.detached { InstructionSnapshot.take(directory) }.value
        instructionStarting.remove(record.id)
        guard let snapshot else { _ = instructionWindows.end(record.id); return }
        instructionWatches[record.id] = snapshot
        if let current = await store.get(record.id), current.status.isTerminal || current.generation != record.generation {
            finishInstructionWatch(record.id)
        }
    }

    func finishInstructionWatch(_ id: UUID) {
        guard let start = instructionWatches.removeValue(forKey: id) else { return }
        instructionComparing.insert(id)
        Task.detached { [weak self] in
            let rows = InstructionSnapshot.take(URL(fileURLWithPath: start.root), after: start).map(start.changes) ?? []
            await self?.instructionCompared(id, rows: rows)
        }
    }

    private func instructionCompared(_ id: UUID, rows: [InstructionChange]) {
        let overlapped = instructionWindows.end(id)
        defer { instructionComparing.remove(id) }
        guard !rows.isEmpty else { return }
        let marked = overlapped ? rows.map { var row = $0; row.overlapped = true; return row } : rows
        do { try InstructionChangeStore(directory: logDirectory).save(id, marked) }
        catch { NSLog("Darvis instruction changes: saving rows failed: %@", error.localizedDescription) }
        instructionChanges[id] = marked
        notifyChanged()
    }

    public func instructionWatchesIdle() -> Bool {
        instructionStarting.isEmpty && instructionWatches.isEmpty && instructionComparing.isEmpty
    }
}
