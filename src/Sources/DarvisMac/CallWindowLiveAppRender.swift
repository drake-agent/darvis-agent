import SwiftUI
import DarvisCore
import DarvisUI

extension CallRenderScene {
    static let canvasLiveApp = CallRenderScene(name: "canvas-live-app") {
        let asked = conversation("가계부 앱 만들어서 보여줘", result: "Codex에 맡겼어요. 다 되면 캔버스에 화면이 떠요.", status: .completed, seconds: 10)
        var codex = TaskRecord(kind: .codex, title: "가계부 앱", prompt: "가계부 앱 만들어줘", target: "Codex", status: .completed,
                               result: "DARVIS-PREVIEW: http://localhost:5180\n작동해요. 합계가 맞아요.", createdAt: start.addingTimeInterval(14),
                               updatedAt: start.addingTimeInterval(36))
        codex.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "index.html", added: 120, removed: 0, state: .done)]
        let state = Self.state(.canvas, seconds: 40, face: .idle)
        state.canvas = true
        state.onOpenApp = { _ in }
        let image = AppPreviewRenderFixture.image()
        state.appShots[codex.id] = CallCanvasAppShot(image: image, failed: false)
        state.canvasMoves = ["app-\(codex.id)": CGSize(width: -560, height: 180)]
        state.liveApp = codex.id
        state.liveAppReady = true
        state.liveAppView = { _ in image.map { AnyView(Image(decorative: $0, scale: 1).resizable().aspectRatio(contentMode: .fill)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)) } }
        state.onLiveApp = { _ in }
        var edit = CanvasElementEdit(app: codex.id, selector: "body > main:nth-of-type(1) > p:nth-of-type(2)", tag: "p", text: "합계 · 412,300원",
                                     original: ["color": "rgb(17, 17, 17)", "background-color": "rgba(0, 0, 0, 0)", "font-size": "28px",
                                                "font-weight": "400", "padding": "0px", "border-radius": "0px"],
                                     rect: CGRect(x: 48, y: 140, width: 420, height: 40))! // copy:fixture
        edit.set("color", "#ff8a3d")
        edit.set("font-size", "36px")
        edit.set("text", "이번 달 합계 · 412,300원") // copy:fixture
        edit.note = "숫자만 굵게" // copy:fixture
        state.canvasElement = edit
        state.canvasElementImage = image?.cropping(to: CGRect(x: 48, y: 120, width: 600, height: 80))
        return AnyView(window(Self.model([asked, codex]), state))
    }
}
