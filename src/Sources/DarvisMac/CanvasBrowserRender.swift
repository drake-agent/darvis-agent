import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

@MainActor
func renderCanvasBrowser(to directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let state = CallRenderScene.state(.canvas, seconds: 42, face: .idle)
    state.canvas = true
    state.onCanvas = { _ in }
    state.canvasBrowser.barOpen = true

    let now = state.frozenNow ?? Date()
    let note = state.canvasBrowser.addNote(
        prompt: "go to my X profile, find the open-sourcing lily post, and repost it as a quote saying \"this is reposted by lily\"", // copy:fixture
        at: CGPoint(x: 40, y: 120)
    )
    let homeURL = URL(string: "https://x.com/home")!
    let profileURL = URL(string: "https://x.com/heydarylll")!

    let t1 = state.canvasBrowser.addTile(url: homeURL, title: "(1) Home / X", parentNoteID: note.id, isActiveByAgent: false)
    state.canvasBrowser.updateTile(t1.id) {
        $0.isLoading = false
        $0.size = CGSize(width: 480, height: 220)
        $0.origin = CGPoint(x: 340, y: 24)
        $0.lastSummary = "동작 14 · 링크 82" // copy:fixture
    }
    let t2 = state.canvasBrowser.addTile(url: profileURL, title: "Daryl Patigas (@heydarylll) / X", parentNoteID: note.id, isActiveByAgent: true)
    state.canvasBrowser.updateTile(t2.id) {
        $0.isLoading = false
        $0.size = CGSize(width: 480, height: 220)
        $0.origin = CGPoint(x: 340, y: 340)
        $0.cursor = CanvasBrowserCursorState(normalizedX: 0.56, normalizedY: 0.52, kind: .clicking, label: "Quote 누름") // copy:fixture
        $0.lastSummary = "동작 8 · 링크 41" // copy:fixture
    }

    state.canvasBrowser.runState = .running(headline: "Quote 누르는 중", startedAt: now.addingTimeInterval(-37)) // copy:fixture
    state.canvasBrowser.appendNarration("X 홈을 열어 프로필과 최근 lily 게시물을 찾고 있어요.") // copy:fixture
    let s1 = state.canvasBrowser.beginStep(icon: "globe", title: "x.com 열림", detail: "동작 14 · 링크 82", tileID: t1.id) // copy:fixture
    state.canvasBrowser.finishStep(s1, failed: false)
    let s2 = state.canvasBrowser.beginStep(icon: "cursorarrow.click.2", title: "Profile 열기", detail: "프로필로 이동", tileID: t2.id) // copy:fixture
    state.canvasBrowser.finishStep(s2, failed: false)
    state.canvasBrowser.appendNarration("open-sourcing lily 게시물을 찾았어요. 이제 인용 게시를 누를게요.") // copy:fixture
    _ = state.canvasBrowser.beginStep(icon: "cursorarrow.click.2", title: "Quote 누르기", detail: nil, tileID: t2.id) // copy:fixture

    let view = CallRenderScene.window(CallRenderScene.model([]), state)
        .frame(width: CallLayout.canvas.size.width, height: CallLayout.canvas.size.height)
        .environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let cg = renderer.cgImage else {
        throw DarvisError.unsupported("render failed")
    }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw DarvisError.unsupported("png failed")
    }
    try png.write(to: directory.appendingPathComponent("canvas-browser-call.png"))
    print("DARVIS_CANVAS_BROWSER_RENDER_OK")
}
