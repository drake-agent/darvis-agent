import Foundation
import CryptoKit

public struct CodingVariant: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable, Equatable {
        case open
        case picked
        case folded
    }
    public var group: UUID
    public var letter: String
    public var count: Int
    public var state: State

    public init(group: UUID, letter: String, count: Int, state: State = .open) {
        self.group = group; self.letter = letter; self.count = count; self.state = state
    }

    public static let counts = 2...3
    public static let letters = ["A", "B", "C"]
    public static let angleLimit = 80

    public static func asksVersions(_ text: String) -> Bool {
        text.range(of: #"(두|세|2|3)\s*(가지|개의?\s*버전|버전|안으로|시안)|여러\s*(버전|가지|시안)|버전\s*(두|세|2|3)\s*개"#,
                   options: .regularExpression) != nil
    }

    public static func briefLine(letter: String, count: Int, angle: String?) -> String {
        "버전 \(letter)/\(count)" + (angle.map { ": \($0)" } ?? "") // copy:prompt
    }

    public static func angle(of task: TaskRecord) -> String? {
        guard let variant = task.codingVariant, let last = task.prompt.components(separatedBy: "\n").last else { return nil }
        let head = briefLine(letter: variant.letter, count: variant.count, angle: nil) + ": "
        guard last.hasPrefix(head) else { return nil }
        let angle = String(last.dropFirst(head.count)).trimmingCharacters(in: .whitespaces)
        return angle.isEmpty ? nil : angle
    }

    public static func group(approval: UUID) -> UUID { uuid("dispatch_coding:variants:\(approval.uuidString)") }

    public static func requestID(approval: UUID, letter: String) -> UUID { uuid("dispatch_coding:\(approval.uuidString):\(letter)") }

    static func uuid(_ seed: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // design-ok:
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // design-ok:
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    public static func groups(_ tasks: [TaskRecord]) -> [(group: UUID, versions: [TaskRecord])] {
        var order: [UUID] = [], members: [UUID: [TaskRecord]] = [:]
        for task in tasks.sorted(by: { $0.createdAt < $1.createdAt }) where task.reviewOf == nil {
            guard let group = task.codingVariant?.group else { continue }
            if members[group] == nil { order.append(group) }
            members[group, default: []].append(task)
        }
        return order.map { group in
            (group, (members[group] ?? []).sorted { ($0.codingVariant?.letter ?? "") < ($1.codingVariant?.letter ?? "") })
        }
    }

    public static func fanInPart(_ tasks: [TaskRecord]) -> String {
        groups(tasks).map { group in
            let letters = group.versions.compactMap { $0.codingVariant?.letter }.joined(separator: "·")
            let picked = group.versions.first { $0.codingVariant?.state == .picked }?.codingVariant?.letter
            return " · 버전 묶음 \(group.group.uuidString) \(letters)" + (picked.map { " (고른 것 \($0))" } ?? "") // copy:prompt
        }.joined()
    }
}

extension TaskStore {
    public func pickVariant(group: UUID, letter: String) throws -> Bool {
        let letter = letter.uppercased()
        let members = records.indices.filter { records[$0].codingVariant?.group == group && records[$0].reviewOf == nil }
        guard !members.isEmpty, members.contains(where: { records[$0].codingVariant?.letter == letter }) else { return false }
        var next = records
        for index in members {
            let picked = next[index].codingVariant?.letter == letter
            next[index].codingVariant?.state = picked ? .picked : .folded
        }
        try persist(next)
        records = next
        return true
    }
}
