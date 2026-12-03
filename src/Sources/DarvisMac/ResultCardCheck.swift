import AppKit
import DarvisCore
import DarvisUI

@MainActor func checkResultCard(to directory: URL) async throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let defaults = UserDefaults.standard
    let keys = [ResultCard.storageKey, ResultCard.modeKey, AnswerStrip.storageKey, AgentLiveLine.storageKey, BubbleBar.storageKey,
                NotchSatellites.storageKey, NotchVisibility.externalKey]
    let saved = keys.map { defaults.object(forKey: $0) }
    defer {
        for (key, value) in zip(keys, saved) {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }
    keys.forEach(defaults.removeObject(forKey:))
    defaults.set(ResultCard.Mode.all.rawValue, forKey: ResultCard.modeKey)
    defaults.set(false, forKey: AnswerStrip.storageKey)
    defaults.set(AgentLiveLine.Mode.bubble.rawValue, forKey: AgentLiveLine.storageKey)

    for (name, notch, reduced) in [("hardware", CGSize(width: 180, height: 32), false), ("external", CGSize.zero, false),
                                   ("reduced", CGSize.zero, true)] {
        let model = DarvisViewModel()
        model.loadPreview("idle")
        func agent(_ title: String, _ status: TaskStatus, kind: TaskKind = .claude) -> TaskRecord {
            var task = TaskRecord(kind: kind, title: title, prompt: title, target: kind == .codex ? "Codex" : "Claude Code", status: status,
                                  createdAt: Date().addingTimeInterval(-70)) // pattern-ok:
            task.agentConversation = true
            task.steps = [AgentStep(kind: .edit, tool: "Edit", detail: "Grid.swift")]
            return task
        }
        let old = agent("예전 작업", .completed)
        model.tasks = [old]
        let panel = NotchPanelController()
        panel.configure(model: model, forceReduceMotion: reduced, previewNotch: notch)
        panel.setMinimizesWhenIdle(true)
        panel.ignoresSystemPointer = true
        panel.clicksTakeKey = true
        var stops: [UUID] = []
        panel.cancelHook = { task in stops.append(task.id); model.markStopRequested(task.id); return true }
        panel.show(activate: false)
        defer { panel.hide(); panel.resultCard.dismiss(animated: false) }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Darvis 패널" }) else {
            throw PanelCheckError.failed("Missing result card panel")
        }
        func settle(_ ms: Int = 700) async throws { try await Task.sleep(for: .milliseconds(ms)) }
        try await settle()
        try expect(panel.resultCard.card == nil, "\(name): a task finished before the notch looked brings no card")
        guard let screen = window.screen else { throw PanelCheckError.failed("Missing screen") }

        var running = agent("그리드 3칸으로 바꾸기", .running)
        model.tasks = [old, running]
        panel.selectedTaskID = running.id
        panel.expand()
        try await settle(1000)
        try expect(!model.isStopping(running), "\(name): a running agent is not stopping")
        model.markStopRequested(running.id)
        try await settle(400)
        try expect(model.isStopping(running), "\(name): after ■ the agent card says 멈추는 중… with the button dimmed")
        try await captureNativeWindow(window, to: directory.appendingPathComponent("\(name)-1-stopping-card.png"),
                                      crop: CGRect(x: 0, y: 0, width: panel.expandedSize.width, height: 260))
        running.status = .cancelling
        model.tasks = [old, running]
        try await settle(200)
        try expect(model.isStopping(running), "\(name): still stopping while the host reports it cancelling")
        running.status = .cancelled
        model.tasks = [old, running]
        try await settle(300)
        try expect(!model.isStopping(running) && panel.resultCard.card == nil,
                   "\(name): once cancelled it is no longer stopping, and a stop brings no result card")
        panel.collapse()
        try await settle(900)

        var second = agent("테스트 고치기", .running, kind: .codex)
        model.tasks = [old, running, second]
        try await settle(900)
        panel.bubbleClicked(second.id, side: 1)
        try await settle()
        panel.barStop()
        try await settle(300)
        try expect(stops == [second.id] && panel.bar.map(BubbleBar.text) == AgentStop.stoppingText && model.isStopping(second),
                   "\(name): ■ in the bubble bar asks to stop and says 멈추는 중…")
        panel.closeBar()
        try await settle(300)
        panel.bubbleClicked(second.id, side: 1)
        try await settle(300)
        try expect(panel.bar?.phase == .stopping && NotchPanelController.barButtons(panel.bar!).isEmpty,
                   "\(name): reopened while stopping, the bar keeps 멈추는 중… and offers no second ■")
        model.markStopFailed(second.id)
        try await settle(300)
        try expect(!model.isStopping(second) && panel.bar?.phase == .asking && panel.bar.map(NotchPanelController.barButtons) == ["■ 멈춤", "열기"],
                   "\(name): a failed stop request turns the open bar's 멈추는 중… back into 멈춤 / 열기 (\(panel.bar.map(NotchPanelController.barButtons) ?? []))")
        panel.barStop()
        try await settle(300)
        try expect(stops == [second.id, second.id] && panel.bar?.phase == .stopping && model.isStopping(second),
                   "\(name): ■ can be pressed again; 멈추는 중… again")
        stops.removeLast()
        panel.closeBar()
        second.status = .running
        model.markStopRequested(second.id)
        model.tasks = [old, running, second]
        try await settle(300)

        second.status = .completed
        second.result = "실패하던 테스트 2개를 고쳤어요." // copy:fixture
        model.tasks = [old, running, second]
        try await settle(80)
        let arriving = try unwrap(panel.resultCard.visibleWindow, "\(name): the card's window is up")
        try await captureNativeWindow(arriving, to: directory.appendingPathComponent("\(name)-2-card-arriving.png"))
        try await settle(600)
        let card = try unwrap(panel.resultCard.card, "\(name): a card for the finished task")
        try expect(card.taskID == second.id && card.success && card.text == "✓ 테스트 고치기 · 결과 보기",
                   "\(name): the card says '\(card.text)'")
        let cardWindow = try unwrap(panel.resultCard.visibleWindow, "\(name): the card shows")
        let visible = screen.visibleFrame
        let frame = cardWindow.frame
        try expect(visible.contains(frame) && abs(frame.maxX - visible.maxX) < 1 && abs(frame.minY - (visible.minY + ResultCard.margin)) < 1,
                   "\(name): bottom right inside the visible frame, clear of the Dock (\(frame) in \(visible))")
        try expect(!cardWindow.isKeyWindow && !cardWindow.canBecomeKey && !window.isKeyWindow && !panel.isExpanded,
                   "\(name): the card does not take the keyboard; the panel stays folded")
        try await captureNativeWindow(cardWindow, to: directory.appendingPathComponent("\(name)-3-card.png"))

        func click(_ window: NSWindow, at point: CGPoint) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    window.sendEvent(event)
                }
            }
        }
        let closePoint = CGPoint(x: ResultCard.size.width - 8 - 14, y: ResultCard.size.height / 2)
        click(cardWindow, at: closePoint)
        try expect(!cardWindow.isKeyWindow, "\(name): clicking × does not make the card key")
        try await settle(500)
        try expect(panel.resultCard.card == nil && panel.resultCard.visibleWindow == nil && !panel.isExpanded,
                   "\(name): × closes the card; the panel stays folded")

        var third = agent("README 정리", .running)
        model.tasks = [old, running, second, third]
        try await settle(400)
        third.status = .failed
        third.error = "권한이 없어요." // copy:fixture
        model.tasks = [old, running, second, third]
        try await settle(700)
        let failed = try unwrap(panel.resultCard.card, "\(name): a failure brings a card too")
        try expect(failed.text == "✗ README 정리 · 확인" && !failed.success, "\(name): the failure card says '\(failed.text)'")
        try await captureNativeWindow(try unwrap(panel.resultCard.visibleWindow, "card window"),
                                      to: directory.appendingPathComponent("\(name)-4-card-failed.png"))
        click(try unwrap(panel.resultCard.visibleWindow, "card window"), at: CGPoint(x: 60, y: ResultCard.size.height / 2))
        try await settle(900)
        try expect(panel.isExpanded && panel.selectedTaskID == third.id && panel.resultCard.card == nil,
                   "\(name): clicking the card opens the panel on that task and the card leaves")

        var fourth = agent("빌드 확인", .running)
        model.tasks = [old, running, second, third, fourth]
        try await settle(300)
        fourth.status = .completed
        model.tasks = [old, running, second, third, fourth]
        try await settle(500)
        try expect(panel.resultCard.card == nil, "\(name): finished while the panel is open: no card")
        panel.collapse()
        try await settle(900)

        var chat = TaskRecord(kind: .conversation, title: "날씨", prompt: "날씨", target: "Darvis", status: .running)
        model.tasks = [old, running, second, third, fourth, chat]
        try await settle(300)
        chat.status = .completed
        model.tasks = [old, running, second, third, fourth, chat]
        try await settle(500)
        try expect(panel.resultCard.card == nil, "\(name): a conversation answer brings no card")

        defaults.set(false, forKey: ResultCard.storageKey)
        var fifth = agent("린트 돌리기", .running)
        model.tasks = [old, fifth]
        try await settle(300)
        fifth.status = .completed
        model.tasks = [old, fifth]
        try await settle(500)
        try expect(panel.resultCard.card == nil, "\(name): with 작업이 끝나면 결과 카드 off: no card")
        defaults.removeObject(forKey: ResultCard.storageKey)

        if name == "external" {
            var sixth = agent("배포 준비", .running)
            model.tasks = [old, sixth]
            try await settle(300)
            sixth.status = .completed
            model.tasks = [old, sixth]
            try await settle(500)
            try expect(panel.resultCard.card != nil, "\(name): another card")
            try await Task.sleep(for: .seconds(13))
            try expect(panel.resultCard.card != nil, "\(name): still there after 13.5 s")
            try await Task.sleep(for: .seconds(2.5))
            try expect(panel.resultCard.card == nil && panel.resultCard.visibleWindow == nil, "\(name): gone after 15 s")
        }

        defaults.set(true, forKey: AnswerStrip.storageKey)
        var stripped = agent("테스트 더 고치기", .running, kind: .codex)
        stripped.agentConversation = false
        model.tasks = [old, stripped]
        try await settle(400)
        stripped.status = .completed
        stripped.result = "테스트 1개를 더 고쳤어요." // copy:fixture
        stripped.updatedAt = Date()
        model.tasks = [old, stripped]
        try await settle(700)
        try expect(panel.strip?.taskID == stripped.id && panel.strip?.text == "Codex 완료 · 테스트 1개를 더 고쳤어요." // copy:fixture
                       && panel.resultCard.card == nil && panel.resultCard.visibleWindow == nil,
                   "\(name): strip on, folded notch: the line says '\(panel.strip?.text ?? "-")' and no result card shows")
        try await captureNativeWindow(window, to: directory.appendingPathComponent("\(name)-5-strip-no-card.png"),
                                      crop: CGRect(x: max(0, panel.visibleRect.midX - 380), y: 0, width: 760, height: 56))
        try await Task.sleep(for: AnswerStrip.duration + .milliseconds(600))
        try expect(panel.strip == nil && panel.resultCard.card == nil, "\(name): after the line folds, still no card for that task")

        var strippedFail = agent("문서 고치기", .running)
        model.tasks = [old, stripped, strippedFail]
        try await settle(400)
        strippedFail.status = .failed
        strippedFail.error = "권한이 없어요." // copy:fixture
        strippedFail.updatedAt = Date()
        model.tasks = [old, stripped, strippedFail]
        try await settle(700)
        try expect(panel.strip?.taskID == strippedFail.id && panel.strip?.failed == true && panel.resultCard.card == nil,
                   "\(name): strip on, a failure: the line takes it and no card shows")
        try await Task.sleep(for: AnswerStrip.duration + .milliseconds(600))

        let holder = agent("빌드 기다리기", .running, kind: .codex)
        var first = agent("린트 고치기", .running)
        var next = agent("타입 고치기", .running)
        model.tasks = [old, holder, first, next]
        try await settle(400)
        panel.bubbleClicked(holder.id, side: 1)
        try await settle(500)
        try expect(panel.bar != nil, "\(name): the bar is open on the running agent")
        first.status = .completed
        first.result = "린트를 고쳤어요." // copy:fixture
        first.updatedAt = Date()
        model.tasks = [old, holder, first, next]
        try await settle(500)
        try expect(panel.strip == nil && panel.resultCard.card == nil, "\(name): a finish behind the open bar waits for the line, no card")
        next.status = .completed
        next.result = "타입 오류를 고쳤어요." // copy:fixture
        next.updatedAt = Date()
        model.tasks = [old, holder, first, next]
        try await settle(500)
        try expect(panel.resultCard.card?.taskID == first.id, "\(name): the second finish replaces the waiting line; the first task gets its card")
        panel.closeBar()
        try await settle(700)
        try expect(panel.strip?.taskID == next.id && panel.resultCard.card?.taskID == first.id,
                   "\(name): after the bar folds the second task's line shows, and no card for it")
        try await Task.sleep(for: AnswerStrip.duration + .milliseconds(600))
        panel.resultCard.dismiss(animated: false)

        if name == "external" {
            defaults.set(NotchVisibility.External.never.rawValue, forKey: NotchVisibility.externalKey)
            var tucked = agent("로그 정리", .running)
            model.tasks = [old, tucked]
            try await settle(700)
            tucked.status = .completed
            tucked.result = "로그를 정리했어요." // copy:fixture
            tucked.updatedAt = Date()
            model.tasks = [old, tucked]
            try await settle(700)
            try expect(panel.resultCard.card?.taskID == tucked.id, "\(name): 말할 때만 keeps the notch away: the result card is the notice")
            try await Task.sleep(for: AnswerStrip.duration + .milliseconds(600))
            panel.resultCard.dismiss(animated: false)
            defaults.removeObject(forKey: NotchVisibility.externalKey)
            try await settle()
        }

        var hiddenDone = agent("배포 확인", .running)
        model.tasks = [old, hiddenDone]
        try await settle(400)
        panel.hide()
        try await settle(300)
        hiddenDone.status = .completed
        hiddenDone.result = "배포를 확인했어요." // copy:fixture
        hiddenDone.updatedAt = Date()
        model.tasks = [old, hiddenDone]
        try await settle(700)
        try expect(!panel.isVisible && panel.strip == nil && panel.resultCard.card?.taskID == hiddenDone.id,
                   "\(name): strip on, notch hidden: the result card is the notice")
        panel.resultCard.dismiss(animated: false)
        panel.show(activate: false)
        defaults.set(false, forKey: AnswerStrip.storageKey)
        try await settle()

        model.tasks = []
        try await settle(300)
    }
    try await checkResultCardReview(to: directory)
    try await checkResultCardAttention(to: directory)
    print("DARVIS_RESULT_CARD_OK: ■ shows 멈추는 중… (dimmed) until the task ends in the card and the bubble bar; finished agents while folded slide a ✓/✗ card in at the bottom right inside the visible frame, never key, × closes, click opens the task, 15 s auto-hide; none while open, for old tasks, stops, conversations or with the setting off; with the answer line on, the folded notch's line is the one notice and the card comes only while the notch is hidden; on hardware/external/Reduce Motion")
}

private func expect(_ condition: Bool, _ message: String) throws {
    guard condition else { throw PanelCheckError.failed(message) }
    print("PASS: \(message)")
}

private func unwrap<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw PanelCheckError.failed(message) }
    return value
}
