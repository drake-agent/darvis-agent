import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

@MainActor func renderDetachedConversation(to directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let now = Date()
    func turn(_ words: String, _ answer: String, parent: TaskRecord?, ago: Double) -> TaskRecord {
        var record = TaskRecord(kind: .conversation, title: words, prompt: words, target: "Darvis", status: .completed,
                                messages: [.init(role: .user, text: words, createdAt: now.addingTimeInterval(-ago))],
                                progress: "답변했어요", result: answer,
                                createdAt: now.addingTimeInterval(-ago), updatedAt: now.addingTimeInterval(-ago + 4))
        record.parentTaskID = parent?.id
        record.answeredBy = .init(model: "claude", requested: "claude")
        return record
    }
    let first = turn("내일 회의 몇 시였지?", "오전 10시, 3층 회의실이에요.", parent: nil, ago: 300)
    let second = turn("그거 30분 미뤄 줘", "10시 30분으로 옮겼어요. 참석자 두 명한테 알림 갔어요.", parent: first, ago: 200)
    let third = turn("점심 장소도 근처로 찾아 줘", "회의실에서 걸어서 5분 안쪽 세 곳이에요. 소담은 한식, 오후는 샐러드, 라멘집 하나는 줄이 길어요.",
                     parent: second, ago: 100)
    func model(draft: String) -> DarvisViewModel {
        let model = DarvisViewModel()
        model.isConnected = true
        model.connectionLabel = "이 Mac"
        model.tasks = [first, second, third]
        model.messages = model.tasks.flatMap(\.messages)
        model.draft = draft
        return model
    }
    let long = "다음 주 기획 회의 안건 정리해 줘.\n1) 출시 일정: 베타 날짜 다시 잡기\n2) 디자인 리뷰: 노치 대화창 떼어내기\n3) 남은 버그 세 개"
    let size = DetachedConversationDock.defaultSize
    var scenes: [(String, AnyView, CGSize)] = []
    for (name, draft) in [("detached-window", ""), ("detached-window-long-draft", long)] {
        let shown = model(draft: draft)
        scenes.append((name, AnyView(DetachedConversationView(model: shown, selectedTaskID: .constant(third.id), onDock: {}, onClose: {})), size))
    }
    let working = model(draft: "")
    working.projectPath = "/Users/alex/Projects/Darvis"
    working.setComposerMode(.work, persist: false)
    scenes.append(("detached-window-work", AnyView(DetachedConversationView(model: working, selectedTaskID: .constant(third.id),
                                                                            onDock: {}, onClose: {})), size))
    let header = model(draft: "")
    scenes.append(("notch-header-detach", AnyView(
        DarvisPanelHeader(model: header, expanded: true, onExpand: {}, onConversation: {}, onCollapse: {}, onClose: {}, onDetach: {})
            .background(DarvisNotchShape().fill(.black))
            .environment(\.darvisNotch, true)), CGSize(width: 700, height: 56)))
    for (name, view, size) in scenes {
        let content = view.frame(width: size.width, height: size.height, alignment: .top).environment(\.colorScheme, .dark)
        let hosting = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.orderFront(nil)
        try await Task.sleep(for: .milliseconds(700))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw DetachedRenderFailure.noImage(name) }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw DetachedRenderFailure.noImage(name) }
        try png.write(to: directory.appendingPathComponent("\(name).png"))
        window.orderOut(nil)
    }
    print("DARVIS_DETACHED_RENDER_OK: \(scenes.map(\.0).joined(separator: ", "))")
}

private enum DetachedRenderFailure: Error { case noImage(String) }
