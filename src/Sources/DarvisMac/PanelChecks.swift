import AppKit
import DarvisUI
import DarvisCore
import DarvisHost

enum PanelCheckError: Error { case failed(String) }

@MainActor
func checkAdaptivePanel(to directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let model = DarvisViewModel()
    model.loadPreview("conversation-context")
    let panel = NotchPanelController()
    panel.configure(model: model)
    panel.show(expanded: true, activate: false)
    defer { panel.hide() }
    try await panel.capture(to: directory.appendingPathComponent("short.png"), dark: true)
    let shortHeight = panel.size.height
    guard shortHeight < panel.expandedSize.height - 60, abs(panel.visibleRect.height - shortHeight) < 1 else {
        throw PanelCheckError.failed("Short answer did not fit its contents: \(shortHeight)")
    }
    let shortResult = model.tasks[1].result
    model.tasks[1].result = (1...24).map { "\($0). 긴 답변의 줄바꿈과 스크롤을 확인하는 화면 예시입니다. 실제 요청을 실행하지 않았습니다." }.joined(separator: "\n\n")
    try await panel.capture(to: directory.appendingPathComponent("long.png"), dark: true)
    guard panel.size.height == panel.expandedSize.height else {
        throw PanelCheckError.failed("Long answer did not reach bounded height")
    }
    model.tasks[1].result = shortResult
    try await Task.sleep(for: .milliseconds(700))
    guard abs(panel.size.height - shortHeight) < 1 else {
        throw PanelCheckError.failed("Short answer retained the previous long height: \(panel.size.height), expected \(shortHeight)")
    }
    model.draft = (1...5).map { "입력 중인 \($0)번째 줄" }.joined(separator: "\n")
    try await panel.capture(to: directory.appendingPathComponent("draft.png"), dark: true)
    guard panel.size.height > shortHeight else {
        throw PanelCheckError.failed("Multiline composer did not grow the panel")
    }
    let draft = model.draft, records = model.tasks
    panel.showSettings()
    guard panel.size.height == panel.expandedSize.height else {
        throw PanelCheckError.failed("Settings did not restore full height")
    }
    panel.openConversation()
    panel.collapse(); panel.expand()
    try await Task.sleep(for: .milliseconds(700))
    guard model.draft == draft, model.tasks == records, abs(panel.visibleRect.minY) < 0.5,
          abs(panel.visibleRect.height - panel.size.height) < 1 else {
        throw PanelCheckError.failed("Adaptive sizing lost content or detached visible bounds")
    }
    model.draft = ""
    model.loadPreview("file-approval")
    try await panel.capture(to: directory.appendingPathComponent("approval.png"), dark: true)
    guard panel.size.height <= panel.expandedSize.height else {
        throw PanelCheckError.failed("Approval exceeded the screen bound")
    }
    let decisionMax = panel.expandedSize.height
    let screenRoom = (NSScreen.main?.frame.height ?? 0) - 16
    guard decisionMax > NotchPanelController.expandedHeight || screenRoom <= NotchPanelController.expandedHeight else {
        throw PanelCheckError.failed("Approval did not get the taller decision bound: \(decisionMax)")
    }
    model.loadPreview("conversation-context")
    try await Task.sleep(for: .milliseconds(700))
    guard panel.expandedSize.height <= NotchPanelController.expandedHeight else {
        throw PanelCheckError.failed("Panel kept the decision height after the decision cleared: \(panel.expandedSize.height)")
    }
    print("DARVIS_ADAPTIVE_PANEL_OK short=\(shortHeight) max=\(NotchPanelController.expandedHeight) decision=\(decisionMax); long, shrink-back, multiline draft, settings, collapse, records, top/hit bounds, approval")
}

@MainActor
func checkNotchPanel(to directory: URL) async throws {
    for area in [CGRect(x: 0, y: 0, width: 1280, height: 760),
                 CGRect(x: -1920, y: 0, width: 1920, height: 1040),
                 CGRect(x: 0, y: -900, width: 1024, height: 540)] {
        for expanded in [false, true] {
            let rect = NotchPanelController.frame(screenFrame: area, safeTopInset: 38, hardwareWidth: 210, expanded: expanded)
            guard area.contains(rect), rect.maxY == area.maxY,
                  rect.midX == area.midX, expanded ? rect.height > 102 : rect.height == 102 else {
                throw PanelCheckError.failed("Notch detached from physical screen edge")
            }
        }
    }
    for (safeTop, bar, notched, band) in [(33.5, 34.0, true, 34.0), (38.0, 38.0, true, 38.0), (32.0, 24.0, true, 32.0),
                                          (0.0, 24.0, false, 12.0)] as [(CGFloat, CGFloat, Bool, CGFloat)] {
        let frame = CGRect(x: 0, y: 0, width: 1710, height: 1107)
        let inputs = NotchScreenInputs(frame: frame, visibleFrame: CGRect(x: 0, y: 0, width: 1710, height: 1107 - bar),
                                       safeTop: safeTop, auxiliaryLeftWidth: notched ? 762.5 : nil,
                                       auxiliaryRightWidth: notched ? 762.5 : nil, isBuiltIn: true, statusBarThickness: 22)
        let reading = NotchScreenReading(inputs)
        guard reading.blackBandHeight == band, reading.blackBandHeight <= reading.topClearance else {
            throw PanelCheckError.failed("Black band \(reading.blackBandHeight) for notch \(safeTop) / bar \(bar), expected \(band)")
        }
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let hoverModel = DarvisViewModel(); hoverModel.loadPreview("idle")
    let hoverPanel = NotchPanelController()
    hoverPanel.configure(model: hoverModel)
    guard hoverPanel.panel?.appearance?.name == .darkAqua else {
        throw PanelCheckError.failed("Notch window is not dark: its popovers would show white text on a light backing")
    }
    hoverPanel.setMinimizesWhenIdle(true)
    hoverPanel.show(activate: false)
    let minimalSize = hoverPanel.size
    hoverPanel.setPointerInside(true)
    guard hoverPanel.isPeeking, hoverPanel.size.width > minimalSize.width else {
        throw PanelCheckError.failed("Hover did not reveal controls")
    }
    hoverPanel.setPointerInside(false)
    try await Task.sleep(for: .milliseconds(100))
    hoverPanel.setPointerInside(true)
    try await Task.sleep(for: .milliseconds(400))
    guard hoverPanel.isPeeking else { throw PanelCheckError.failed("Reentry failed to cancel delayed collapse") }
    hoverPanel.setPointerInside(false)
    try await Task.sleep(for: .milliseconds(400))
    guard hoverPanel.isMinimal else { throw PanelCheckError.failed("Hover exit failed to minimize") }
    hoverPanel.expand(); hoverPanel.setPointerInside(false)
    try await Task.sleep(for: .milliseconds(400))
    guard hoverPanel.isExpanded else { throw PanelCheckError.failed("Hover exit closed explicit conversation") }
    hoverPanel.collapse(); hoverPanel.setMinimizesWhenIdle(false)
    guard !hoverPanel.isMinimal, hoverPanel.size.width > minimalSize.width else {
        throw PanelCheckError.failed("Idle-size preference did not restore compact controls")
    }
    hoverPanel.hide()
    guard DarvisNotchStyle.shellOpacity(0) > DarvisNotchStyle.shellOpacity(1),
          DarvisNotchStyle.shellOpacity(-1) == DarvisNotchStyle.shellOpacity(0),
          DarvisNotchStyle.shellOpacity(2) == DarvisNotchStyle.shellOpacity(1) else {
        throw PanelCheckError.failed("Glass intensity mapping is not bounded")
    }
    guard abs(DarvisNotchStyle.shellOpacity(0.55) - (0.96 - 0.76 * 0.55)) < 0.0001,
          DarvisNotchStyle.shellOpacity(1) == DarvisNotchStyle.shellFloor,
          DarvisNotchStyle.shellOpacity(0.9) == DarvisNotchStyle.shellFloor else {
        throw PanelCheckError.failed("Glass shell lost its default or its readable floor")
    }
    print("DARVIS_NOTCH_PREFERENCES_OK: hover reveal/exit/reentry, explicit expansion retained, idle preference and bounded glass intensity")
    do {
        let model = DarvisViewModel(); model.loadPreview("idle")
        model.isDemo = false; model.isConnected = true
        let controller = NotchPanelController()
        controller.minimizesWhenIdle = false
        controller.configure(model: model)
        controller.show(expanded: false, activate: false)
        try await controller.capture(to: directory.appendingPathComponent("panel-half-open.png"), dark: true)
        controller.hide()
    }
    do {
        let model = DarvisViewModel(); model.loadPreview("idle")
        var task = TaskRecord(kind: .claude, title: "클로드 코드한테 2 더하기 3이 뭔지 숫자만 답하라고 해 줘", // copy:fixture
                              prompt: "2 더하기 3이 뭔지 숫자만 답해 줘", target: "Claude Code", status: .completed, result: "5") // copy:fixture
        task.agentConversation = true
        task.brief = AgentBriefRecord(text: "2 더하기 3이 뭔지 숫자만 답해 줘", original: "2 더하기 3", writer: nil) // copy:fixture
        model.tasks = [task]
        let controller = NotchPanelController()
        controller.configure(model: model)
        controller.show(expanded: true, activate: false)
        try await controller.capture(to: directory.appendingPathComponent("panel-short-answer.png"), dark: true)
        controller.hide()
    }
    for (name, live) in [("call-button", false), ("call-live", true)] {
        let model = DarvisViewModel(); model.loadPreview("idle")
        model.onCall = {}
        model.onNotchCall = {}
        model.isDemo = false
        model.callLive = live
        let controller = NotchPanelController()
        controller.configure(model: model)
        controller.show(expanded: true, activate: false)
        try await controller.capture(to: directory.appendingPathComponent("panel-\(name).png"), dark: true)
        controller.hide()
    }
    for (name, stage, expanded, dark) in [
        ("compact", "idle", false, false), ("compact-dark", "running", false, true),
        ("expanded", "idle", true, false), ("approval", "file-approval", true, false),
        ("result-dark", "codex-flow", true, true)
    ] {
        let model = DarvisViewModel(); model.loadPreview(stage)
        let controller = NotchPanelController()
        controller.configure(model: model)
        controller.show(expanded: expanded, activate: false)
        try await controller.capture(to: directory.appendingPathComponent("panel-\(name).png"), dark: dark)
        model.draft = "닫거나 접어도 남아야 하는 입력"
        let tasks = model.tasks
        controller.collapse(); controller.expand()
        for _ in 0..<40 where !controller.isExpanded { try await Task.sleep(for: .milliseconds(50)) }
        guard controller.isExpanded, model.draft == "닫거나 접어도 남아야 하는 입력", model.tasks == tasks else {
            throw PanelCheckError.failed("Collapse lost input or tasks (expanded \(controller.isExpanded), "
                + "draft kept \(model.draft == "닫거나 접어도 남아야 하는 입력"), tasks kept \(model.tasks == tasks))")
        }
        let shownWindows = { Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber)) }
        let windowNumbers = shownWindows()
        controller.showSettings()
        guard controller.isVisible, controller.isExpanded, model.showSettings else {
            throw PanelCheckError.failed("Settings left the notch")
        }
        controller.openConversation()
        guard controller.isVisible, controller.isExpanded, !model.showSettings,
              model.tasks == tasks, model.draft == "닫거나 접어도 남아야 하는 입력",
              shownWindows() == windowNumbers else {
            let added = NSApp.windows.filter { $0.isVisible && !windowNumbers.contains($0.windowNumber) }.map { "\(type(of: $0)) '\($0.title)'" }
            throw PanelCheckError.failed("Conversation/settings created another window or lost state (visible \(controller.isVisible), "
                + "expanded \(controller.isExpanded), settings \(model.showSettings), tasks kept \(model.tasks == tasks), "
                + "new windows \(added))")
        }
        NotificationCenter.default.post(name: AgentChatWindowController.willShow, object: nil)
        guard !controller.isExpanded else {
            throw PanelCheckError.failed("AgentChatWindowController.willShow did not collapse the expanded notch panel")
        }
        controller.openConversation()
        NotificationCenter.default.post(name: DasksDecisionWindowController.willShow, object: nil)
        guard !controller.isExpanded else {
            throw PanelCheckError.failed("DasksDecisionWindowController.willShow did not collapse the expanded notch panel")
        }
        controller.hide()
    }
    let model = DarvisViewModel(); model.loadPreview("idle")
    let controller = NotchPanelController(); controller.configure(model: model)
    controller.show(activate: false)
    model.loadPreview("codex-draft")
    model.showCodexPrompt = true
    try await Task.sleep(for: .milliseconds(300))
    guard controller.isExpanded, model.showCodexPrompt else { throw PanelCheckError.failed("Draft did not expand panel") }
    try await controller.capture(to: directory.appendingPathComponent("panel-codex-prompt.png"), dark: false, prompt: true)
    controller.hide()
    guard !controller.isVisible, !model.showCodexPrompt, model.codexDraft == nil else {
        throw PanelCheckError.failed("Closing panel did not cancel unsent draft")
    }
    let support = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-panel-support-\(UUID())", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: support) }
    TraceRecorder.isolateForTesting(in: support.appendingPathComponent("traces", isDirectory: true))
    let store = try TaskStore(directory: directory.appendingPathComponent(UUID().uuidString))
    let client = HostClient(store: store, codexExecutable: nil, allowedProjects: [], approvalDirectory: support)
    let liveModel = DarvisViewModel()
    liveModel.configure(client: client, label: "패널 갱신 검사")
    let updates = MacTaskUpdates()
    updates.start(model: liveModel, host: client)
    let livePanel = NotchPanelController()
    livePanel.configure(model: liveModel)
    livePanel.show(activate: false)
    let record = try await store.submit(.init(kind: .launchApp, prompt: "갱신 검사 · 실제 실행 없음", target: "Mac"))
    try await store.update(record.id, generation: record.generation, status: .running, progress: "노치에서 진행 중")
    func settles(_ done: () -> Bool) async throws -> Bool {
        let deadline = Deadline(seconds: 12)
        while !done() && !deadline.expired { try await Task.sleep(for: .milliseconds(200)) }
        return done()
    }
    guard try await settles({ liveModel.tasks.first?.status == .running }) else {
        throw PanelCheckError.failed("Visible notch stopped task updates")
    }
    livePanel.hide()
    try await store.update(record.id, generation: record.generation, status: .completed, result: "갱신 완료")
    guard try await settles({ liveModel.tasks.first?.status == .completed }) else {
        throw PanelCheckError.failed("Hidden panel stopped task updates")
    }
    livePanel.show()
    guard liveModel.tasks.first?.status == .completed, liveModel.tasks.first?.result == "갱신 완료" else {
        throw PanelCheckError.failed("Hidden panel stopped task updates")
    }
    withExtendedLifetime(updates) {}
    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Darvis 패널" }),
          let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) else {
        throw PanelCheckError.failed("Missing visible panel for Escape")
    }
    window.sendEvent(escape)
    guard !livePanel.isVisible else { throw PanelCheckError.failed("Escape did not hide panel") }
    let motionModel = DarvisViewModel(); motionModel.loadPreview("codex-flow")
    let motionPanel = NotchPanelController(); motionPanel.configure(model: motionModel)
    motionPanel.show(activate: false)
    try await motionPanel.captureMotion(to: directory.appendingPathComponent("motion"))
    motionPanel.hide()
    print("DARVIS_PANEL_CHECK_OK: safe frames, retained input/tasks, single-window conversation/settings, visible prompt sheet, unsent draft cancellation, six renders, updates with panel visible and hidden, Escape event")
}
