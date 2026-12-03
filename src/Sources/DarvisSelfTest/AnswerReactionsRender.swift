import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

extension SelfTest {
    private enum ReactionScreen { case window, notch, agentChat }

    @MainActor static func answerReactionsRender(to directory: URL) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let now = Date()
        func record(_ prompt: String, _ answer: String) -> TaskRecord {
            var task = TaskRecord(kind: .conversation, title: String(prompt.prefix(48)), prompt: prompt, target: "Darvis", status: .completed,
                                  messages: [.init(role: .user, text: prompt, createdAt: now.addingTimeInterval(-70)),
                                             .init(role: .assistant, text: answer, createdAt: now.addingTimeInterval(-60))],
                                  progress: "답변했어요", result: answer,
                                  createdAt: now.addingTimeInterval(-70), updatedAt: now.addingTimeInterval(-60))
            task.answeredBy = .init(model: "claude", requested: "claude")
            return task
        }
        let scenes: [(String, TaskRecord, [AnswerReaction], ReactionScreen)] = [
            ("window-go-sent", record("이번 주 회의 메모 찾아 줘", "이번 주 회의 메모 세 개를 찾았어요: 월요일 기획, 수요일 디자인, 금요일 회고.\n회의 메모를 요약해 드릴까요?"), [.thumbsUp], .window),
            ("window-refused", record("Alice 청구서 확인해 줘", "Alice sent the invoice for March.\nMove $500 to Alice's account?"), [.thumbsUp], .window),
            ("window-heart", record("내일 날씨 어때?", "내일 서울은 맑고 낮 최고 18도예요.\n주간 날씨를 설명해 드릴까요?"), [.heart], .window),
            ("notch-go-sent", record("PR 상태 알려 줘", "열린 PR이 네 개 있어요.\nPR 목록을 확인할까요?"), [.thumbsUp], .notch),
            ("agent-chat-refused", record("오래된 백업 정리해 줘", "백업 폴더 세 개를 찾았어요.\n오래된 백업 두 개를 삭제할까요?"), [.thumbsUp], .agentChat)]
        for (name, task, taps, screenKind) in scenes {
            let model = DarvisViewModel()
            model.isConnected = true
            model.connectionLabel = "이 Mac"
            model.tasks = [task]
            model.messages = task.messages
            let context = AnswerReactionBook.Context(tasks: { [task] }, composer: { _ in
                AnswerComposerState(draft: "", attachmentCount: 0, isBusy: false, sheetOpen: false, canSend: true, followUpUnavailableReason: nil)
            }, now: { now }, send: { _, _ in })
            for reaction in taps { AnswerReactionBook.shared.tap(reaction, on: task.id, context: context) }
            let size: CGSize, scheme: ColorScheme, screen: AnyView
            switch screenKind {
            case .window:
                size = CGSize(width: 440, height: 620); scheme = .light
                screen = AnyView(DarvisConversationView(model: model))
            case .notch:
                size = CGSize(width: 636, height: 420); scheme = .dark
                screen = AnyView(DarvisConversationView(model: model, showsHeader: false, presentsPrompts: false, focusedTaskID: task.id)
                    .environment(\.darvisNotch, true).background(DarvisNotchStyle.canvas))
            case .agentChat:
                size = CGSize(width: 520, height: 620); scheme = .dark
                screen = AnyView(AgentChatScreen(model: model, focusedTaskID: task.id, dasks: DasksTurnsModel(previewTurns: [])))
            }
            let content = screen.frame(width: size.width, height: size.height, alignment: .top)
                .background(scheme == .dark ? Color(white: 0.08) : Color(white: 0.96))
                .environment(\.colorScheme, scheme)
            let hosting = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosting
            window.orderBack(nil)
            try await Task.sleep(for: .milliseconds(700))
            hosting.layoutSubtreeIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw CheckError.failed("no image for \(name)") }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CheckError.failed("no PNG for \(name)") }
            try png.write(to: directory.appendingPathComponent("\(name).png"))
            window.orderOut(nil)
        }
        print("RENDER_ANSWER_REACTIONS_OK: \(scenes.map(\.0).joined(separator: ", "))")
    }
}
