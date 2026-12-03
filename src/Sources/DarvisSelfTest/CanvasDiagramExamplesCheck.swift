import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func canvasDiagramExamplesCheck() async throws {
    let all = CanvasDiagramExamples.all
    try require((8...12).contains(all.count), "8-12 examples (\(all.count))")
    try require(Set(all.map(\.id)).count == all.count && all.allSatisfy { CanvasDiagram.validID($0.id) }, "example ids are unique and id-shaped")
    for shape in CanvasDiagramExamples.Shape.allCases {
        try require(!CanvasDiagramExamples.examples(shape).isEmpty, "shape \(shape.rawValue) has an example")
    }
    for example in all {
        let diagram = example.diagram, name = example.id
        try require(diagram.refusal == nil, "\(name) is a valid board diagram (\(diagram.refusal ?? ""))")
        try require((3...8).contains(diagram.boxes.count), "\(name) has 3-8 boxes (\(diagram.boxes.count))")
        try require(diagram.edges.allSatisfy { !($0.label ?? "").isEmpty }, "\(name) labels every line with what travels")
        try require(diagram.boxes.allSatisfy { $0.style != .frame }, "\(name) needs no canvas node (no frames)")
        try require(example.sentence.hasPrefix("Alex sees ") && example.sentence.contains(", which explains "),
                    "\(name) starts from the one sentence")
        try require([example.shows, example.fits, example.notFor, example.borrow, example.avoid].allSatisfy { !$0.isEmpty },
                    "\(name) has shows, fits, not for, borrow and avoid")
        let coded = try JSONDecoder().decode(CanvasDiagram.self, from: try JSONEncoder().encode(diagram))
        try require(coded == diagram, "\(name) round-trips as stored data")
        let text = CanvasDiagramExamples.lookup(name)
        guard let start = text.range(of: "Diagram (draw arguments): ")?.upperBound,
              let object = try JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any] else {
            throw CheckError.failed("\(name): the lookup prints its diagram as JSON")
        }
        guard case .canvasDiagram(.draw(let parsed)) = try ConversationTools.parse("canvas_diagram", arguments: object) else {
            throw CheckError.failed("\(name): the printed arguments parse as a draw")
        }
        try require(parsed == diagram, "\(name): the printed arguments draw the same diagram")
        let layout = CallCanvasDiagramLayout.layout(diagram)
        let rects = Array(layout.boxes.values)
        try require(rects.count == diagram.boxes.count && rects.indices.allSatisfy { a in
            rects.indices.allSatisfy { b in a == b || !rects[a].intersects(rects[b]) } }, "\(name) lays out with no overlap")
        for edge in diagram.edges {
            guard let from = layout.boxes[edge.from], let to = layout.boxes[edge.to] else { continue }
            let corners = CallCanvasDiagramLayout.route(from, to)
            let crossed = diagram.boxes.first { box in
                guard box.id != edge.from, box.id != edge.to, let rect = layout.boxes[box.id]?.insetBy(dx: 4, dy: 4) else { return false }
                return zip(corners, corners.dropFirst()).contains { a, b in
                    (1..<40).contains { step in
                        let t = CGFloat(step) / 40
                        return rect.contains(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                    }
                }
            }
            try require(crossed == nil, "\(name): the line \(edge.from)→\(edge.to) crosses no other box (\(crossed?.id ?? "none"))")
        }
    }
    let loop = CallCanvasDiagramLayout.layout(CanvasDiagramExamples.all.first { $0.id == "retry-loop" }!.diagram)
    try require(loop.boxes["start"]!.minX < loop.boxes["run"]!.minX && loop.boxes["run"]!.minX < loop.boxes["check"]!.minX
                && loop.boxes["check"]!.minX < loop.boxes["wait"]!.minX, "the retry loop runs left to right with one line back")

    let tools = ConversationTools(diagrams: CanvasDiagramBoard())
    guard let definition = tools.mcpDefinitions.first(where: { $0["name"] as? String == "canvas_diagram" }),
          let description = definition["description"] as? String,
          let schema = definition["inputSchema"] as? [String: Any], let required = schema["required"] as? [String],
          let properties = schema["properties"] as? [String: Any], let action = properties["action"] as? [String: Any] else {
        throw CheckError.failed("canvas_diagram is offered with a diagram board")
    }
    try require(description.contains(CanvasDiagramExamples.rules) && description.contains("which explains")
                && description.contains("row of every component"), "the description carries the drawing rules")
    try require((action["enum"] as? [String])?.contains("examples") == true && required.contains("example")
                && Set(required) == Set(properties.keys), "the schema offers examples and requires every key")
    try require(all.allSatisfy { Set(CanvasDiagramExamples.wire($0.diagram).keys) == Set(required) }, "the printed draw arguments carry every required key")
    func ask(_ example: String, extra: [String: Any] = [:]) async throws -> String {
        let call = try ConversationTools.parse("canvas_diagram", arguments: ["action": "examples", "example": example].merging(extra) { $1 })
        guard case .diagramExamples = call else { throw CheckError.failed("examples parses as a lookup") }
        return try await tools.performConfirmed(call, confirm: nil)
    }
    let list = try await ask("")
    try require(all.allSatisfy { list.contains("- \($0.id) (") } && CanvasDiagramExamples.Shape.allCases.allSatisfy { list.contains("- \($0.rawValue): ") },
                "an empty lookup lists every shape and example")
    let loops = try await ask("loop", extra: ["boxes": [[String: String]](), "edges": [[String: String]](), "groups": [[String: String]](),
                                              "remove_boxes": [String](), "remove_edges": [[String: String]]()])
    try require(loops.contains("Example retry-loop") && loops.contains("Avoid: ") && !loops.contains("Example pr-path"),
                "a shape returns its examples only, with the full schema's empty fields ignored")
    let one = try await ask("Cache-Miss")
    try require(one.hasPrefix("Example cache-miss") && one.contains("\"action\":\"draw\""), "an example id returns that entry")
    let unknown = try await ask("pie-chart")
    try require(unknown.hasPrefix("No shape or example is called 'pie-chart'") && unknown.contains("Shapes"), "an unknown name gets the list")
    try require(CanvasDiagramBoard.shared.diagram == nil, "a lookup draws nothing")
    let noCard = await tools.approval(for: .diagramExamples("loop"))
    try require(noCard == nil, "a lookup asks no card")
    guard case .canvasDiagram(.draw) = try ConversationTools.parse("canvas_diagram", arguments: CanvasDiagramExamples.wire(all[0].diagram)
        .merging(["example": ""]) { $1 }) else { throw CheckError.failed("a draw with example \"\" still parses as a draw") }
    print("PASS: canvas diagram examples: \(all.count) examples over \(CanvasDiagramExamples.Shape.allCases.count) shapes decode, draw, lay out and look up")
}
