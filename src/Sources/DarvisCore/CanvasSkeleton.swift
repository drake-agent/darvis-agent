import Foundation

public struct CanvasSkeleton: Equatable, Sendable {
    public enum Shape: String, Sendable, CaseIterable {
        case lanes, flow

        public var slots: Int { self == .lanes ? Self.laneCount * Self.perLane : 4 }
        static let laneCount = 3, perLane = 2
    }

    public struct Turn: Equatable, Sendable {
        public var line: String
        public var running: Bool
        public var record: UUID?
        public init(line: String, running: Bool, record: UUID?) { self.line = line; self.running = running; self.record = record }
    }

    public var shape: Shape
    public var turn: UUID

    public init(shape: Shape, turn: UUID) { self.shape = shape; self.turn = turn }

    public static let slotPrefix = "_slot-"
    public static let trailing = 2
    public static func isSlot(_ id: String) -> Bool { id.hasPrefix(slotPrefix) }

    private static let laneWords = ["칸반", "kanban", "보드로"]
    private static let flowWords = ["구조", "아키텍처", "설계도", "흐름도", "다이어그램", "도식", "architecture", "diagram", "structure", "flowchart"]
    private static let planWords = ["계획", "플랜", "로드맵", "일정", "할 일", "할일", "단계별", "plan", "roadmap", "milestone", "todo", "to-do"]

    public static func guess(_ line: String) -> Shape? {
        let text = line.lowercased()
        let words = text.split { !$0.isLetter && $0 != "-" }
        func says(_ list: [String]) -> Bool {
            list.contains { word in word.unicodeScalars.allSatisfy(\.isASCII) ? words.contains { $0.hasPrefix(word) } : text.contains(word) }
        }
        if says(laneWords) { return .lanes }
        if says(flowWords) { return .flow }
        if says(planWords) { return .lanes }
        return nil
    }

    public static func laid(_ turns: [Turn], over diagram: CanvasDiagram?) -> CanvasDiagram? {
        guard let skeleton = live(turns) else { return diagram }
        return skeleton.shown(over: diagram)
    }

    public static func live(_ turns: [Turn]) -> CanvasSkeleton? {
        for turn in turns.reversed() where turn.running {
            guard let record = turn.record, let shape = guess(turn.line) else { continue }
            return CanvasSkeleton(shape: shape, turn: record)
        }
        return nil
    }

    public func shown(over diagram: CanvasDiagram?) -> CanvasDiagram? {
        let base = diagram ?? CanvasDiagram(boxes: [])
        func slot(_ index: Int) -> String { "\(Self.slotPrefix)\(index)" }
        guard let mark = base.marks?.first(where: { $0.turn == turn }) else {
            var next = base
            let room = max(CanvasDiagram.maxBoxes - base.boxes.count, 0)
            let count = min(shape.slots, room)
            guard count > 0 else { return diagram }
            switch shape {
            case .lanes:
                let lanes = (count + Shape.perLane - 1) / Shape.perLane
                next.groups += (1...lanes).map { CanvasDiagram.Group(id: "\(Self.slotPrefix)lane-\($0)", label: "") }
                next.boxes += (1...count).map { CanvasDiagram.Box(id: slot($0), label: "", group: "\(Self.slotPrefix)lane-\(($0 - 1) / Shape.perLane + 1)") }
            case .flow:
                next.boxes += (1...count).map { CanvasDiagram.Box(id: slot($0), label: "") }
                next.edges += (1..<max(count, 1)).map { CanvasDiagram.Edge(from: slot($0), to: slot($0 + 1)) }
            }
            return next
        }
        let filled = (mark.added ?? []).filter { base.box($0) != nil }.count
        let count = min(max(shape.slots - filled, 0), Self.trailing, max(CanvasDiagram.maxBoxes - base.boxes.count, 0))
        guard count > 0 else { return base.isEmpty ? nil : base }
        var next = base
        let group = base.box(mark.box)?.group
        next.boxes += (1...count).map { CanvasDiagram.Box(id: slot($0), label: "", group: group) }
        if shape == .flow, base.box(mark.box) != nil {
            next.edges += (1...count).map { CanvasDiagram.Edge(from: $0 == 1 ? mark.box : slot($0 - 1), to: slot($0)) }
        }
        return next
    }
}
