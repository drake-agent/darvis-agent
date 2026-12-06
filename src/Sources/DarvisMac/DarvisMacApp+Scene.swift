import SwiftUI
import AppKit
import DarvisCore
import DarvisHost
import DarvisUI

extension DarvisMacApp {
    var body: some Scene {
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    Label(menuState.title, systemImage: menuState.symbol)
                        .font(.body.weight(.medium)).lineLimit(1)
                        .symbolRenderingMode(.hierarchical)
                    if let detail = model.errorMessage ?? model.tasks.last?.progress {
                        Text(detail)
                            .font(.callout).foregroundStyle(.darvisSecondary).lineLimit(2)
                    }
                }.padding(.horizontal, DarvisMenuActionStyle.inset).darvisPadding(.vertical, .tight)
                Divider().darvisPadding(.vertical, .tight)
                Button { if notchPanel.isVisible { notchPanel.hide() } else { notchPanel.show() } } label: {
                    menuRow(notchPanel.isVisible ? "Darvis 패널 닫기" : "패널 열기")
                }
                Button { showConversation() } label: { menuRow("대화 보기") }
                Button { showAgentRoom() } label: { menuRow("에이전트 방") }
                if model.onCall != nil {
                    Button { CallWindowController.shared.toggle() } label: {
                        HStack(spacing: DarvisSpace.compact.value) {
                            CallFaceIcon(diameter: 14)
                            menuRow("통화", shortcut: CallHotKey.shared.registered ? CallHotKey.label : nil)
                        }
                    }
                }
                Button { TextGrabController.shared.begin() } label: { menuRow("화면 글자 복사", shortcut: TextGrabController.shortcutLabel) }
                Button { RedlineController.shared.toggle() } label: {
                    menuRow(RedlineController.shared.state.inCall ? "리드라인 끝내기"
                                : RedlineController.shared.state.active ? "리드라인 보내기" : "리드라인 (말하며 표시)",
                            shortcut: RedlineHotKey.shared.registered ? RedlineController.shortcutLabel : nil)
                }
                Button { TextGrabController.shared.showHistory() } label: { menuRow("복사 기록…") }
                if ThoughtCenter.shared.isAvailable {
                    Button { ThoughtCenter.shared.toggle() } label: {
                        menuRow(ThoughtCenter.shared.isRecording ? "생각 녹음 멈추고 정리" : "생각 녹음",
                                shortcut: ThoughtShortcutCenter.shared.current.display)
                    }
                    Button { notchPanel.show(activate: true); notchPanel.showMemos() } label: { menuRow("메모…") }
                }
                if model.isListening || model.isPreparingSpeech || model.isFinishingSpeech {
                    Button { model.stopListening() } label: { menuRow("음성 입력 취소") }
                }
                if model.isSpeaking {
                    Button { model.stopSpeaking() } label: { menuRow("읽기 중지") }
                }
                if let pings = decisionPings {
                    Toggle(isOn: Binding(get: { pings.away }, set: { pings.setAway($0) })) { Text("외출") }
                        .toggleStyle(.switch).controlSize(.mini)
                        .padding(.horizontal, DarvisMenuActionStyle.inset).darvisPadding(.vertical, .tight)
                }
                Button { showSettings() } label: { menuRow("설정…", shortcut: "⌘,") }.disabled(model.showCodexPrompt)
                Divider().darvisPadding(.vertical, .tight)
                Button { NSApp.terminate(nil) } label: { menuRow("Darvis 종료", shortcut: "⌘Q") }
            }.darvisPadding(.tight).frame(width: 290)
                .buttonStyle(DarvisMenuActionStyle()).darvisCanvas()
        } label: {
            Group {
                if menuState.symbol == "waveform" || menuState.symbol == "ellipsis.bubble"
                    || menuState.symbol == "speaker.wave.2" || menuState.symbol == "mic.fill" {
                    Image(nsImage: MenuBarFace.image)
                } else {
                    Image(systemName: menuState.symbol)
                }
            }
                .accessibilityLabel("Darvis")
                .accessibilityValue(menuState.title)
                .task { await setUp() }
        }
        .menuBarExtraStyle(.window)
        .commands {
            if CommandLine.arguments.contains("--design-preview") {
                CommandMenu("화면 검사") {
                    Button("긴 답변") {
                        model.loadPreview(.codexFlow)
                        if !model.tasks.isEmpty {
                            model.tasks[0].codexSummary = nil
                            model.tasks[0].result = (1...30).map { "\($0). 읽기 위치 확인용 예시 문단입니다. 실제 작업 결과가 아닙니다." }.joined(separator: "\n\n")
                        }
                    }
                    Button("새 활동 추가") {
                        guard model.isDemo, !model.tasks.isEmpty else { return }
                        model.tasks[model.tasks.count - 1].progress = "새 활동 예시 \(Date().timeIntervalSinceReferenceDate)"
                    }
                    Button("빈 화면") { model.loadPreview(.idle) }
                    Button("작업 선택") { model.loadPreview(.taskSelectionPicker) }
                    Button("질문") { model.loadPreview(.question) }
                    Button("명령 승인") { model.loadPreview(.approval) }
                    Button("파일 승인") { model.loadPreview(.fileApproval) }
                    Button("전송 확인") {
                        model.loadPreview(.codexDraft)
                        model.showCodexPrompt = true
                    }
                }
            }
            CommandGroup(after: .newItem) {
                Button("패널 닫기") {
                    if model.showTaskPicker { model.showTaskPicker = false }
                    else if notchPanel.isVisible { notchPanel.hide() }
                    else { model.stopListening() }
                }.keyboardShortcut(.escape, modifiers: [])
                Button("패널 열기") { notchPanel.show() }.keyboardShortcut("d", modifiers: [.command, .shift])
                Button("설정…") { showSettings() }.keyboardShortcut(",", modifiers: .command)
                    .disabled(model.showCodexPrompt)
            }
        }
    }

    private func menuRow(_ title: String, shortcut: String? = nil) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text(title)
            Spacer(minLength: 16)
            if let shortcut { Text(shortcut).foregroundStyle(.darvisSecondary) }
        }
    }

    private var menuState: (symbol: String, title: String) {
        if model.isListening { return ("mic.fill", "듣는 중") }
        if model.errorMessage != nil { return ("exclamationmark.triangle", "오류 · 확인 필요") }
        if model.taskFlags.contains(where: { $0.contains(.awaitingApproval) }) { return ("waveform.badge.exclamationmark", StatusWord.awaitingApproval) }
        if model.taskFlags.contains(where: { $0.contains(.awaitingInput) }) { return ("waveform.badge.exclamationmark", StatusWord.awaitingAnswer) }
        if model.showsDisconnected && host != nil { return ("waveform.slash", "끊김") }
        switch model.responsePhase {
        case .thinking: return ("ellipsis.bubble", "답변 만드는 중")
        case .speaking: return ("speaker.wave.2", "답변 읽는 중")
        case .listening: return ("mic.fill", "듣는 중")
        case .idle: return ("waveform", "대기 중")
        }
    }

    func showConversation() {
        notchPanel.openConversation()
        NSApp.activate()
    }

    func showAgentRoom() {
        let controller = ensureAgentChatController()
        controller.showRoom()
    }

    func showAgentChat(focusedTaskID: UUID) {
        let controller = ensureAgentChatController()
        let call = CallWindowController.shared
        controller.show(focusedTaskID: focusedTaskID, over: call.isOpen ? call.window : nil)
    }

    func showDasksCard(_ card: String) {
        let controller = ensureDasksDecisionController()
        let call = CallWindowController.shared
        controller.show(cardID: card, over: call.isOpen ? call.window : nil, onAskDarvis: { turn in
            controller.close()
            let dasks = DasksTurnsModel.shared
            dasks.focus(turn)
            dasks.listOpen = false
            model.draft = dasks.askPrompt(turn)
            let chat = ensureAgentChatController()
            let activeCall = CallWindowController.shared
            chat.show(focusedTaskID: nil, over: activeCall.isOpen ? activeCall.window : nil)
        })
    }

    private func ensureDasksDecisionController() -> DasksDecisionWindowController {
        let controller = AgentRoomWindow.dasksController ?? DasksDecisionWindowController(dasks: DasksTurnsModel.shared)
        AgentRoomWindow.dasksController = controller
        return controller
    }

    private func ensureAgentChatController() -> AgentChatWindowController {
        let controller = AgentRoomWindow.controller ?? AgentChatWindowController(model: model)
        controller.pages = { LivePagesSetup.pages() }
        if AgentRoomWindow.browserRuntime == nil {
            AgentRoomWindow.browserRuntime = CanvasBrowserRuntime(workspace: controller.canvas.browser)
        }
        AgentRoomWindow.controller = controller
        return controller
    }

    private func showSettings() {
        notchPanel.showSettings()
        NSApp.activate()
    }

    var settings: some View {
        DarvisSettingsView(model: model, sharing: sharing, host: host,
                           shortcutAvailable: shortcutAvailable,
                           embedded: !CommandLine.arguments.contains("--design-preview"))
    }

    func showDesignPreview() {
        let content = DarvisConversationView(model: model)
            .frame(minWidth: 360, idealWidth: 440, minHeight: 640, idealHeight: 860)
            .sheet(isPresented: $model.showSettings) { settings }
            .preferredColorScheme(CommandLine.arguments.contains("--dark-preview") ? .dark :
                                  (CommandLine.arguments.contains("--light-preview") ? .light : nil))
            .environment(\.darvisReducedTransparency, CommandLine.arguments.contains("--reduce-transparency"))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Darvis"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content)
        window.center()
        previewWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func runDesignPreview(stage: String) async {
        let showsSettings = stage.hasPrefix("settings")
        if showsSettings { model.loadPreview(.idle) } else { model.loadPreview(stage) }
        model.showSettings = showsSettings
        model.showCodexPrompt = PreviewStage(rawValue: stage) == .codexDraft
        showDesignPreview()
        if CommandLine.arguments.contains("--ui-evidence") { NativePreviewBackdrop.show() }
        if let capture = CommandLine.arguments.firstIndex(of: "--capture-preview"), CommandLine.arguments.count > capture + 1 {
            do {
                try await Task.sleep(for: .milliseconds(700))
                guard let window = NSApp.windows.first(where: { $0.title == "Darvis" }) else { throw RenderFailure.noImage }
                try await captureNativeWindow(window.attachedSheet ?? window, to: URL(fileURLWithPath: CommandLine.arguments[capture + 1]))
                FileHandle.standardOutput.write(Data("NATIVE_PREVIEW_CAPTURE_OK\n".utf8))
            } catch { FileHandle.standardOutput.write(Data("NATIVE_PREVIEW_CAPTURE_FAILED: \(error)\n".utf8)) }
        }
    }

    func runNotchPreview() async {
        if CommandLine.arguments.contains("--ui-evidence") {
            NativePreviewBackdrop.show(opticalGrid: CommandLine.arguments.contains("--glass-evidence"))
        }
        let stage = CommandLine.arguments.firstIndex(of: "--notch-stage").flatMap {
            CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil
        } ?? PreviewStage.codexFlow.rawValue
        model.loadPreview(stage)
        notchPanel.configure(model: model, settings: { AnyView(settings) })
        notchPanel.show(expanded: !CommandLine.arguments.contains("--notch-folded"),
                        activate: !CommandLine.arguments.contains("--capture-preview"))
        if let capture = CommandLine.arguments.firstIndex(of: "--capture-preview"), CommandLine.arguments.count > capture + 1 {
            do {
                try await notchPanel.capture(to: URL(fileURLWithPath: CommandLine.arguments[capture + 1]), dark: true)
                print("NATIVE_NOTCH_CAPTURE_OK")
            } catch { print("NATIVE_NOTCH_CAPTURE_FAILED: \(error)") }
            NSApp.terminate(nil)
        }
    }
}

private enum RenderFailure: Error { case noImage }

@MainActor private enum AgentRoomWindow {
    static var controller: AgentChatWindowController?
    static var dasksController: DasksDecisionWindowController?
    static var browserRuntime: CanvasBrowserRuntime?
}
