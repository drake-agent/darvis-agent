import Foundation
import CoreGraphics
import DarvisCore
import DarvisUI

@MainActor
func canvasTextMarkCheck() throws {
    #if os(macOS)
    let units = [
        CanvasTextUnit(id: "n#0", text: "PixelRatio도 손으로 옮긴다.", frame: CGRect(x: 16, y: 40, width: 420, height: 20)),
        CanvasTextUnit(id: "n#1", text: "원칙 1. 쓰지 않으면 조용히, 쓰면 정직하게.", frame: CGRect(x: 16, y: 64, width: 420, height: 20)),
        CanvasTextUnit(id: "n#2", text: "원칙 2. 가장 낮은 층에서 막는다.", frame: CGRect(x: 16, y: 88, width: 420, height: 20)),
    ]

    let strike = [CGPoint(x: 20, y: 51), CGPoint(x: 200, y: 49), CGPoint(x: 380, y: 50)]
    try require(CanvasTextGesture.classify(strike) == .strike, "a flat line is a strike")
    try require(CanvasTextMark.lines(.strike, box: CanvasMark.box(strike)!, units: units).map(\.id) == ["n#0"], "a strike takes the line it crosses")

    let diagonal = [CGPoint(x: 20, y: 40), CGPoint(x: 200, y: 62), CGPoint(x: 400, y: 84)]
    try require(CanvasTextGesture.classify(diagonal) == .strike, "a diagonal (half an X) is a strike")
    try require(CanvasTextMark.lines(.strike, box: CanvasMark.box(diagonal)!, units: units).map(\.id) == ["n#0", "n#1"],
                "a diagonal takes the lines it covers by half their height")

    let bracket = [CGPoint(x: 10, y: 62), CGPoint(x: 4, y: 64), CGPoint(x: 4, y: 84), CGPoint(x: 10, y: 86)]
    try require(CanvasTextGesture.classify(bracket) == .bracket, "a tall narrow stroke is a bracket")
    try require(CanvasTextMark.lines(.bracket, box: CanvasMark.box(bracket)!, units: units).map(\.id) == ["n#1"],
                "a bracket takes the lines whose middle is inside its height, outside their frame too")

    let loop = (0...24).map { step -> CGPoint in
        let angle = Double(step) / 24 * 2 * .pi
        return CGPoint(x: 120 + 50 * cos(angle), y: 98 + 14 * sin(angle))
    }
    try require(CanvasTextGesture.classify(loop) == .loop, "a closed stroke is a loop")
    try require(CanvasTextMark.lines(.loop, box: CanvasMark.box(loop)!, units: units).map(\.id) == ["n#2"], "a loop takes the line it rings")

    try require(CanvasTextGesture.classify([CGPoint(x: 5, y: 5)]) == nil, "a dot means nothing")
    try require(CanvasTextGesture.classify([CGPoint(x: 5, y: 5), CGPoint(x: 12, y: 8)]) == nil, "a stroke under 12 pt means nothing")
    let gap = [CGPoint(x: 20, y: 62), CGPoint(x: 300, y: 62)]
    try require(CanvasTextMark.lines(.strike, box: CanvasMark.box(gap)!, units: units).isEmpty, "a strike between two lines marks none")

    let note = CanvasTextMark.note(.strike, lines: [units[0], units[1]])
    try require(note == "빼기 · “PixelRatio도 손으로 옮긴다.” · “원칙 1. 쓰지 않으면 조용히, 쓰면 정직하게.”", "the note quotes every marked line: \(note)")
    let many = (0..<14).map { CanvasTextUnit(id: "m\($0)", text: "줄 \($0)", frame: .zero) }
    try require(CanvasTextMark.note(.strike, lines: many).hasSuffix("“줄 12” · “줄 13”"), "every line is quoted, however many")
    let long = CanvasTextUnit(id: "x", text: String(repeating: "가", count: 100), frame: .zero)
    try require(CanvasTextMark.note(.loop, lines: [long]).hasSuffix("…”"), "a long line is cut")
    let page = CanvasNodeFrame(id: "page-p1", kind: .page, name: "계획서", frame: CGRect(x: 0, y: 0, width: 380, height: 300))
    let pageMark = CanvasMark(kind: .page, nodeID: page.id, name: page.name, note: note)
    try require(pageMark.line == "캔버스 표시: page 계획서 · \(note)", "the mark line carries the note")
    try require(CanvasMark(kind: .page, nodeID: page.id, name: page.name).line == "캔버스 표시: page 계획서", "a node mark's line is unchanged")

    let desk = CanvasLineRoute.decide(CanvasTextMark.sendWords, marks: [pageMark], liveNodes: [page.id], liveJobs: [:])
    try require(desk == .desk("\(CanvasTextMark.sendWords)\n\n\(pageMark.line)"), "보내기 on a page: the desk gets the words and the marks")
    let task = UUID()
    let agentMark = CanvasMark(kind: .agent, nodeID: "agent-\(task)", name: "계획 짜기", jobID: "3",
                               note: CanvasTextMark.note(.bracket, lines: [units[1]]))
    let job = CanvasLineRoute.decide("이거 더 짧게", marks: [agentMark], liveNodes: [agentMark.nodeID], liveJobs: [agentMark.nodeID: "3"])
    guard case .continueJob("3", let text, nil) = job else { throw CheckError.failed("a mark on a job's plan continues that job: \(job)") }
    try require(text.contains("다시 쓰기 · “원칙 1."), "the job gets the line to rewrite")

    var queue = CanvasMarkQueue()
    let early = Date()
    let markA = CanvasMark(kind: .agent, nodeID: "agent-a", name: "A", jobID: "1", note: "빼기 · “a”")
    let markB = CanvasMark(kind: .agent, nodeID: "agent-b", name: "B", jobID: "2", note: "빼기 · “b”")
    queue.add(markA, at: early)
    queue.add(markB, at: early.addingTimeInterval(1))
    let aside = queue.setAside(except: "agent-b")
    try require(queue.waiting == [markB], "보내기 in B's window: only B's mark is up")
    queue.putBack(aside)
    try require(queue.waiting == [markA, markB], "the others come back in drawing order")

    let pen = CallCanvasPenState()
    for unit in units { pen.textUnits["page-p1|\(unit.id)"] = unit }
    pen.textUnits["page-other|n#0"] = CanvasTextUnit(id: "n#0", text: "다른 창", frame: units[0].frame)
    var got: (String, CanvasTextGesture, [String])?
    pen.onTextStroke = { node, gesture, lines in got = (node, gesture, lines.map(\.text)); return UUID() }
    for point in strike { pen.addText(point) }
    pen.finishText(on: "page-p1")
    try require(got?.0 == "page-p1" && got?.1 == .strike && got?.2 == [units[0].text], "a stroke marks only the open window's lines")
    try require(pen.waitingText(on: "page-p1") == 1 && pen.textDrawing.isEmpty, "the mark waits; the drawing is done")
    got = nil
    for point in gap { pen.addText(point) }
    pen.finishText(on: "page-p1", now: Date())
    try require(got == nil && pen.waitingText(on: "page-p1") == 1, "a stroke on no line makes no mark")
    try require(pen.textStrokes.last?.fadeFrom != nil, "and it fades at once")
    let marked = pen.textStrokes.compactMap(\.mark)
    pen.rode(marked, at: Date().addingTimeInterval(-CanvasMark.fadeSeconds - 1))
    try require(pen.waitingText(on: "page-p1") == 0, "once the marks rode a line nothing waits")
    pen.prune(now: Date().addingTimeInterval(CanvasMark.fadeSeconds + 1))
    try require(pen.textStrokes.isEmpty, "faded strokes are gone")
    pen.reset()
    try require(pen.textUnits.isEmpty, "a reset forgets the laid-out lines")

    let livePage = LivePage(title: "계획서", kind: .note, blocks: [
        LiveBlock(key: "a", content: .markdown("# 요약\n\n앱 테스트는 목을 쓰지 않는다.")),
        LiveBlock(key: "b", content: .checklist([LiveCheckItem(text: "기본값 고치기"), LiveCheckItem(text: "스위치 하나로")])),
    ], created: Date(), updated: Date())
    let ids = CanvasTextUnit.lines(livePage).map(\.id)
    try require(ids == ["a#0", "a#2", "b#0"], "markdown lines keep their place, a checklist is one unit: \(ids)")
    let jobIDs = CanvasTextUnit.lines(steps: ["읽기"], result: "첫 줄\n\n셋째 줄").map(\.id)
    try require(jobIDs == ["step#0", "result#0", "result#2"], "a job's steps then its result lines: \(jobIDs)")
    #endif
}
