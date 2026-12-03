import AppKit
import SwiftUI
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor func renderPointAsk(to directory: URL) async {
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pictures = try samplePictures(in: directory.appendingPathComponent("pictures", isDirectory: true))
        var scenes: [(String, AnyView, CGSize, ColorScheme)] = []

        let listening = DarvisViewModel()
        listening.isConnected = true
        listening.isListening = true
        listening.previewPointing(Array(pictures.prefix(2)))
        scenes.append(("notch-listening-thumbnails", AnyView(
            DarvisPanelHeader(model: listening, expanded: false, onExpand: {}, onConversation: {}, onCollapse: {}, onClose: {})
                .frame(width: 380, height: 56).padding(.top, 10)
                .background(DarvisNotchShape().fill(.black))
                .environment(\.darvisNotch, true)), CGSize(width: 380, height: 76), .dark))

        let now = Date()
        let prompt = "이 행사에 [이미지 1] 등록해 줘 이것도 [이미지 2] 하고"
        var pointed = TaskRecord(kind: .conversation, title: String(prompt.prefix(48)), prompt: prompt, target: "Darvis", status: .completed,
                                 messages: [.init(role: .user, text: prompt, createdAt: now.addingTimeInterval(-30))],
                                 progress: "답변했어요", result: "두 행사 모두 등록 페이지를 찾았어요. 첫 번째는 목요일 오후 6시, 두 번째는 수요일 오후 5시예요.",
                                 createdAt: now.addingTimeInterval(-30), updatedAt: now.addingTimeInterval(-20))
        pointed.attachments = Array(pictures.prefix(2))
        pointed.answeredBy = .init(model: "claude", requested: "claude")
        for scheme in [ColorScheme.light, .dark] {
            let model = conversationModel([pointed])
            scenes.append(("conversation-marker-chips-\(scheme == .dark ? "dark" : "light")",
                           AnyView(DarvisConversationView(model: model)), CGSize(width: 440, height: 560), scheme))
        }
        let notchModel = conversationModel([pointed])
        scenes.append(("notch-card-marker-chips", AnyView(
            DarvisConversationView(model: notchModel, showsHeader: false, presentsPrompts: false, focusedTaskID: pointed.id)
                .environment(\.darvisNotch, true)
                .background(DarvisNotchStyle.canvas)), CGSize(width: 636, height: 360), .dark))

        var running = TaskRecord(kind: .conversation, title: "이거 눌러 줘", prompt: "이거 눌러 줘 [이미지 1]", target: "Darvis", status: .running,
                                 messages: [.init(role: .user, text: "이거 눌러 줘 [이미지 1]", createdAt: now.addingTimeInterval(-4))],
                                 progress: "답변하고 있어요", createdAt: now.addingTimeInterval(-4))
        running.attachments = [pictures[0]]
        running.activity = "화면 보는 중"
        let chipModel = conversationModel([running])
        scenes.append(("status-chip-notch", AnyView(
            DarvisConversationView(model: chipModel, showsHeader: false, presentsPrompts: false, focusedTaskID: running.id)
                .environment(\.darvisNotch, true)
                .background(DarvisNotchStyle.canvas)), CGSize(width: 636, height: 260), .dark))
        let chipHeader = conversationModel([running])
        scenes.append(("status-chip-header", AnyView(
            DarvisPanelHeader(model: chipHeader, expanded: false, onExpand: {}, onConversation: {}, onCollapse: {}, onClose: {})
                .frame(width: 380, height: 56).padding(.top, 10)
                .background(DarvisNotchShape().fill(.black))
                .environment(\.darvisNotch, true)), CGSize(width: 380, height: 76), .dark))

        let words = "클로드한테 이 카드 그리드 [이미지 1] 3칸으로 바꿔 달라고 해"
        var agent = TaskRecord(kind: .claude, title: String(words.prefix(48)), prompt: "이 카드 그리드 [이미지 1] 3칸으로 바꿔 달라고 해", target: "Claude Code",
                               status: .running, messages: [.init(role: .user, text: words, createdAt: now.addingTimeInterval(-64))],
                               progress: "Read · index.html", createdAt: now.addingTimeInterval(-64))
        agent.agentConversation = true
        var gridPicture = pictures[2]
        gridPicture.number = 1
        agent.attachments = [gridPicture]
        agent.activity = "Read · index.html"
        agent.brief = .init(text: """
            목표: 카드 그리드를 6칸에서 3칸으로 바꾼다
            요구 사항:
            1. 그림 1의 카드 그리드를 한 줄에 3칸으로 바꾼다
            참조: "이 카드 그리드"는 그림 1에서 표시한 localhost:3000의 6칸 카드 목록
            참고 이미지 (사용자가 가리킨 곳, 같은 그림이 메시지에도 붙어 있어요. 필요하면 Read로 열어 보세요):
            1. \(pictures[2].path) (pointed at 1.2 s)
            원문: \(words)
            """, original: words, writer: "claude")
        for scheme in [ColorScheme.dark, .light] {
            let model = conversationModel([agent])
            scenes.append(("agent-card-\(scheme == .dark ? "notch" : "light")", AnyView(
                DarvisConversationView(model: model, showsHeader: false, presentsPrompts: false, focusedTaskID: agent.id)
                    .environment(\.darvisNotch, scheme == .dark)
                    .environment(\.darvisBriefExpanded, true)
                    .background(scheme == .dark ? DarvisNotchStyle.canvas : Color(white: 0.97))), CGSize(width: 636, height: 640), scheme))
        }

        let settingsModel = DarvisViewModel()
        for scheme in [ColorScheme.light, .dark] {
            scenes.append(("settings-voice-\(scheme == .dark ? "dark" : "light")", AnyView(
                DarvisSettingsView(model: settingsModel, sharing: HostSharing(), host: nil, shortcutAvailable: true,
                                   embedded: true, initialPage: "단축키", forceSettings: true)), CGSize(width: 636, height: 900), scheme))
        }

        for (name, view, size, scheme) in scenes {
            let content = view.frame(width: size.width, height: size.height, alignment: .top)
                .background(scheme == .dark ? Color(white: 0.08) : Color(white: 0.96))
                .environment(\.colorScheme, scheme)
            let hosting = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = hosting
            window.orderFront(nil)
            try await Task.sleep(for: .milliseconds(700))
            hosting.layoutSubtreeIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { throw PointAskRenderFailure.noImage }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw PointAskRenderFailure.noImage }
            try png.write(to: directory.appendingPathComponent("\(name).png"))
            window.orderOut(nil)
        }
        print("RENDER_POINT_ASK_OK: \(scenes.map(\.0).joined(separator: ", "))")
    } catch {
        print("RENDER_POINT_ASK_FAILED: \(error)")
    }
    NSApp.terminate(nil)
}

@MainActor private func conversationModel(_ tasks: [TaskRecord]) -> DarvisViewModel {
    let model = DarvisViewModel()
    model.isConnected = true
    model.connectionLabel = "이 Mac"
    model.tasks = tasks
    model.messages = tasks.flatMap(\.messages)
    return model
}

private func samplePictures(in folder: URL) throws -> [PointingAttachment] {
    let base = folder.appendingPathComponent("pointing/render", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let page = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    return try [(7, CGPoint(x: 800, y: 500), 85.0), (4, CGPoint(x: 420, y: 300), 120.0), (3, CGPoint(x: 1150, y: 640), 160.0)].enumerated().map { index, item in
        let (screen, center) = PointingImage.syntheticScreen(digit: item.0, seed: UInt64(11 + index))
        let target = index == 0 ? center : item.1
        let stroke = PointingImage.circleStroke(around: target, radius: CGFloat(item.2))
        let box = StrokeDetector.Stroke(points: stroke, endTime: 1).bounds
        let data = try PointingImage.render(screen: screen, display: page, crop: PointingGeometry.crop(around: box, in: page),
                                            stroke: stroke, number: index + 1)
        let file = base.appendingPathComponent("ref-\(index + 1).png")
        try data.write(to: file)
        return PointingAttachment(number: index + 1, kind: .stroke, path: file.path, seconds: 1.2 + Double(index), screenRect: PointingRect(box))
    }
}

private enum PointAskRenderFailure: Error { case noImage }
