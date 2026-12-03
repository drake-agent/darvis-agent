import Foundation
import DarvisCore

extension ConversationTools {
    static let diagramName = ConversationToolCatalog.canvasDiagram

    static var diagramDefinition: [String: Any] {
        let text: [String: Any] = ["type": "string"]
        let group: [String: Any] = ["type": "object", "properties": ["id": text, "label": text], "required": ["id", "label"], "additionalProperties": false]
        let box: [String: Any] = ["type": "object", "properties": [
            "id": text, "label": text.merging(["description": "상자 이름, 메모면 메모 글"]) { $1 },
            "group": text.merging(["description": "묶음 id. 없으면 빈 문자열"]) { $1 },
            "kind": text.merging(["description": "종류 낱말 하나(api, page 등). 없으면 빈 문자열"]) { $1 },
            "style": ["type": "string", "enum": ["box", "note", "frame"], "description": "box 상자, note 메모, frame 시안 틀"],
            "frame": text.merging(["description": "frame이 가리킬 캔버스 노드 id(agent-… 또는 page-…). frame이 아니면 빈 문자열"]) { $1 }],
            "required": ["frame", "group", "id", "kind", "label", "style"], "additionalProperties": false]
        let edge: [String: Any] = ["type": "object", "properties": [
            "from": text, "to": text, "label": text.merging(["description": "선 이름. 없으면 빈 문자열"]) { $1 }],
            "required": ["from", "label", "to"], "additionalProperties": false]
        let end: [String: Any] = ["type": "object", "properties": ["from": text, "to": text], "required": ["from", "to"], "additionalProperties": false]
        return ["type": "function", "name": diagramName,
                "description": "캔버스(통화 캔버스와 채팅 캔버스)에 상자와 선으로 된 구조도를 그린다. 그린 것은 이 대화에 저장되고 내 이름이 붙는다. 두 부분 이상을 만드는 코딩 작업을 dispatch_coding으로 맡기기 전에 먼저 그려서 사용자가 계획을 눈으로 확인하게 하고, 상자는 짧게 몇 개만 쓴다. 통화 중이면 각 dispatch_coding의 box에 맡을 상자 id를 넣는다. style은 box(상자), note(짧은 메모, \(CanvasDiagram.noteLimit)자 이하), frame(시안 틀: frame에 캔버스의 agent-… 또는 page-… 노드 id를 넣으면 그 노드 제목을 보여 준다). draw는 내가 그린 것 전체를 새로 그리고(다른 작성자가 그린 것은 그대로 둔다), update는 묶음·상자·선을 더하거나 같은 id로 바꾸고 remove_boxes·remove_edges로 뺀다(상자를 빼면 그 선도 빠진다). 내가 그린 것만 바꾸거나 지울 수 있고, 선은 누구의 상자든 이을 수 있다. id는 영문 소문자·숫자·-로 \(CanvasDiagram.idLimit)자 이하, 이름은 \(CanvasDiagram.labelLimit)자 이하, 상자 \(CanvasDiagram.maxBoxes)개·묶음 \(CanvasDiagram.maxGroups)개·선 \(CanvasDiagram.maxEdges)개까지. 하나라도 틀리면 아무것도 바꾸지 않고 이유를 돌려준다. " + CanvasDiagramExamples.rules,
                "inputSchema": ["type": "object", "properties": [
                    "action": ["type": "string", "enum": ["draw", "update", "examples"],
                               "description": "examples draws nothing: it returns the accepted example diagrams for `example`"],
                    "example": text.merging(["description": "examples only: a shape (\(CanvasDiagramExamples.Shape.allCases.map(\.rawValue).joined(separator: ", "))) or an example id; empty string lists them. Empty for draw and update"]) { $1 },
                    "groups": ["type": "array", "items": group],
                    "boxes": ["type": "array", "items": box],
                    "edges": ["type": "array", "items": edge, "description": "from 상자에서 to 상자로 가는 선"],
                    "remove_boxes": ["type": "array", "items": text, "description": "update에서 뺄 상자 id. draw면 빈 배열"],
                    "remove_edges": ["type": "array", "items": end, "description": "update에서 뺄 선. draw면 빈 배열"]],
                    "required": ["action", "boxes", "edges", "example", "groups", "remove_boxes", "remove_edges"], "additionalProperties": false]]
    }

    static func parseDiagram(_ object: [String: Any]) throws -> ConversationToolCall {
        let invalid = DarvisError.unsupported("\(diagramName) 도구의 인수가 올바르지 않아요. 도구 설명의 형식대로 다시 호출하세요.") // copy:prompt
        guard Set(object.keys).isSubset(of: ["action", "example", "groups", "boxes", "edges", "remove_boxes", "remove_edges"]) else { throw invalid }
        if object["action"] as? String == "examples" {
            guard let example = object["example"] as? String ?? (object["example"] == nil ? "" : nil), example.utf8.count <= 200 else { throw invalid }
            return .diagramExamples(example)
        }
        func string(_ value: Any?, optional: Bool = false) throws -> String? {
            guard let text = value as? String ?? (optional && value == nil ? "" : nil), text.utf8.count <= 1_600 else { throw invalid }
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return optional && trimmed.isEmpty ? nil : text
        }
        func items(_ key: String, limit: Int = 64) throws -> [[String: Any]] {
            guard let value = object[key] else { return [] }
            guard let list = value as? [[String: Any]], list.count <= limit else { throw invalid }
            return list
        }
        func keys(_ item: [String: Any], _ allowed: Set<String>) throws { guard Set(item.keys).isSubset(of: allowed) else { throw invalid } }
        let groups = try items("groups").map { item -> CanvasDiagram.Group in
            try keys(item, ["id", "label"])
            return CanvasDiagram.Group(id: try string(item["id"])!, label: try string(item["label"])!)
        }
        let boxes = try items("boxes").map { item -> CanvasDiagram.Box in
            try keys(item, ["id", "label", "group", "kind", "style", "frame"])
            let style: CanvasDiagram.Box.Style?
            switch try string(item["style"], optional: true) {
            case nil, "box": style = nil
            case let raw?: guard let known = CanvasDiagram.Box.Style(rawValue: raw) else { throw invalid }; style = known
            }
            return CanvasDiagram.Box(id: try string(item["id"])!, label: try string(item["label"])!,
                                     group: try string(item["group"], optional: true), kind: try string(item["kind"], optional: true),
                                     style: style, frame: try string(item["frame"], optional: true))
        }
        let edges = try items("edges").map { item -> CanvasDiagram.Edge in
            try keys(item, ["from", "to", "label"])
            return CanvasDiagram.Edge(from: try string(item["from"])!, to: try string(item["to"])!, label: try string(item["label"], optional: true))
        }
        let removeEdges = try items("remove_edges").map { item -> CanvasDiagram.Edge in
            try keys(item, ["from", "to"])
            return CanvasDiagram.Edge(from: try string(item["from"])!, to: try string(item["to"])!)
        }
        guard let removeBoxes = (object["remove_boxes"] ?? [String]()) as? [String], removeBoxes.count <= 64,
              removeBoxes.allSatisfy({ $0.utf8.count <= 400 }) else { throw invalid }
        switch object["action"] as? String {
        case "draw": return .canvasDiagram(.draw(CanvasDiagram(groups: groups, boxes: boxes, edges: edges)))
        case "update":
            return .canvasDiagram(.update(CanvasDiagramUpdate(groups: groups, boxes: boxes, edges: edges, removeBoxes: removeBoxes, removeEdges: removeEdges)))
        default: throw invalid
        }
    }

    static func performDiagram(_ call: CanvasDiagramCall, board: CanvasDiagramBoard?) async -> String {
        func refused(_ reason: String) -> String { "\(CanvasDiagramBoard.notDrawn): \(reason)" }
        guard let board, let store = board.store else { return refused("이 대화에서는 캔버스에 그릴 수 없어요.") } // copy:prompt
        let unknown = refused("누가 그리는지 확인하지 못했어요. 바뀐 것은 없어요.") // copy:prompt
        guard let turnID = ConversationTurn.id, let turn = await store.get(turnID), turn.kind == .conversation,
              let author = board.author(of: turn), let own = await store.conversationRoot(of: turnID) else { return unknown }
        let boxes: [CanvasDiagram.Box]
        switch call { case .draw(let diagram): boxes = diagram.boxes; case .update(let update): boxes = update.boxes }
        for node in boxes.compactMap(\.frame) where CanvasDiagram.validFrame(node) {
            let there: Bool
            if node.hasPrefix("agent-"), let job = UUID(uuidString: String(node.dropFirst(6))) {
                there = await store.get(job)?.kind.isCodingAgent == true
            } else { there = await board.pageExists(String(node.dropFirst(5))) }
            if !there { return refused("시안 틀이 가리키는 '\(node)' 노드가 캔버스에 없어요.") } // copy:prompt
        }
        let callRoot = board.root, began = board.began ?? .distantFuture, current = board.call
        if let sender = board.sender(of: turn.requestID), sender != current { return refused("통화가 끝났어요. 바뀐 것은 없어요.") } // copy:prompt
        var sent = current != nil && board.sender(of: turn.requestID) == current, link = turn
        for _ in 0..<256 where current != nil && !sent {
            guard let parent = link.parentTaskID else { break }
            guard let next = await store.get(parent) else { return unknown }
            sent = board.sender(of: next.requestID) == current
            link = next
        }
        let joins = sent || (callRoot == own && turn.createdAt >= began)
        let open = joins ? current : nil
        let root: UUID
        if let open {
            let saved = await store.get(own)?.canvasDiagram
            guard let callRoot = board.adopt(root: own, saved: saved, call: open) else { return refused("통화가 끝났어요. 바뀐 것은 없어요.") } // copy:prompt
            root = callRoot
        } else { root = own }
        do {
            let diagram = try await store.changeCanvasDiagram(root: root) { saved in
                try (saved ?? CanvasDiagram(boxes: [])).applying(call, by: author, turn: turnID)
            }
            if let open { board.mirror(diagram, root: root, call: open) }
            return CanvasDiagramBoard.drawn
        } catch {
            return refused((error as? DarvisError)?.localizedDescription ?? "\(error)")
        }
    }
}
