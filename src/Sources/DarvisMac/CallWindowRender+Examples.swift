import SwiftUI
import DarvisCore
import DarvisUI

@MainActor
extension CallRenderScene {
    static var diagramExamples: [CallRenderScene] {
        CanvasDiagramExamples.all.map { example in
            CallRenderScene(name: "canvas-example-\(example.id)") {
                let asked = conversation("구조도로 보여줘", result: "그렸어요.", status: .completed, seconds: 10) // copy:voice
                let state = Self.state(.canvas, seconds: 40, face: .idle)
                state.canvas = true
                state.canvasDiagram = example.diagram
                return AnyView(window(Self.model([asked]), state))
            }
        }
    }
}
