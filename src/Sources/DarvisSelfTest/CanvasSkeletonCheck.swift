import Foundation
import DarvisCore
import DarvisUI

@MainActor
func canvasSkeletonCheck() async throws {
    for line in ["다음 주 TestFlight 출시 계획 짜줘", "칸반으로 정리해줘", "이번 달 로드맵", "make a plan for the launch", "할 일 나눠줘"] {
        try require(CanvasSkeleton.guess(line) == .lanes, "a plan line lays bands: \(line)")
    }
    for line in ["로그인 구조 그려줘", "결제 아키텍처 보여줘", "Draw the architecture", "데이터 흐름도 그려 줘", "구조도로 계획 보여줘"] {
        try require(CanvasSkeleton.guess(line) == .flow, "a structure line lays boxes and lines: \(line)")
    }
    for line in ["오늘 날씨 어때", "로그인 버그 고쳐줘", "", "Codex한테 맡겨"] {
        try require(CanvasSkeleton.guess(line) == nil, "an ordinary line lays nothing: \(line)")
    }
    try require(CanvasSkeleton.guess("칸반 구조로 보여줘") == .lanes, "a kanban word wins over a structure word")

    let old = UUID(), plan = UUID(), chat = UUID()
    let turns = [CanvasSkeleton.Turn(line: "구조 그려줘", running: true, record: old),
                 CanvasSkeleton.Turn(line: "출시 계획 짜줘", running: true, record: plan),
                 CanvasSkeleton.Turn(line: "고마워", running: true, record: chat)]
    try require(CanvasSkeleton.live(turns) == CanvasSkeleton(shape: .lanes, turn: plan), "the newest running turn that asks holds the slots")
    var ended = turns
    ended[0].running = false; ended[1].running = false
    try require(CanvasSkeleton.live(ended) == nil, "a done, failed or stopped turn leaves no slots")
    try require(CanvasSkeleton.guess("explain the login") == nil, "an English word counts only at a word's start (explain is not plan)")
    try require(CanvasSkeleton.live([.init(line: "계획 짜줘", running: true, record: nil)]) == nil, "a turn with no record lays nothing")
    try require(CanvasSkeleton.live([]) == nil, "no turns, no slots")

    let lanes = CanvasSkeleton(shape: .lanes, turn: plan)
    guard let empty = lanes.shown(over: nil) else { throw CheckError.failed("a plan turn shows slots before anything is drawn") }
    try require(empty.boxes.count == CanvasSkeleton.Shape.lanes.slots && empty.boxes.allSatisfy { CanvasSkeleton.isSlot($0.id) },
                "a plan lays \(CanvasSkeleton.Shape.lanes.slots) empty slots (\(empty.boxes.count))")
    try require(empty.groups.count == 3 && empty.groups.allSatisfy { CanvasSkeleton.isSlot($0.id) }, "in three empty bands")
    try require(empty.edges.isEmpty, "a plan's slots have no lines")
    let flow = CanvasSkeleton(shape: .flow, turn: plan)
    guard let row = flow.shown(over: nil) else { throw CheckError.failed("a structure turn shows slots") }
    try require(row.boxes.count == 4 && row.edges.count == 3 && row.groups.isEmpty, "a structure lays four boxes joined by three lines")
    let layout = CallCanvasDiagramLayout.layout(row)
    let xs = row.boxes.compactMap { layout.boxes[$0.id]?.minX }
    try require(xs == xs.sorted() && Set(xs).count == 4, "the structure's slots read left to right")
    try require(!row.boxes.contains { CanvasDiagram.validID($0.id) } && !empty.groups.contains { CanvasDiagram.validID($0.id) },
                "a slot id is never one a model could draw (no clash, never valid to save)")
    try require(row.refusal != nil, "a diagram with slots never passes as a savable diagram")

    let by = CanvasAuthor.darvis
    let earlier = try CanvasDiagram(boxes: []).applying(.draw(CanvasDiagram(boxes: [.init(id: "old", label: "지난 상자")])), by: by, turn: old)
    guard let before = lanes.shown(over: earlier) else { throw CheckError.failed("slots stand beside an older drawing") }
    try require(before.box("old") != nil && before.boxes.count == 1 + CanvasSkeleton.Shape.lanes.slots,
                "before the turn draws, every slot stands after the older drawing")
    let firstDraw = CanvasDiagram(groups: [.init(id: "todo", label: "할 일")],
                                  boxes: [.init(id: "build", label: "빌드 번호 올리기", group: "todo"), .init(id: "notes", label: "릴리스 노트", group: "todo")])
    let drawn = try earlier.applying(.draw(firstDraw), by: by, turn: plan)
    guard let filling = lanes.shown(over: drawn) else { throw CheckError.failed("slots left after the first boxes") }
    let slots = filling.boxes.filter { CanvasSkeleton.isSlot($0.id) }
    try require(slots.count == min(CanvasSkeleton.Shape.lanes.slots - 2, CanvasSkeleton.trailing),
                "two drawn boxes take two slots; at most \(CanvasSkeleton.trailing) stay beside them (\(slots.count) left)")
    try require(slots.allSatisfy { $0.group == "todo" }, "the slots left join the group of the newest drawn box")
    try require(!filling.groups.contains { CanvasSkeleton.isSlot($0.id) }, "the empty bands go once real groups arrive")
    try require(filling.boxes.filter { !CanvasSkeleton.isSlot($0.id) } == drawn.boxes, "the drawn boxes are shown as drawn")
    let more = try drawn.applying(.update(CanvasDiagramUpdate(boxes: [.init(id: "ship", label: "올리기", group: "todo"),
                                                                       .init(id: "check", label: "확인", group: "todo")])), by: by, turn: plan)
    let fewer = lanes.shown(over: more)?.boxes.filter { CanvasSkeleton.isSlot($0.id) }.count
    try require(fewer == CanvasSkeleton.Shape.lanes.slots - 4, "each new box takes one more slot (\(fewer ?? -1) left)")
    let fifth = try more.applying(.update(CanvasDiagramUpdate(boxes: [.init(id: "tag", label: "태그", group: "todo")])), by: by, turn: plan)
    try require(lanes.shown(over: fifth)?.boxes.filter { CanvasSkeleton.isSlot($0.id) }.count == 1, "the fifth box leaves one slot")
    let full = try more.applying(.update(CanvasDiagramUpdate(boxes: [.init(id: "a", label: "가"), .init(id: "b", label: "나"), .init(id: "c", label: "다")])),
                                 by: by, turn: plan)
    try require(lanes.shown(over: full) == full, "once every slot is taken the diagram shows as drawn")

    let structure = try CanvasDiagram(boxes: []).applying(.draw(CanvasDiagram(boxes: [.init(id: "app", label: "앱")])), by: by, turn: plan)
    guard let joined = flow.shown(over: structure) else { throw CheckError.failed("a structure keeps its slots after one box") }
    try require(joined.boxes.count == 1 + CanvasSkeleton.trailing && joined.edges.first == CanvasDiagram.Edge(from: "app", to: "\(CanvasSkeleton.slotPrefix)1"),
                "a structure's slots continue the line from the newest drawn box")

    let bot = BotReference(namespace: UUID(), botID: UUID())
    let architect = CanvasAuthor(bot: bot, name: "설계자")
    let botDrawn = try earlier.applying(.draw(CanvasDiagram(boxes: (1...5).map { .init(id: "auth\($0)", label: "인증 \($0)") })), by: architect, turn: plan)
    let botSlots = lanes.shown(over: botDrawn)?.boxes.filter { CanvasSkeleton.isSlot($0.id) }.count
    try require(botSlots == 1, "Darvis's older box takes no slot of the bot's five-box turn (\(botSlots ?? -1) left)")

    try require(CanvasSkeleton.laid(turns, over: drawn)?.boxes.contains { CanvasSkeleton.isSlot($0.id) } == true, "while the turn runs, slots show")
    try require(CanvasSkeleton.laid(ended, over: drawn) == drawn, "an ended turn shows the drawing alone, no slot")
    try require(CanvasSkeleton.laid(ended, over: nil) == nil, "a failed turn that drew nothing leaves no ghost")

    let fiveBoxes = try CanvasDiagram(boxes: []).applying(.draw(CanvasDiagram(boxes: (1...5).map { .init(id: "p\($0)", label: "단계 \($0)") })),
                                                          by: by, turn: old)
    let oneMore = try fiveBoxes.applying(.update(CanvasDiagramUpdate(boxes: [.init(id: "deploy", label: "배포 준비")])), by: by, turn: plan)
    let afterOne = lanes.shown(over: oneMore)?.boxes.filter { CanvasSkeleton.isSlot($0.id) }.count
    try require(afterOne == min(CanvasSkeleton.Shape.lanes.slots - 1, CanvasSkeleton.trailing), "one added box takes one slot (\(afterOne ?? -1) left)")
    let redrawn = try fiveBoxes.applying(.draw(CanvasDiagram(boxes: (1...5).map { .init(id: "p\($0)", label: "단계 \($0)") }
                                                              + [.init(id: "deploy", label: "배포 준비")])), by: by, turn: plan)
    try require(redrawn.marks?.first?.added == ["deploy"], "a whole redraw counts only the new box as added (\(redrawn.marks?.first?.added ?? []))")
    let again = try oneMore.applying(.update(CanvasDiagramUpdate(boxes: [.init(id: "qa", label: "확인")])), by: by, turn: plan)
    try require(again.marks?.first?.added == ["deploy", "qa"], "a second change in the same turn adds to the turn's boxes")
    let decoded = try JSONDecoder().decode(CanvasDiagram.self, from: Data(#"{"groups":[],"boxes":[{"id":"a","label":"가"}],"edges":[],"marks":[{"turn":"\#(UUID().uuidString)","box":"a"}]}"#.utf8))
    try require(decoded.marks?.first?.added == nil, "a mark saved before `added` still reads")

    let crowded = try CanvasDiagram(boxes: []).applying(.draw(CanvasDiagram(boxes: (1...CanvasDiagram.maxBoxes).map { .init(id: "b\($0)", label: "상자 \($0)") })),
                                                        by: by, turn: old)
    try require(lanes.shown(over: crowded) == crowded, "a board at the box cap gets no slots")
    print("canvas skeleton: guess, live turn, slot fill and end checked")
}
