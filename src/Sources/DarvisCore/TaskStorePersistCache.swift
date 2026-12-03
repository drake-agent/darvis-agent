import Foundation

struct TaskStorePersistCache {
    private struct Entry {
        var record: TaskRecord
        var encoded: Data
    }

    private var entries: [UUID: Entry] = [:]
    private let encoder = JSONEncoder()

    mutating func encodedData(for record: TaskRecord) throws -> Data {
        if let cached = entries[record.id], cached.record.updatedAt == record.updatedAt, cached.record == record {
            return cached.encoded
        }
        let data = try encoder.encode(SecretText.forStore(record))
        entries[record.id] = Entry(record: record, encoded: data)
        return data
    }

    mutating func encodedSize(for record: TaskRecord) -> Int {
        (try? encodedData(for: record).count) ?? 0
    }

    mutating func encodeArray(_ records: [TaskRecord]) throws -> Data {
        guard !records.isEmpty else { return Data([0x5B, 0x5D]) }
        var slices: [Data] = []
        slices.reserveCapacity(records.count)
        var total = 2 + (records.count - 1)
        for record in records {
            let slice = try encodedData(for: record)
            slices.append(slice)
            total += slice.count
        }
        var out = Data(capacity: total)
        out.append(0x5B)
        for (index, slice) in slices.enumerated() {
            if index > 0 { out.append(0x2C) }
            out.append(slice)
        }
        out.append(0x5D)
        return out
    }

    mutating func prune(keeping records: [TaskRecord]) {
        guard entries.count > records.count else { return }
        let live = Set(records.map(\.id))
        entries = entries.filter { live.contains($0.key) }
    }
}
