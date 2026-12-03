import AppKit
import DarvisCore
import DarvisUI

@MainActor func checkResultCardAttention(to directory: URL) async throws {
    func settle(_ ms: Int = 700) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw PanelCheckError.failed(message) }
        print("PASS: \(message)")
    }
    let defaults = UserDefaults.standard
    let keys = [ResultCard.storageKey, ResultCard.modeKey, AnswerStrip.storageKey]
    let saved = keys.map { defaults.object(forKey: $0) }
    defer {
        for (key, value) in zip(keys, saved) {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }
    keys.forEach(defaults.removeObject(forKey:))
    defaults.set(false, forKey: AnswerStrip.storageKey)

    let model = DarvisViewModel()
    model.loadPreview("idle")
    let panel = NotchPanelController()
    panel.configure(model: model, forceReduceMotion: true, previewNotch: CGSize(width: 180, height: 32))
    panel.setMinimizesWhenIdle(true)
    panel.ignoresSystemPointer = true
    var answers: [(UUID, AttentionVerdict.Answer)] = []
    panel.onSpotAnswer = { answers.append(($0, $1)) }
    panel.show(activate: false)
    defer { panel.hide(); panel.resultCard.dismiss(animated: false) }
    guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Darvis 패널" }) else {
        throw PanelCheckError.failed("attention: missing panel")
    }
    try await settle()

    func build(_ title: String) -> TaskRecord {
        var task = TaskRecord(kind: .codex, title: title, prompt: title, target: "Codex", projectPath: "/tmp/attention-check", status: .running)
        task.steps = [AgentStep(kind: .edit, tool: "Edit", detail: "Grid.swift")]
        return task
    }
    var tasks: [TaskRecord] = []
    func put(_ task: TaskRecord) async throws {
        if let index = tasks.firstIndex(where: { $0.id == task.id }) { tasks[index] = task } else { tasks.append(task) }
        model.tasks = tasks
        try await settle(500)
    }
    func finish(_ title: String, verdict: AttentionVerdict?) async throws -> TaskRecord {
        var task = build(title)
        try await put(task)
        task.status = .completed
        task.agentOutcome = .succeeded
        task.result = "고쳤어요." // copy:fixture
        task.crossReview = CrossReviewState(state: .pending)
        task.updatedAt = Date()
        try await put(task)
        try expect(panel.resultCard.card == nil, "attention: '\(title)' ended; 봐야 할 것만 waits for the verdict, no card yet")
        task.crossReview = CrossReviewState(state: .clean, reviewTaskID: UUID())
        task.workReceipt = WorkReceipt(count: 1, added: 3, removed: 1, paths: ["Grid.swift"], preRun: [], whole: true)
        task.attention = verdict
        try await put(task)
        return task
    }

    func finishOpen(_ title: String, verdict: AttentionVerdict) async throws -> TaskRecord {
        var task = build(title)
        try await put(task)
        task.status = .completed; task.agentOutcome = .succeeded; task.result = "고쳤어요."; task.updatedAt = Date() // copy:fixture
        task.crossReview = CrossReviewState(state: .clean, reviewTaskID: UUID())
        try await put(task)
        task.workReceipt = WorkReceipt(count: 1, added: 3, removed: 1, paths: ["Grid.swift"], preRun: [], whole: true)
        task.attention = verdict
        try await put(task)
        return task
    }

    let look = try await finish("그리드 3칸", verdict: AttentionVerdict(kind: .look, reason: .riskFile, judgedAt: Date()))
    let lookCard = try unwrapCard(panel.resultCard.card, "attention: a look verdict pops a card")
    try expect(lookCard.taskID == look.id && lookCard.action == "위험 파일" && lookCard.text == "✓ 그리드 3칸 · 위험 파일" && !lookCard.asksSpot,
               "attention: look pops with its reason as the action ('\(lookCard.text)')")
    try await captureNativeWindow(try unwrapCard(panel.resultCard.visibleWindow, "look window"), to: directory.appendingPathComponent("attention-1-look.png"))
    panel.resultCard.dismiss(animated: false)

    let spot = try await finish("로그인 버튼 색", verdict: AttentionVerdict(kind: .spot, judgedAt: Date()))
    let spotCard = try unwrapCard(panel.resultCard.card, "attention: a spot verdict pops a card")
    let spotWindow = try unwrapCard(panel.resultCard.visibleWindow, "spot window")
    try expect(spotCard.taskID == spot.id && spotCard.asksSpot && spotCard.action == "확인"
               && abs(spotWindow.frame.height - (ResultCard.size.height + ResultCard.spotButtonsHeight)) < 1,
               "attention: spot pops with 확인 and room for 괜찮음 / 문제 있음 (\(Int(spotWindow.frame.height)) pt)")
    try await captureNativeWindow(spotWindow, to: directory.appendingPathComponent("attention-2-spot.png"))
    panel.resultCard.answer(.ok)
    var answered = spot
    answered.attention = AttentionVerdict(kind: .spot, answer: .ok, answeredAt: Date(), judgedAt: Date())
    try await put(answered)
    try expect(answers.count == 1 && answers[0].0 == spot.id && answers[0].1 == .ok && panel.resultCard.card == nil && !panel.isExpanded,
               "attention: 괜찮음 goes to the host and the card leaves; the panel stays folded")

    let problem = try await finish("설정 저장", verdict: AttentionVerdict(kind: .spot, judgedAt: Date()))
    try expect(panel.resultCard.card?.taskID == problem.id && panel.resultCard.card?.asksSpot == true, "attention: a second spot pops")
    panel.resultCard.answer(.problem)
    try await settle(900)
    try expect(answers.count == 2 && answers[1].0 == problem.id && answers[1].1 == .problem && panel.resultCard.card == nil
               && panel.isExpanded && panel.selectedTaskID == problem.id,
               "attention: 문제 있음 goes to the host, the card leaves and the panel opens on the task")
    panel.collapse()
    try await settle(900)

    panel.selectedTaskID = problem.id
    panel.expand()
    try await settle(900)
    let waiting = try await finishOpen("아이콘 크기", verdict: AttentionVerdict(kind: .spot, judgedAt: Date()))
    try expect(panel.resultCard.card == nil, "attention: a spot verdict while the panel is open shows no card yet")
    panel.collapse()
    try await settle(900)
    try expect(panel.resultCard.card?.taskID == waiting.id && panel.resultCard.card?.asksSpot == true,
               "attention: once the panel folds the waiting spot check pops with its buttons")
    panel.resultCard.answer(.ok)
    try await settle(400)

    let quiet = try await finish("README 오타", verdict: AttentionVerdict(kind: .quiet, judgedAt: Date()))
    try expect(panel.resultCard.card == nil, "attention: quiet does not pop")
    try expect(Set(Attention.quietToday(model.tasks).map(\.id)) == [quiet.id, answered.id],
               "attention: 오늘 혼자 끝난 일 lists the quiet run and the spot answered 괜찮음")
    panel.selectedTaskID = quiet.id
    panel.expand()
    try await settle(1200)
    try await captureNativeWindow(window, to: directory.appendingPathComponent("attention-3-quiet-row.png"),
                                  crop: CGRect(x: 0, y: 0, width: panel.expandedSize.width, height: panel.expandedSize.height))
    panel.collapse()
    try await settle(900)

    defaults.set(ResultCard.Mode.all.rawValue, forKey: ResultCard.modeKey)
    var all = build("빌드 경고")
    try await put(all)
    all.status = .completed; all.agentOutcome = .succeeded; all.result = "고쳤어요."; all.updatedAt = Date() // copy:fixture
    try await put(all)
    try expect(panel.resultCard.card?.taskID == all.id && panel.resultCard.card?.text == "✓ 빌드 경고 · 결과 보기",
               "attention: 모두 pops a lone finished run at its end")
    panel.resultCard.dismiss(animated: false)
    defaults.removeObject(forKey: ResultCard.modeKey)

    defaults.set(false, forKey: ResultCard.storageKey)
    _ = try await finish("캐시 정리", verdict: AttentionVerdict(kind: .look, reason: .bigChange, judgedAt: Date()))
    try expect(panel.resultCard.card == nil, "attention: with result cards off a look verdict pops nothing")
    defaults.removeObject(forKey: ResultCard.storageKey)
    model.tasks = []
    try await settle(300)
}

private func unwrapCard<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw PanelCheckError.failed(message) }
    return value
}
