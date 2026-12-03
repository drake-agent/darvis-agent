import Foundation
import DarvisCore
import DarvisUI

extension CallWindowController {
    func canvasLayoutNodes() -> [CanvasLayoutContext.Node] {
        state.canvasPen.nodes.values.map { placed in
            var node = CanvasLayoutContext.Node(id: placed.id, kind: placed.kind, title: placed.name, frame: placed.frame)
            switch placed.kind {
            case .agent, .app, .box:
                if let task = canvasTask(placed.id) {
                    if node.title.isEmpty { node.title = task.title }
                    let line = DasksTurns.firstLine(AgentOutcome.read(task.result ?? "").text)
                    node.line = line.isEmpty ? nil : line
                    node.changedAt = task.updatedAt
                }
            case .page:
                if let page = state.canvasPages.first(where: { "page-\($0.id)" == placed.id }) {
                    node.title = page.title
                    node.line = page.canvasPreview(scrub: CanvasLayoutContext.scrub)
                    node.changedAt = page.updated
                }
            case .card:
                if let card = state.canvasBoardCards.first(where: { "card-\($0.id)" == placed.id }) {
                    let line = DasksTurns.firstLine(card.result ?? card.prSummary)
                    node.line = line.isEmpty ? nil : line
                    node.changedAt = card.updated.flatMap(Self.cardTime)
                }
            case .turn, .work:
                break
            }
            return node
        }
    }

    private static func cardTime(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return plain.date(from: text) ?? fractional.date(from: text)
    }

    func canvasLayout(_ marks: [CanvasMark]) -> CanvasLayoutContext? {
        guard !marks.isEmpty else { return nil }
        return CanvasLayoutContext.pick(marked: marks.map(\.nodeID), nodes: canvasLayoutNodes(), now: Date())
    }

    func withLayout(_ text: String, marks: [CanvasMark]) -> String {
        guard let context = canvasLayout(marks) else { return text }
        let now = Date()
        guard let fit = context.fitted(now: now) else { return text }
        showContext(fit.context, node: marks.first?.nodeID, now: now)
        return CanvasLayoutContext.trailing(text, block: fit.block)
    }

    func draftLayout(_ marks: [CanvasMark]) -> String? {
        guard let context = canvasLayout(marks) else { return nil }
        let now = Date()
        guard let fit = context.fitted(now: now, fitting: CanvasDraft.contextLimit) else { return nil }
        showContext(fit.context, node: marks.first?.nodeID, now: now)
        return fit.block
    }

    func showContext(_ context: CanvasLayoutContext, node: String?, now: Date) {
        let frame = node.flatMap { state.canvasPen.nodes[$0] }?.frame
        state.canvasContextNote = CanvasContextNote(nodeID: node, panel: context.panel(now: now), at: now,
                                                    anchor: frame.map { CGPoint(x: $0.maxX, y: $0.minY) })
    }
}
