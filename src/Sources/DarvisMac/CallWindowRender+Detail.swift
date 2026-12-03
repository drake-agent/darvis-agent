import SwiftUI
import DarvisCore
import DarvisUI

extension CallRenderScene {
    static var canvasGrids: [CallRenderScene] {
        [0.1, 0.18, 0.3, 1, 4].map { scale in
            CallRenderScene(name: "canvas-grid-\(Int((scale * 100).rounded()))") {
                AnyView(CallCanvasBackdrop(viewport: CallCanvasViewport(pan: CGSize(width: -317, height: 141), scale: scale))
                    .frame(width: CallLayout.canvas.size.width, height: CallLayout.canvas.size.height))
            }
        }
    }

    static let canvasDetailAgent = CallRenderScene(name: "canvas-detail-agent") {
        let work = edgeWork()
        let state = Self.state(.canvas, seconds: 40, face: .thinking)
        state.canvas = true
        state.canvasPages = work.pages
        if let review = work.tasks.first(where: { $0.reviewOf != nil }) { state.canvasDetail = .agent(review.id) }
        return AnyView(window(Self.model(work.tasks), state))
    }

    static let canvasDetailPage = CallRenderScene(name: "canvas-detail-page") {
        let work = edgeWork()
        let state = Self.state(.canvas, seconds: 40, face: .thinking)
        state.canvas = true
        state.canvasPages = work.pages
        state.canvasDetail = work.pages.first.map { .page($0.id) }
        return AnyView(window(Self.model(work.tasks), state))
    }

    static let canvasPenText = CallRenderScene(name: "canvas-pen-text") {
        let work = edgeWork()
        let plan = LivePage(title: "테스트 기본값 제안", kind: .note, blocks: [
            LiveBlock(key: "s", content: .markdown("## 요약\n앱 테스트에 목 설정이 없어야 해요.\nPixelRatio 목도 손으로 옮겨요.")),
            LiveBlock(key: "p", content: .markdown("## 원칙\n1. 쓰지 않으면 조용히, 쓰면 정직하게.\n2. 가장 낮은 층에서 막아요.\n3. 스위치 하나로 내보내요.")),
        ], created: start.addingTimeInterval(12.8), updated: start.addingTimeInterval(12.8))
        let state = Self.state(.canvas, seconds: 40, face: .thinking)
        state.canvas = true
        state.canvasPages = [plan]
        state.canvasDetail = .page(plan.id)
        state.canvasPen.on = true
        let node = "page-\(plan.id)"
        let loop = (0...30).map { step -> CGPoint in
            let angle = Double(step) / 30 * 2 * .pi
            return CGPoint(x: 112 + 40 * cos(angle), y: 184 + 12 * sin(angle))
        }
        state.canvasPen.textStrokes = [
            .init(node: node, points: [CGPoint(x: 14, y: 93), CGPoint(x: 120, y: 92), CGPoint(x: 230, y: 94)], gesture: .strike, mark: UUID(), fadeFrom: nil),
            .init(node: node, points: [CGPoint(x: 10, y: 136), CGPoint(x: 4, y: 140), CGPoint(x: 4, y: 168), CGPoint(x: 10, y: 172)],
                  gesture: .bracket, mark: UUID(), fadeFrom: nil),
            .init(node: node, points: loop, gesture: .loop, mark: UUID(), fadeFrom: nil),
        ]
        return AnyView(window(Self.model(work.tasks), state))
    }

    static let canvasAskOpen = CallRenderScene(name: "canvas-ask-open") {
        let task = canvasApprovalTask(expires: Date().addingTimeInterval(120)) // pattern-ok:
        let state = Self.state(.canvas, seconds: 63, face: .needsYou)
        state.canvas = true
        state.canvasDetail = .turn(task.id)
        return AnyView(window(Self.model([task]), state))
    }

    static func canvasApprovalTask(expires: Date) -> TaskRecord {
        let request = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Numbers · 새 문서", cwd: CallApproval.screenTarget,
                                           reason: "Darvis 대화에서 요청한 동작이에요.", expiresAt: expires)
        return working("장바구니 거 비교표로 만들어서 Numbers에 넣어줘", result: "Numbers에 새 문서를 만들어도 될까요?",
                       status: .awaitingApproval, plan: planned(2, seconds: 32), steps: [
                        step("read_lines", "읽기", "3–14줄", "6줄 · 가격 6개 · 종류 5개"),
                        step("press_element", "누르기", "Numbers · 새 문서", nil, .running)], approval: request)
    }
}
