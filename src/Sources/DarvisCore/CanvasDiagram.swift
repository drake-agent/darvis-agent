import Foundation

public struct CanvasDiagram: Codable, Sendable, Equatable {
    public struct Group: Codable, Sendable, Equatable {
        public var id: String
        public var label: String
        public var author: CanvasAuthor?
        public init(id: String, label: String, author: CanvasAuthor? = nil) { self.id = id; self.label = label; self.author = author }
    }
    public struct Box: Codable, Sendable, Equatable {
        public enum Style: String, Codable, Sendable { case note, frame }
        public var id: String
        public var label: String
        public var group: String?
        public var kind: String?
        public var author: CanvasAuthor?
        public var style: Style?
        public var frame: String?
        public init(id: String, label: String, group: String? = nil, kind: String? = nil, author: CanvasAuthor? = nil,
                    style: Style? = nil, frame: String? = nil) {
            self.id = id; self.label = label; self.group = group; self.kind = kind; self.author = author; self.style = style; self.frame = frame
        }
    }
    public struct Edge: Codable, Sendable, Equatable {
        public var from: String
        public var to: String
        public var label: String?
        public var author: CanvasAuthor?
        public init(from: String, to: String, label: String? = nil, author: CanvasAuthor? = nil) {
            self.from = from; self.to = to; self.label = label; self.author = author
        }
    }
    public struct Mark: Codable, Sendable, Equatable {
        public var bot: BotReference?
        public var turn: UUID
        public var box: String
        public var name: String?
        public var added: [String]?
        public init(bot: BotReference?, turn: UUID, box: String, name: String? = nil, added: [String]? = nil) {
            self.bot = bot; self.turn = turn; self.box = box; self.name = name; self.added = added
        }
    }

    public var groups: [Group]
    public var boxes: [Box]
    public var edges: [Edge]
    public var marks: [Mark]?
    public var revision: Int?

    public static let maxBoxes = 24, maxGroups = 8, maxEdges = 40
    public static let labelLimit = 40
    public static let noteLimit = 200
    public static let kindLimit = 16
    public static let idLimit = 24

    public init(groups: [Group] = [], boxes: [Box], edges: [Edge] = []) {
        self.groups = groups; self.boxes = boxes; self.edges = edges
    }

    public func box(_ id: String) -> Box? { boxes.first { $0.id == id } }

    public static func validFrame(_ node: String) -> Bool {
        if node.hasPrefix("agent-") { return UUID(uuidString: String(node.dropFirst(6))).map { "agent-\($0)" == node } ?? false }
        guard node.hasPrefix("page-") else { return false }
        let id = node.utf8.dropFirst(5)
        return (1...64).contains(id.count) && id.allSatisfy { (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    public static func validID(_ id: String) -> Bool {
        (1...idLimit).contains(id.utf8.count) && id.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    public var refusal: String? {
        guard !boxes.isEmpty else { return "상자가 하나도 없어요." } // copy:prompt
        guard boxes.count <= Self.maxBoxes else { return "상자는 \(Self.maxBoxes)개까지예요 (\(boxes.count)개)." } // copy:prompt
        guard groups.count <= Self.maxGroups else { return "묶음은 \(Self.maxGroups)개까지예요 (\(groups.count)개)." } // copy:prompt
        guard edges.count <= Self.maxEdges else { return "선은 \(Self.maxEdges)개까지예요 (\(edges.count)개)." } // copy:prompt
        let ids = groups.map(\.id) + boxes.map(\.id)
        if let bad = ids.first(where: { !Self.validID($0) }) {
            return "id '\(bad.prefix(Self.idLimit))'는 영문 소문자·숫자·-로 1~\(Self.idLimit)자여야 해요." // copy:prompt
        }
        guard Set(ids).count == ids.count else { return "같은 id가 두 번 있어요. 묶음과 상자의 id는 모두 달라야 해요." } // copy:prompt
        func label(_ text: String, required: Bool, limit: Int = CanvasDiagram.labelLimit) -> Bool {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return (!required || !trimmed.isEmpty) && text.count <= limit && text.rangeOfCharacter(from: .controlCharacters) == nil
        }
        guard groups.allSatisfy({ label($0.label, required: true) }), boxes.allSatisfy({ $0.style == .note || label($0.label, required: true) }),
              edges.allSatisfy({ label($0.label ?? "", required: false) }) else {
            return "이름은 비어 있지 않고 \(Self.labelLimit)자 이하여야 해요." // copy:prompt
        }
        guard boxes.allSatisfy({ $0.style != .note || label($0.label, required: true, limit: Self.noteLimit) }) else {
            return "메모는 비어 있지 않고 \(Self.noteLimit)자 이하여야 해요." // copy:prompt
        }
        if let box = boxes.first(where: { ($0.style == .frame) != ($0.frame != nil) || $0.frame.map { !Self.validFrame($0) } ?? false }) {
            return "시안 틀 '\(box.id)'은 agent-… 또는 page-… 노드를 하나 가리켜야 해요." // copy:prompt
        }
        guard boxes.allSatisfy({ label($0.kind ?? "", required: false, limit: Self.kindLimit) }) else {
            return "종류 낱말은 \(Self.kindLimit)자 이하여야 해요." // copy:prompt
        }
        let groupIDs = Set(groups.map(\.id)), boxIDs = Set(boxes.map(\.id))
        if let box = boxes.first(where: { $0.group.map { !groupIDs.contains($0) } ?? false }) {
            return "상자 '\(box.id)'의 묶음 '\(box.group ?? "")'이 없어요." // copy:prompt
        }
        if let edge = edges.first(where: { !boxIDs.contains($0.from) || !boxIDs.contains($0.to) }) {
            return "선 \(edge.from)→\(edge.to)이 없는 상자를 가리켜요." // copy:prompt
        }
        if let edge = edges.first(where: { $0.from == $0.to }) { return "선 \(edge.from)→\(edge.to)이 자기 자신을 가리켜요." } // copy:prompt
        let pairs = edges.map { "\($0.from)>\($0.to)" }
        guard Set(pairs).count == pairs.count else { return "같은 두 상자 사이에 선이 두 번 있어요." } // copy:prompt
        return nil
    }

    public func applying(_ update: CanvasDiagramUpdate) throws -> CanvasDiagram {
        let next = applied(update)
        if let reason = next.refusal { throw DarvisError.unsupported(reason) }
        return next
    }

    func applied(_ update: CanvasDiagramUpdate) -> CanvasDiagram {
        var next = self
        let removed = Set(update.removeBoxes)
        next.boxes.removeAll { removed.contains($0.id) }
        next.edges.removeAll { edge in
            removed.contains(edge.from) || removed.contains(edge.to)
                || update.removeEdges.contains { $0.from == edge.from && $0.to == edge.to }
        }
        for group in update.groups {
            if let index = next.groups.firstIndex(where: { $0.id == group.id }) { next.groups[index] = group } else { next.groups.append(group) }
        }
        for box in update.boxes {
            if let index = next.boxes.firstIndex(where: { $0.id == box.id }) { next.boxes[index] = box } else { next.boxes.append(box) }
        }
        for edge in update.edges {
            if let index = next.edges.firstIndex(where: { $0.from == edge.from && $0.to == edge.to }) { next.edges[index] = edge } else { next.edges.append(edge) }
        }
        return next
    }

    public var isEmpty: Bool { boxes.isEmpty && groups.isEmpty && edges.isEmpty }
}

public enum CanvasDiagramCall: Sendable, Equatable {
    case draw(CanvasDiagram)
    case update(CanvasDiagramUpdate)
}

public struct CanvasAuthor: Codable, Sendable, Equatable {
    public var bot: BotReference?
    public var name: String
    public init(bot: BotReference?, name: String) { self.bot = bot; self.name = name }
    public static let darvis = CanvasAuthor(bot: nil, name: "Darvis")
    public static let deletedBot = "봇" // copy:prompt
}

public struct CanvasDiagramUpdate: Sendable, Equatable {
    public var groups: [CanvasDiagram.Group]
    public var boxes: [CanvasDiagram.Box]
    public var edges: [CanvasDiagram.Edge]
    public var removeBoxes: [String]
    public var removeEdges: [CanvasDiagram.Edge]
    public init(groups: [CanvasDiagram.Group] = [], boxes: [CanvasDiagram.Box] = [], edges: [CanvasDiagram.Edge] = [],
                removeBoxes: [String] = [], removeEdges: [CanvasDiagram.Edge] = []) {
        self.groups = groups; self.boxes = boxes; self.edges = edges; self.removeBoxes = removeBoxes; self.removeEdges = removeEdges
    }
}

public struct CanvasBoxPin: Codable, Sendable, Equatable {
    public var id: String
    public var label: String?
    public var call: UUID?
    public init(id: String, label: String? = nil, call: UUID? = nil) { self.id = id; self.label = label; self.call = call }
}
