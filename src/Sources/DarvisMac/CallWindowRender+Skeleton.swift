import SwiftUI
import DarvisCore
import DarvisUI

@MainActor
extension CallRenderScene {
    static func canvasSkeleton(filled: Bool) -> CallRenderScene {
        CallRenderScene(name: filled ? "canvas-skeleton-filling" : "canvas-skeleton") {
            let asked = conversation("다음 주 TestFlight 출시 계획 짜줘", result: nil, status: .running, seconds: 38)
            let state = Self.state(.canvas, seconds: 40, face: .thinking)
            state.canvas = true
            if filled {
                let drawing = CanvasDiagram(groups: [.init(id: "todo", label: "할 일")],
                    boxes: [.init(id: "build", label: "빌드 번호 올리기", group: "todo", kind: "script"),
                            .init(id: "notes", label: "릴리스 노트 초안", group: "todo")])
                state.canvasDiagram = try? CanvasDiagram(boxes: []).applying(.draw(drawing), by: .darvis, turn: asked.id)
            }
            return AnyView(window(Self.model([asked]), state))
        }
    }
}
