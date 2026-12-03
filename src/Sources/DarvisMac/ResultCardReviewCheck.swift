import AppKit
import DarvisCore
import DarvisUI

@MainActor func checkResultCardReview(to directory: URL) async throws {
    func settle(_ ms: Int = 600) async throws { try await Task.sleep(for: .milliseconds(ms)) }
    func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw PanelCheckError.failed(message) }
        print("PASS: \(message)")
    }
    let controller = ResultCardController()
    controller.duration = .seconds(60)
    defer { controller.dismiss(animated: false) }
    func capture(_ name: String) async throws {
        guard let window = controller.visibleWindow else { throw PanelCheckError.failed("no result card window for \(name)") }
        try await captureNativeWindow(window, to: directory.appendingPathComponent(name))
    }

    var task = TaskRecord(kind: .codex, title: "calc.py에 mul 추가", prompt: "calc.py에 mul 추가", target: "Codex", status: .completed)
    task.agentOutcome = .succeeded
    task.crossReview = .init(state: .pending)
    controller.show(ResultCard.Card(task), on: NSScreen.main, reduceMotion: true) { _ in }
    try await settle()
    try expect(controller.card?.reviewLine == "Claude Code 리뷰 중", "review: the card shows Claude Code 리뷰 중 under the title")
    try await capture("review-1-pending.png")
    task.crossReview = .init(state: .clean, reviewTaskID: UUID())
    if let next = ResultCard.refreshed(controller.card, in: [task]) { controller.update(next) }
    try await settle(300)
    try expect(controller.card?.reviewLine == "Claude Code 리뷰 · 문제 없음" && controller.visibleWindow != nil,
               "review: the card up changes to 문제 없음 in place")
    try await capture("review-2-clean.png")
    var failed = task
    failed.agentOutcome = .failed
    failed.crossReview = nil
    controller.show(ResultCard.Card(failed), on: NSScreen.main, reduceMotion: true) { _ in }
    try await settle()
    try expect(controller.card?.text == "✗ calc.py에 mul 추가 · 실패" && controller.card?.reviewLine == nil,
               "review: a reported failure says 실패 and gets no review line")
    try await capture("review-3-reported-failure.png")

    let group = UUID(), turn = UUID()
    let answers = ["CODEX: 카드형 목업. 항목을 카드로 묶어 한눈에 봐요.", "CLAUDE: 목록형 목업. 설정이 많아도 위아래로 훑기 쉬워요."] // copy:fixture
    let entries: [TaskRecord] = [(TaskKind.codex, "Codex"), (TaskKind.claude, "Claude Code")].enumerated().map { slot, agent in
        var entry = TaskRecord(kind: agent.0, title: "설정 화면 목업", prompt: "설정 화면 목업", target: agent.1, status: .completed) // copy:fixture
        entry.result = answers[slot]; entry.agentOutcome = .succeeded; entry.dispatchedBy = turn
        entry.compare = CompareMark(group: group, slot: slot, size: 2, question: "설정 화면 목업 두 개 비교해 줘") // copy:fixture
        entry.compareOutcome = CompareOutcome(synthesis: "A(Codex)는 카드형이라 한눈에 보여요, B(Claude Code)는 목록형이라 항목이 많아도 훑기 쉬워요. 저는 B를 추천해요 (설정이 계속 늘어날 거라서).", // copy:fixture
                                              recommended: 1, summarizedAt: Date())
        return entry
    }
    guard let run = CompareRun.groups(entries).first else { throw PanelCheckError.failed("compare: no run") }
    let compareCard = ResultCard.Card(compare: run, turnExists: false)
    controller.show(compareCard, on: NSScreen.main, reduceMotion: true) { _ in }
    try await settle()
    try expect(controller.card == compareCard && compareCard.rows.count == 2 && controller.visibleWindow?.frame.height == compareCard.height,
               "compare: two agent rows and the synthesis in a card \(Int(compareCard.height)) pt high")
    try await capture("compare-1.png")

    guard let folder = ProcessInfo.processInfo.environment["DARVIS_RESULT_CARD_STORE"] else { return }
    let store = try TaskStore(directory: URL(fileURLWithPath: folder, isDirectory: true))
    let records = await store.all()
    let summaries = ResultCard.summaries(in: records)
    for (index, group) in summaries.enumerated() {
        let card = ResultCard.Card(group: group, turnExists: records.contains { $0.id == group.turn })
        controller.show(card, on: NSScreen.main, reduceMotion: true) { _ in }
        try await settle()
        try expect(controller.card == card && controller.visibleWindow?.frame.height == card.height,
                   "stored: summary \(index + 1) shows \(card.rows.count) rows in a card \(Int(card.height)) pt high")
        print("stored summary \(index + 1): \(card.text) / \(card.reviewLine ?? "-")")
        card.rows.forEach { print("  row: \($0.text)") }
        try await capture("summary-\(index + 1).png")
    }
    let grouped = records.filter { CodingFanIn.grouped($0, in: records) }
    if !summaries.isEmpty { try expect(ResultCard.ungrouped(grouped, in: records).isEmpty, "stored: the group's tasks get no card of their own") }
    let builds = ResultCard.ungrouped(records, in: records).filter { $0.kind.isCodingAgent && $0.reviewOf == nil && ($0.crossReview != nil || $0.agentOutcome == .failed) }
    try expect(!builds.isEmpty || !summaries.isEmpty, "stored: the store holds a build task with a review, or a dispatched group")
    for (index, build) in builds.enumerated() {
        controller.show(ResultCard.Card(build), on: NSScreen.main, reduceMotion: true) { _ in }
        try await settle()
        print("stored card \(index + 1): \(controller.card?.text ?? "-") / \(controller.card?.reviewLine ?? "-")")
        try await capture("stored-\(index + 1).png")
    }
}
