import Foundation

extension CanvasDiagram {
    public func applying(_ call: CanvasDiagramCall, by author: CanvasAuthor, turn: UUID) throws -> CanvasDiagram {
        func mine(_ other: CanvasAuthor?) -> Bool { other?.bot == author.bot }
        func refuse(_ other: CanvasAuthor?) -> DarvisError {
            .unsupported("\(other?.name ?? CanvasAuthor.darvis.name)이(가) 그린 것은 바꾸거나 지울 수 없어요. 자기가 그린 것만 바꿀 수 있어요.") // copy:prompt
        }
        let signed = Self.signed(call, by: author)
        var next = self
        var touched: [String] = []
        switch signed {
        case .draw(let drawn):
            let kept = Set(drawn.boxes.map(\.id)), keptGroups = Set(drawn.groups.map(\.id))
            for box in boxes where mine(box.author) && !kept.contains(box.id) {
                if let edge = edges.first(where: { !mine($0.author) && ($0.from == box.id || $0.to == box.id) }) { throw refuse(edge.author) }
            }
            for group in groups where mine(group.author) && !keptGroups.contains(group.id) {
                if let box = boxes.first(where: { !mine($0.author) && $0.group == group.id }) { throw refuse(box.author) }
            }
            let others = Set(groups.filter { !mine($0.author) }.map(\.id) + boxes.filter { !mine($0.author) }.map(\.id))
            if let clash = (drawn.groups.map(\.id) + drawn.boxes.map(\.id)).first(where: others.contains) {
                throw refuse(boxes.first(where: { $0.id == clash })?.author ?? groups.first(where: { $0.id == clash })?.author)
            }
            if let edge = drawn.edges.first(where: { new in edges.contains { !mine($0.author) && $0.from == new.from && $0.to == new.to } }) {
                throw refuse(edges.first { $0.from == edge.from && $0.to == edge.to }?.author)
            }
            next.groups = groups.filter { !mine($0.author) } + drawn.groups
            next.boxes = boxes.filter { !mine($0.author) } + drawn.boxes
            next.edges = edges.filter { !mine($0.author) } + drawn.edges
            touched = drawn.boxes.map(\.id)
        case .update(let update):
            for group in update.groups {
                if let old = groups.first(where: { $0.id == group.id }), !mine(old.author) { throw refuse(old.author) }
            }
            for box in update.boxes {
                if let old = boxes.first(where: { $0.id == box.id }), !mine(old.author) { throw refuse(old.author) }
            }
            for edge in update.edges + update.removeEdges {
                if let old = edges.first(where: { $0.from == edge.from && $0.to == edge.to }), !mine(old.author) { throw refuse(old.author) }
            }
            for id in update.removeBoxes {
                if let old = boxes.first(where: { $0.id == id }), !mine(old.author) { throw refuse(old.author) }
                if let edge = edges.first(where: { !mine($0.author) && ($0.from == id || $0.to == id) }) { throw refuse(edge.author) }
            }
            next = applied(update)
            touched = update.boxes.map(\.id) + update.edges.map(\.to)
        }
        if !next.isEmpty, let reason = next.refusal { throw DarvisError.unsupported(reason) }
        let own = next.boxes.filter { mine($0.author) }.map(\.id)
        let lines = next.edges.filter { mine($0.author) }.map(\.to)
        let previous = (marks ?? []).first { $0.bot == author.bot }?.box
        let box = touched.last(where: own.contains) ?? previous.flatMap { own.contains($0) ? $0 : nil } ?? own.last
            ?? touched.last(where: lines.contains) ?? lines.last
        let earlier = (self.marks ?? []).first { $0.bot == author.bot && $0.turn == turn }?.added ?? []
        let fresh = next.boxes.filter { mine($0.author) && self.box($0.id) == nil && !earlier.contains($0.id) }.map(\.id)
        let added = (earlier + fresh).filter { next.box($0) != nil }
        var marks = (marks ?? []).filter { $0.bot != author.bot && next.box($0.box) != nil }
        if let box { marks.append(Mark(bot: author.bot, turn: turn, box: box, name: author.name, added: added.isEmpty ? nil : added)) }
        next.marks = marks.isEmpty ? nil : marks
        next.revision = (revision ?? 0) + 1
        return next
    }

    static func signed(_ call: CanvasDiagramCall, by author: CanvasAuthor) -> CanvasDiagramCall {
        func clean(_ text: String) -> String { SecretText.scrub(text) }
        func group(_ item: Group) -> Group { Group(id: item.id, label: clean(item.label), author: author) }
        func box(_ item: Box) -> Box {
            Box(id: item.id, label: clean(item.label), group: item.group, kind: item.kind.map(clean), author: author, style: item.style, frame: item.frame)
        }
        func edge(_ item: Edge) -> Edge { Edge(from: item.from, to: item.to, label: item.label.map(clean), author: author) }
        switch call {
        case .draw(let diagram):
            return .draw(CanvasDiagram(groups: diagram.groups.map(group), boxes: diagram.boxes.map(box), edges: diagram.edges.map(edge)))
        case .update(let update):
            return .update(CanvasDiagramUpdate(groups: update.groups.map(group), boxes: update.boxes.map(box), edges: update.edges.map(edge),
                                               removeBoxes: update.removeBoxes, removeEdges: update.removeEdges))
        }
    }

    public func liveTags(_ tasks: [TaskRecord]) -> [String: CanvasAuthor] {
        let running = Set(tasks.filter { !$0.status.isTerminal }.map(\.id))
        var tags: [String: CanvasAuthor] = [:]
        for mark in marks ?? [] where running.contains(mark.turn) {
            guard let box = box(mark.box) else { continue }
            if box.author?.bot == mark.bot { tags[box.id] = box.author ?? .darvis }
            else if let name = mark.name { tags[box.id] = CanvasAuthor(bot: mark.bot, name: name) }
        }
        return tags
    }
}

extension CanvasAuthor {
    public func displayName(in catalog: BotCatalog?) -> String {
        guard let bot, let catalog else { return name }
        return catalog.profile(id: bot.botID) == nil ? Self.deletedBot : name
    }
}
