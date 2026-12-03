import SwiftUI
import DarvisCore
import DarvisUI

extension CallRenderScene {
    static let canvasLayoutContext = CallRenderScene(name: "canvas-layout-context") {
        let asked = conversation("가계부 앱 만들어서 보여줘", result: "Codex에 맡겼어요.", status: .completed, seconds: 10)
        let codex = TaskRecord(kind: .codex, title: "가계부 앱", prompt: "가계부 앱 만들어줘", target: "Codex", status: .completed,
                               result: "DARVIS-PREVIEW: http://localhost:5180\n작동해요.", createdAt: start.addingTimeInterval(14), updatedAt: start.addingTimeInterval(30))
        var docs = TaskRecord(kind: .claude, title: "합계 문서", prompt: "합계 계산 문서로 정리해줘", target: "Claude Code", status: .running,
                              createdAt: start.addingTimeInterval(22), updatedAt: start.addingTimeInterval(36))
        docs.steps = [AgentStep(kind: .edit, tool: "Edit", detail: "SUM.md", added: 12, removed: 0, state: .running)]
        let board = CanvasBoard(name: "가계부", folder: "/Users/alex/Projects/budget", taskIDs: [codex.id, docs.id])
        let state = Self.state(.canvas, seconds: 40, face: .idle)
        state.canvas = true
        state.onOpenApp = { _ in }
        state.canvasBoard = board
        state.canvasBoards = [board]
        state.onBoardOpen = { _ in }; state.onBoardMake = {}; state.onBoardPrevious = {}
        let at = start.addingTimeInterval(38)
        let agent = "agent-\(codex.id)", other = "agent-\(docs.id)"
        let nodes = [
            CanvasLayoutContext.Node(id: agent, kind: .agent, title: "가계부 앱", line: "작동해요.", frame: CGRect(x: 340, y: 32, width: 340, height: 214)),
            CanvasLayoutContext.Node(id: other, kind: .agent, title: "합계 문서", frame: CGRect(x: 340, y: 274, width: 340, height: 214),
                                     changedAt: start.addingTimeInterval(36)),
            CanvasLayoutContext.Node(id: "turn-\(asked.id)", kind: .turn, title: "가계부 앱 만들어서 보여줘", frame: CGRect(x: 40, y: 32, width: 260, height: 110)),
            CanvasLayoutContext.Node(id: "page-old", kind: .page, title: "옛 시안 A", frame: CGRect(x: 2_400, y: 1_400, width: 380, height: 300)),
        ]
        if let context = CanvasLayoutContext.pick(marked: [agent], nodes: nodes, now: at) {
            state.canvasContextNote = CanvasContextNote(nodeID: agent, panel: context.panel(now: at), at: at, anchor: CGPoint(x: 680, y: 32))
        }
        state.canvasRouteChips = [CanvasRouteChip(nodeID: agent, text: "새 작업 3번", at: at, anchor: CGPoint(x: 680, y: 32))]
        return AnyView(window(Self.model([asked, codex, docs]), state))
    }
}
