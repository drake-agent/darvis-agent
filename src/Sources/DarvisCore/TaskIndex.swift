import Foundation

public struct TaskIndex {
    private static let positionBits: UInt32 = 24
    private static let positionMask: UInt32 = (1 << positionBits) - 1
    static let maxIndexed = Int(positionMask) - 1

    private let ids: [UUID]
    private let firstWins: Bool
    private var slots: [UInt32]
    private let shift: UInt64

    public init(_ ids: [UUID], firstWins: Bool = true) {
        self.ids = ids
        self.firstWins = firstWins
        guard ids.count <= Self.maxIndexed else { slots = []; shift = 0; return }
        var bits = 4
        while (1 << bits) < ids.count * 2 { bits += 1 }
        shift = UInt64(64 - bits)
        slots = [UInt32](repeating: 0, count: 1 << bits)
        let mask = (1 << bits) - 1
        for position in ids.indices {
            let hash = Self.hash(ids[position])
            let tag = Self.tag(hash)
            var slot = Int(truncatingIfNeeded: hash >> shift)
            while true {
                let entry = slots[slot]
                if entry == 0 { slots[slot] = tag | UInt32(position + 1); break }
                if entry & ~Self.positionMask == tag, ids[Int(entry & Self.positionMask) - 1] == ids[position] {
                    if !firstWins { slots[slot] = tag | UInt32(position + 1) }
                    break
                }
                slot = (slot + 1) & mask
            }
        }
    }

    public func position(of id: UUID) -> Int? {
        guard !slots.isEmpty else { return firstWins ? ids.firstIndex(of: id) : ids.lastIndex(of: id) }
        let hash = Self.hash(id)
        let tag = Self.tag(hash)
        let mask = slots.count - 1
        var slot = Int(truncatingIfNeeded: hash >> shift)
        while true {
            let entry = slots[slot]
            if entry == 0 { return nil }
            if entry & ~Self.positionMask == tag {
                let position = Int(entry & Self.positionMask) - 1
                if ids[position] == id { return position }
            }
            slot = (slot + 1) & mask
        }
    }

    public func contains(_ id: UUID) -> Bool { position(of: id) != nil }

    private static func hash(_ id: UUID) -> UInt64 {
        let bytes = id.uuid
        let high = UInt64(bytes.0) << 56 | UInt64(bytes.1) << 48 | UInt64(bytes.2) << 40 | UInt64(bytes.3) << 32
            | UInt64(bytes.4) << 24 | UInt64(bytes.5) << 16 | UInt64(bytes.6) << 8 | UInt64(bytes.7)
        let low = UInt64(bytes.8) << 56 | UInt64(bytes.9) << 48 | UInt64(bytes.10) << 40 | UInt64(bytes.11) << 32
            | UInt64(bytes.12) << 24 | UInt64(bytes.13) << 16 | UInt64(bytes.14) << 8 | UInt64(bytes.15)
        return (high ^ (low &* 0xff51_afd7_ed55_8ccd)) &* 0x9e37_79b9_7f4a_7c15
    }

    private static func tag(_ hash: UInt64) -> UInt32 { UInt32(truncatingIfNeeded: hash & 0xff) << positionBits }
}

public enum TaskOrder {
    public static func byCreation(_ tasks: [TaskRecord]) -> [TaskRecord] {
        ordered(tasks, keys: tasks.map { $0.createdAt.timeIntervalSinceReferenceDate })
    }

    public static func messages(of tasks: [TaskRecord]) -> [ConversationMessage] {
        var all: [ConversationMessage] = []
        var keys: [Double] = []
        let count = tasks.reduce(0) { $0 + $1.messages.count }
        all.reserveCapacity(count)
        keys.reserveCapacity(count)
        for task in tasks {
            for message in task.messages {
                all.append(message)
                keys.append(message.createdAt.timeIntervalSinceReferenceDate)
            }
        }
        return ordered(all, keys: keys)
    }

    public static func ordered<Element>(_ items: [Element], keys: [Double]) -> [Element] {
        if keys.contains(where: \.isNaN) { return keys.indices.sorted { keys[$0] < keys[$1] }.map { items[$0] } }
        if isOrdered(keys) { return items }
        guard keys.count <= Int(Int32.max) else {
            return items.indices.sorted { keys[$0] < keys[$1] || (!(keys[$1] < keys[$0]) && $0 < $1) }.map { items[$0] }
        }
        var order = [Int32](unsafeUninitializedCapacity: keys.count) { buffer, count in
            for index in 0..<keys.count { buffer[index] = Int32(truncatingIfNeeded: index) }
            count = keys.count
        }
        keys.withUnsafeBufferPointer { keys in
            order.sort { left, right in
                let a = keys[Int(left)], b = keys[Int(right)]
                return a < b || (!(b < a) && left < right)
            }
        }
        return order.map { items[Int($0)] }
    }

    public static func isOrdered(_ keys: [Double]) -> Bool {
        keys.withUnsafeBufferPointer { keys in
            guard keys.count > 1 else { return true }
            for index in 1..<keys.count where keys[index] < keys[index - 1] { return false }
            return true
        }
    }
}

public struct TaskFlags: OptionSet, Sendable, Equatable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let queued = TaskFlags(rawValue: 1 << 0)
    public static let running = TaskFlags(rawValue: 1 << 1)
    public static let awaitingInput = TaskFlags(rawValue: 1 << 2)
    public static let awaitingApproval = TaskFlags(rawValue: 1 << 3)
    public static let cancelling = TaskFlags(rawValue: 1 << 4)
    public static let terminal = TaskFlags(rawValue: 1 << 5)
    public static let hasApproval = TaskFlags(rawValue: 1 << 6)
    public static let hasInput = TaskFlags(rawValue: 1 << 7)
    public static let codingAgent = TaskFlags(rawValue: 1 << 8)

    public var showsApproval: Bool { isSuperset(of: [.awaitingApproval, .hasApproval]) }
    public var showsInput: Bool { isSuperset(of: [.awaitingInput, .hasInput]) }

    public init(status: TaskStatus, kind: TaskKind, hasApproval: Bool, hasInput: Bool) {
        var flags: TaskFlags = []
        switch status {
        case .queued: flags.insert(.queued)
        case .running: flags.insert(.running)
        case .awaitingInput: flags.insert(.awaitingInput)
        case .awaitingApproval: flags.insert(.awaitingApproval)
        case .cancelling: flags.insert(.cancelling)
        case .cancelled, .completed, .failed, .unknown: flags.insert(.terminal)
        }
        if hasApproval { flags.insert(.hasApproval) }
        if hasInput { flags.insert(.hasInput) }
        if kind.isCodingAgent { flags.insert(.codingAgent) }
        self = flags
    }

    public static func column(_ tasks: [TaskRecord]) -> [TaskFlags] {
        tasks.indices.map { index in
            TaskFlags(status: tasks[index].status, kind: tasks[index].kind,
                      hasApproval: tasks[index].pendingApproval != nil, hasInput: tasks[index].pendingInput != nil)
        }
    }
}
