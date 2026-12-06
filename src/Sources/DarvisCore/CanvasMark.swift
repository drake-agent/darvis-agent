import Foundation
import CoreGraphics

public enum CanvasNodeKind: String, Sendable, Equatable, CaseIterable {
    case turn, work, agent, page
    case app, box
    case card

    public init?(nodeID: String) {
        if nodeID == "work" { self = .work; return }
        guard let dash = nodeID.firstIndex(of: "-"), let kind = CanvasNodeKind(rawValue: String(nodeID[..<dash])), kind != .work else { return nil }
        self = kind
    }
}

public struct CanvasNodeFrame: Sendable, Equatable {
    public var id: String
    public var kind: CanvasNodeKind
    public var name: String
    public var frame: CGRect

    public init(id: String, kind: CanvasNodeKind, name: String, frame: CGRect) {
        self.id = id; self.kind = kind; self.name = name; self.frame = frame
    }
}

public struct CanvasMark: Sendable, Equatable, Identifiable {
    public let id: UUID
    public var kind: CanvasNodeKind
    public var nodeID: String
    public var name: String
    public var jobID: String?
    public var box: CGRect?
    public var note: String?

    public init(id: UUID = UUID(), kind: CanvasNodeKind, nodeID: String, name: String, jobID: String? = nil, box: CGRect? = nil,
                note: String? = nil) {
        self.id = id; self.kind = kind; self.nodeID = nodeID; self.name = name; self.jobID = jobID; self.box = box; self.note = note
    }

    public static let minimumOverlap: CGFloat = 0.3
    public static let fadeSeconds: TimeInterval = 10
    public static let goneLine = "표시한 대상이 없어졌어요 · 다시 말해 주세요"

    public static func target(_ box: CGRect, nodes: [CanvasNodeFrame]) -> CanvasNodeFrame? {
        let boxArea = area(box)
        guard boxArea > 0 else {
            let mid = CGPoint(x: box.midX, y: box.midY)
            return nodes.filter { $0.frame.contains(mid) }.min { area($0.frame) < area($1.frame) }
        }
        var best: (node: CanvasNodeFrame, overlap: CGFloat)?
        for node in nodes {
            let overlap = area(node.frame.intersection(box))
            guard overlap > 0 else { continue }
            if let current = best {
                let tie = abs(overlap - current.overlap) <= max(overlap, current.overlap) * 1e-6
                if tie ? area(node.frame) < area(current.node.frame) : overlap > current.overlap { best = (node, overlap) }
            } else {
                best = (node, overlap)
            }
        }
        guard let best, best.overlap / boxArea >= minimumOverlap else { return nil }
        return best.node
    }

    public static func targets(points: [CGPoint], nodes: [CanvasNodeFrame]) -> [CanvasNodeFrame] {
        guard let box = Self.box(points), !nodes.isEmpty else { return [] }
        var seen: Set<String> = []
        var ordered: [CanvasNodeFrame] = []

        func hit(at point: CGPoint) {
            guard let node = nodes.filter({ $0.frame.contains(point) }).min(by: { area($0.frame) < area($1.frame) }) else { return }
            if seen.insert(node.id).inserted { ordered.append(node) }
        }

        if let first = points.first { hit(at: first) }
        for index in 1..<points.count {
            let a = points[index - 1], b = points[index]
            let dist = hypot(b.x - a.x, b.y - a.y)
            let steps = max(1, Int((dist / 8).rounded(.up)))
            for s in 1...steps {
                let t = CGFloat(s) / CGFloat(steps)
                hit(at: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }

        let diag = hypot(box.width, box.height)
        if points.count >= 4, diag > 0, let first = points.first, let last = points.last,
           hypot(last.x - first.x, last.y - first.y) <= diag * 0.35 {
            let enclosed = nodes.filter { node in
                let center = CGPoint(x: node.frame.midX, y: node.frame.midY)
                if box.contains(center) { return true }
                let nodeArea = area(node.frame)
                return nodeArea > 0 && area(node.frame.intersection(box)) / nodeArea >= 0.5
            }.sorted { lhs, rhs in
                if abs(lhs.frame.minY - rhs.frame.minY) > 12 { return lhs.frame.minY < rhs.frame.minY }
                return lhs.frame.minX < rhs.frame.minX
            }
            for node in enclosed where seen.insert(node.id).inserted {
                ordered.append(node)
            }
        }

        if ordered.count >= 2 { return ordered }
        return target(box, nodes: nodes).map { [$0] } ?? []
    }

    public static func box(_ points: [CGPoint]) -> CGRect? {
        guard let first = points.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x); maxX = max(maxX, point.x); minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public var line: String {
        let flat = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return "캔버스 표시: \(kind.rawValue) \(flat.isEmpty ? nodeID : flat)" + (note.map { " · \($0)" } ?? "") // copy:prompt
    }

    public static func text(_ words: String, marks: [CanvasMark]) -> String {
        guard !marks.isEmpty else { return words }
        return words + "\n\n" + marks.map(\.line).joined(separator: "\n")
    }

    public static func say(job: String) -> String { "\(job)번에 전할게요" } // copy:prompt

    private static func area(_ rect: CGRect) -> CGFloat {
        guard !rect.isNull, !rect.isEmpty else { return 0 }
        return rect.width * rect.height
    }
}

public struct CanvasMarkQueue: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var mark: CanvasMark
        public var at: Date
    }

    public private(set) var entries: [Entry] = []
    public var waiting: [CanvasMark] { entries.map(\.mark) }

    public init() {}

    public mutating func add(_ mark: CanvasMark, at: Date) { entries.append(Entry(mark: mark, at: at)) }

    public mutating func take(upTo end: Date) -> [CanvasMark] {
        let limit = end.addingTimeInterval(-VoiceActivityDetector.Config.callEndSilence + RedlineCall.grace)
        let taken = entries.filter { $0.at <= limit }
        entries.removeAll { $0.at <= limit }
        return taken.map(\.mark)
    }

    public mutating func clear() { entries = [] }

    public mutating func setAside(except nodeID: String) -> [Entry] {
        let aside = entries.filter { $0.mark.nodeID != nodeID }
        entries.removeAll { $0.mark.nodeID != nodeID }
        return aside
    }

    public mutating func putBack(_ aside: [Entry]) {
        entries = (entries + aside).sorted { $0.at < $1.at }
    }
}
