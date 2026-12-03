import Foundation

public enum TextGrabKind: String, Codable, Sendable, CaseIterable {
    case text, link, code
}

public struct TextGrabRecord: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var text: String
    public var kind: TextGrabKind
    public var engine: String
    public var app: String?
    public var createdAt: Date

    public init(id: UUID = UUID(), text: String, kind: TextGrabKind, engine: String, app: String?, createdAt: Date = Date()) {
        self.id = id; self.text = text; self.kind = kind; self.engine = engine; self.app = app; self.createdAt = createdAt
    }
}

public enum TextGrabText {
    public static func merge(primary: String, reference: String) -> String {
        let a = Array(primary), b = Array(reference)
        guard !a.isEmpty, !b.isEmpty, a != b, a.count * b.count <= 25_000_000 else { return primary }
        let ops = alignment(a, b)
        var out: [Character] = []
        for (index, op) in ops.enumerated() {
            switch op {
            case .equal(let range, _): out.append(contentsOf: a[range])
            case .delete(let range): out.append(contentsOf: a[range])
            case .insert: break
            case .replace(let ra, let rb):
                if ra.count == 1, rb.count == 1, isHangul(a[ra.lowerBound]), isHangul(b[rb.lowerBound]),
                   index > 0, case .equal(let before, _) = ops[index - 1], before.count >= 2,
                   index + 1 < ops.count, case .equal(let after, _) = ops[index + 1], after.count >= 2 {
                    out.append(b[rb.lowerBound])
                } else {
                    out.append(contentsOf: a[ra])
                }
            }
        }
        return String(out)
    }

    public static func isHangul(_ character: Character) -> Bool {
        character.unicodeScalars.count == 1 && (0xAC00...0xD7A3).contains(character.unicodeScalars.first!.value)
    }

    public static func clean(_ text: String) -> String {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines: [String] = []
        for line in unified.split(separator: "\n", omittingEmptySubsequences: false) {
            var end = line.endIndex
            while end > line.startIndex {
                let prev = line.index(before: end)
                if line[prev].isWhitespace { end = prev } else { break }
            }
            let trimmed = String(line[..<end])
            if trimmed.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(trimmed)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    public static func kind(of text: String) -> TextGrabKind {
        link(in: text) == nil ? .text : .link
    }

    public static func link(in text: String) -> URL? {
        let joined = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: "")
        guard !joined.isEmpty, !joined.contains(" "), joined.count <= 2048 else { return nil }
        let candidate = joined.contains("://") ? joined : (joined.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(/\S*)?$"#, options: .regularExpression) != nil ? "https://" + joined : "")
        guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, host.contains(".") else { return nil }
        return url
    }

    public static func preview(_ text: String, limit: Int = 60) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count <= limit ? flat : String(flat.prefix(limit - 1)) + "…"
    }

    public static func refineLines(_ lines: [String], with model: String) -> [String] {
        let joined = lines.joined(separator: "\n")
        let a = Array(joined), b = Array(model)
        guard !lines.isEmpty, !b.isEmpty, a.count * b.count <= 25_000_000 else { return lines }
        let ops = alignment(a, b)
        struct AOp {
            let ra: Range<Int>
            let rb: Range<Int>
            let isDelete: Bool
            let isEqual: Bool
            let deleteTarget: Int
        }
        var aOps: [AOp] = []
        aOps.reserveCapacity(ops.count)
        var lastB = 0
        for op in ops {
            switch op {
            case .equal(let x, let y):
                lastB = y.upperBound
                aOps.append(AOp(ra: x, rb: y, isDelete: false, isEqual: true, deleteTarget: lastB))
            case .replace(let x, let y):
                lastB = y.upperBound
                aOps.append(AOp(ra: x, rb: y, isDelete: false, isEqual: false, deleteTarget: lastB))
            case .insert(let y):
                lastB = y.upperBound
            case .delete(let x):
                aOps.append(AOp(ra: x, rb: 0..<0, isDelete: true, isEqual: false, deleteTarget: lastB))
            }
        }
        func target(_ i: Int, end: Bool) -> Int {
            var lo = 0, hi = aOps.count
            while lo < hi {
                let mid = (lo + hi) >> 1
                let ra = aOps[mid].ra
                if end {
                    if ra.upperBound < i { lo = mid + 1 } else { hi = mid }
                } else {
                    if ra.upperBound <= i { lo = mid + 1 } else { hi = mid }
                }
            }
            if lo < aOps.count {
                let op = aOps[lo]
                let inside = end ? (op.ra.lowerBound < i && i <= op.ra.upperBound) : (op.ra.lowerBound <= i && i < op.ra.upperBound)
                if inside {
                    if op.isDelete { return op.deleteTarget }
                    return op.rb.lowerBound + (i - op.ra.lowerBound) * op.rb.count / max(op.ra.count, 1)
                }
            }
            return end ? b.count : 0
        }
        var result: [String] = []
        result.reserveCapacity(lines.count)
        var start = 0
        var eqCursor = 0
        for line in lines {
            let end = start + line.count
            defer { start = end + 1 }
            guard !line.isEmpty else { result.append(line); continue }
            let from = target(start, end: false), to = max(from, target(end, end: true))
            let candidate = String(b[from..<min(to, b.count)]).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            while eqCursor < aOps.count && aOps[eqCursor].ra.upperBound <= start { eqCursor += 1 }
            var matched = 0
            var scan = eqCursor
            while scan < aOps.count && aOps[scan].ra.lowerBound < end {
                let op = aOps[scan]
                if op.isEqual {
                    matched += max(0, min(op.ra.upperBound, end) - max(op.ra.lowerBound, start))
                }
                scan += 1
            }
            let similar = Double(matched) / Double(max(line.count, candidate.count, 1)) >= 0.6
            result.append(similar && !candidate.isEmpty ? merge(primary: candidate, reference: line) : line)
        }
        return result
    }

    enum Op { case equal(Range<Int>, Range<Int>), replace(Range<Int>, Range<Int>), delete(Range<Int>), insert(Range<Int>) }

    static func alignment(_ a: [Character], _ b: [Character]) -> [Op] {
        if a == b { return a.isEmpty ? [] : [.equal(0..<a.count, 0..<b.count)] }
        var charID: [Character: Int] = [:]
        charID.reserveCapacity(min(b.count, 256))
        var b2j: [[Int]] = []
        var bIDs = [Int](repeating: 0, count: b.count)
        for j in 0..<b.count {
            let ch = b[j]
            let id: Int
            if let existing = charID[ch] {
                id = existing
            } else {
                id = b2j.count
                charID[ch] = id
                b2j.append([])
            }
            bIDs[j] = id
            b2j[id].append(j)
        }
        var aIDs = [Int](repeating: -1, count: a.count)
        for i in 0..<a.count { aIDs[i] = charID[a[i]] ?? -1 }

        var prevLen = [Int](repeating: 0, count: b.count)
        var prevGen = [Int](repeating: 0, count: b.count)
        var currLen = [Int](repeating: 0, count: b.count)
        var currGen = [Int](repeating: 0, count: b.count)
        var gen = 0

        var blocks: [(Int, Int, Int)] = []
        func match(_ alo: Int, _ ahi: Int, _ blo: Int, _ bhi: Int) {
            guard alo < ahi, blo < bhi else { return }
            if ahi - alo == bhi - blo {
                var same = true
                for offset in 0..<(ahi - alo) where aIDs[alo + offset] != bIDs[blo + offset] { same = false; break }
                if same { blocks.append((alo, blo, ahi - alo)); return }
            }
            var best = (alo, blo, 0)
            var prevTick = 0
            for i in alo..<ahi {
                gen += 1
                let currTick = gen
                let id = aIDs[i]
                if id >= 0 {
                    let positions = b2j[id]
                    var lo = 0, hi = positions.count
                    while lo < hi {
                        let mid = (lo + hi) >> 1
                        if positions[mid] < blo { lo = mid + 1 } else { hi = mid }
                    }
                    var idx = lo
                    while idx < positions.count {
                        let j = positions[idx]
                        if j >= bhi { break }
                        let k = (j > blo && prevTick > 0 && prevGen[j - 1] == prevTick) ? prevLen[j - 1] + 1 : 1
                        currLen[j] = k
                        currGen[j] = currTick
                        if k > best.2 { best = (i - k + 1, j - k + 1, k) }
                        idx += 1
                    }
                }
                swap(&prevLen, &currLen)
                swap(&prevGen, &currGen)
                prevTick = currTick
            }
            guard best.2 > 0 else { return }
            match(alo, best.0, blo, best.1)
            blocks.append(best)
            match(best.0 + best.2, ahi, best.1 + best.2, bhi)
        }
        match(0, a.count, 0, b.count)
        var ops: [Op] = [], i = 0, j = 0
        for (ai, bj, size) in blocks + [(a.count, b.count, 0)] {
            if i < ai && j < bj { ops.append(.replace(i..<ai, j..<bj)) }
            else if i < ai { ops.append(.delete(i..<ai)) }
            else if j < bj { ops.append(.insert(j..<bj)) }
            if size > 0 { ops.append(.equal(ai..<ai + size, bj..<bj + size)) }
            i = ai + size; j = bj + size
        }
        return ops
    }
}

public struct TextGrabHistory: Sendable {
    public static let limit = 300
    public private(set) var records: [TextGrabRecord]

    public init(records: [TextGrabRecord] = []) { self.records = Array(records.prefix(Self.limit)) }

    public mutating func add(_ record: TextGrabRecord) {
        guard !isUnavailable else { return }
        records.removeAll { $0.text == record.text }
        records.insert(record, at: 0)
        if records.count > Self.limit { records.removeLast(records.count - Self.limit) }
    }

    public mutating func remove(_ id: UUID) { records.removeAll { $0.id == id } }
    public mutating func clear() { records.removeAll() }

    public func filtered(_ query: String, kind: TextGrabKind?) -> [TextGrabRecord] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return records.filter { record in
            (kind == nil || record.kind == kind) && words.allSatisfy { record.text.lowercased().contains($0) || (record.app?.lowercased().contains($0) ?? false) }
        }
    }

    public static func load(from url: URL) -> TextGrabHistory {
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            var info = stat()
            let missing = stat(url.path, &info) != 0 && errno == ENOENT
            return missing ? TextGrabHistory() : unavailable()
        }
        guard let records = try? JSONDecoder().decode([TextGrabRecord].self, from: data) else { return unavailable() }
        return TextGrabHistory(records: records)
    }

    public private(set) var isUnavailable = false

    public struct Unavailable: Error {}

    private static func unavailable() -> TextGrabHistory {
        var history = TextGrabHistory()
        history.isUnavailable = true
        return history
    }

    public func save(to url: URL) throws {
        guard !isUnavailable else { throw Unavailable() }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ProtectedFile.replace(url, with: encoder.encode(records), protectionClass: ProtectedFile.untilFirstUnlock)
    }
}
