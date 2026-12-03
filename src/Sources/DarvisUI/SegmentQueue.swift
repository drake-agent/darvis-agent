import Foundation

package struct SegmentQueue<Segment> {
    package static var maxSegments: Int { 8 }
    package static var maxAge: TimeInterval { 60 }
    package static var transcribeDeadline: Duration { .seconds(45) }
    package static var dropNotice: String { "말이 밀려 오래된 말을 버렸어요" }

    private var queued: [(segment: Segment, endedAt: Date)] = []
    package private(set) var active: Segment?

    package init() {}

    package var waiting: [Segment] { queued.map(\.segment) }
    package var isEmpty: Bool { queued.isEmpty }

    @discardableResult
    package mutating func append(_ segment: Segment, endedAt: Date) -> [Segment] {
        queued.append((segment, endedAt))
        let over = queued.count - Self.maxSegments
        guard over > 0 else { return [] }
        defer { queued.removeFirst(over) }
        return queued.prefix(over).map(\.segment)
    }

    package mutating func next(now: Date) -> (segment: Segment?, dropped: [Segment]) {
        var dropped: [Segment] = []
        while let first = queued.first, now.timeIntervalSince(first.endedAt) > Self.maxAge {
            dropped.append(queued.removeFirst().segment)
        }
        guard !queued.isEmpty else { return (nil, dropped) }
        let segment = queued.removeFirst().segment
        active = segment
        return (segment, dropped)
    }

    package mutating func finishActive() { active = nil }

    package mutating func cancelAll() -> [Segment] {
        let all = (active.map { [$0] } ?? []) + waiting
        queued.removeAll()
        active = nil
        return all
    }
}
