import Foundation
import DarvisCore
import DarvisUI

@MainActor
func decisionTrayCheck() async throws {
    let now = Date(timeIntervalSince1970: 1_796_400_000)

    let empty = DecisionTray.snapshot(.init(now: now))
    try require(!empty.hasWaiting && !empty.hasActionable && empty.items.isEmpty && empty.front == nil,
                "empty input must produce an empty tray")

    let activeAsk = AgentInbox.Ask(
        id: "ask-1",
        request: .init(agent: .claude, sessionID: "sess-1", cwd: "/Users/alex/Projects/darvis", tool: "Bash", detail: "swift test"),
        createdAt: now.addingTimeInterval(-30),
        expiresAt: now.addingTimeInterval(300)
    )
    let expiredAsk = AgentInbox.Ask(
        id: "ask-expired",
        request: .init(agent: .claude, sessionID: "sess-exp", cwd: "/Users/alex/Projects/darvis", tool: "Bash", detail: "echo old"),
        createdAt: now.addingTimeInterval(-900),
        expiresAt: now.addingTimeInterval(-10)
    )
    let decisionAsk = AgentInbox.Ask(
        id: "ask-dec",
        request: .init(agent: .claude, sessionID: "sess-dec", cwd: "/Users/alex/Projects/darvis", tool: "decision", detail: "PR #980 머지 준비됨", title: "출시 PR 머지"),
        createdAt: now.addingTimeInterval(-60),
        expiresAt: now.addingTimeInterval(3600)
    )

    var approvalTask = TaskRecord(
        kind: .codex, title: "결제 모듈 수정", prompt: "고쳐줘", target: "Codex", projectPath: "/Users/alex/Projects/pay",
        status: .awaitingApproval, createdAt: now.addingTimeInterval(-120), updatedAt: now.addingTimeInterval(-45)
    )
    approvalTask.pendingApproval = CodexApprovalRequest(
        kind: .fileChange,
        reason: "결제 키 설정 수정",
        files: [CodexFileChange(path: "Config.swift", operation: "update", diff: "+let a = 1")],
        expiresAt: now.addingTimeInterval(600)
    )

    var inputTask = TaskRecord(
        kind: .claude, title: "온보딩 문구", prompt: "다듬어줘", target: "Claude Code", projectPath: "/Users/alex/Projects/darvis",
        status: .awaitingInput, createdAt: now.addingTimeInterval(-100), updatedAt: now.addingTimeInterval(-20)
    )
    inputTask.pendingInput = CodexInputRequest(
        questions: [CodexInputQuestion(id: "q1", header: "톤", question: "짧은 문구로 갈까요?", options: [], allowsFreeText: true)],
        isBlocking: true,
        expiresAt: now.addingTimeInterval(900)
    )

    var expiredApprovalTask = TaskRecord(
        kind: .codex, title: "만료된 승인", prompt: "테스트", target: "Codex",
        status: .awaitingApproval, createdAt: now.addingTimeInterval(-900), updatedAt: now.addingTimeInterval(-700)
    )
    expiredApprovalTask.pendingApproval = CodexApprovalRequest(
        kind: .command, command: "echo old", cwd: "/Users/alex/Projects/darvis",
        expiresAt: now.addingTimeInterval(-5)
    )

    var expiredInputTask = TaskRecord(
        kind: .claude, title: "만료된 질문", prompt: "질문", target: "Claude Code",
        status: .awaitingInput, createdAt: now.addingTimeInterval(-900), updatedAt: now.addingTimeInterval(-700)
    )
    expiredInputTask.pendingInput = CodexInputRequest(
        questions: [CodexInputQuestion(id: "q-exp", header: "만료", question: "오래된 질문", options: [], allowsFreeText: true)],
        isBlocking: true,
        expiresAt: now.addingTimeInterval(-1)
    )

    var missionTask = TaskRecord(
        kind: .conversation, title: "경쟁사 가격 조사", prompt: "조사해줘", target: "Darvis",
        status: .running, createdAt: now.addingTimeInterval(-90), updatedAt: now.addingTimeInterval(-10)
    )
    missionTask.mission = MissionState(goal: "가격 조사", browser: "chrome", needsPerson: MissionState.loginNeeded)

    var quietTask = TaskRecord(
        kind: .codex, title: "오타 수정", prompt: "오타 고쳐줘", target: "Codex",
        status: .completed, createdAt: now.addingTimeInterval(-600), updatedAt: now.addingTimeInterval(-120)
    )
    quietTask.attention = AttentionVerdict(kind: .quiet, judgedAt: now.addingTimeInterval(-110))

    let dasksCard = DasksCard(id: "darvis.t-tray", title: "결재함 확인", status: "blocked-on-user", needsUser: "안 A / B 선택")
    let dasksAsk = DasksAsk(
        card: dasksCard.id,
        text: "어느 안으로 갈까요?",
        options: [.init(key: "A", text: "통합 결재함")],
        rec: .init(key: "A", why: "한 번에 확인"),
        request: .init(card: dasksCard.id, ask: "q", revision: 1, scope: "s", choices: ["A", "B"])
    )
    let dasksTurn = DasksTurn(card: dasksCard, kind: .decide, ask: "안 A / B 선택", askFull: "안 A / B 선택", boardAsk: dasksAsk)

    let waitingGoal = Goal(
        title: "iOS 출시 준비", doneWhen: "TestFlight 업로드", status: .active, waitingOnAlex: true,
        nextStep: "스크린샷 확정", projectPath: "/Users/alex/Projects/darvis",
        createdAt: now.addingTimeInterval(-3600), updatedAt: now.addingTimeInterval(-50)
    )
    let runningGoal = Goal(
        title: "백그라운드 목표", doneWhen: "완료", status: .active, waitingOnAlex: false,
        createdAt: now.addingTimeInterval(-3600), updatedAt: now.addingTimeInterval(-50)
    )

    let coveredSession = AgentInbox.Session(
        agent: .claude, sessionID: "sess-1", cwd: "/Users/alex/Projects/darvis",
        state: .blocked, message: "covered", lastSeen: now.addingTimeInterval(-10), stateSince: now.addingTimeInterval(-20)
    )
    let freeSession = AgentInbox.Session(
        agent: .codex, sessionID: "sess-2", cwd: "/Users/alex/Projects/everest",
        state: .waiting, message: "답 기다림", lastSeen: now.addingTimeInterval(-15), stateSince: now.addingTimeInterval(-25)
    )
    let staleSession = AgentInbox.Session(
        agent: .codex, sessionID: "sess-stale", cwd: "/Users/alex/Projects/old",
        state: .waiting, message: "오래됨", lastSeen: now.addingTimeInterval(-3600), stateSince: now.addingTimeInterval(-3600)
    )

    let redundantOffer = PlateOffer(
        id: PlateOfferRule.waitingID, kind: .waitingCards, tag: "내 차례",
        question: "내 차례 볼까요?", reason: "카드 1개", action: .openWaitingList
    )

    let tray = DecisionTray.snapshot(.init(
        tasks: [approvalTask, inputTask, expiredApprovalTask, expiredInputTask, missionTask, quietTask],
        asks: [activeAsk, expiredAsk, decisionAsk],
        sessions: [coveredSession, freeSession, staleSession],
        dasks: [dasksTurn],
        goals: [waitingGoal, runningGoal],
        offer: redundantOffer,
        now: now
    ))

    try require(tray.hasWaiting && tray.hasActionable, "tray with waiting items must be actionable")
    try require(tray.count == 8, "expected 8 deduplicated active items, got \(tray.count): \(tray.items.map(\.id))")
    try require(!tray.items.contains { $0.id == "ask:ask-expired" }, "expired ask must be dropped")
    try require(!tray.items.contains { $0.id == "approval:\(expiredApprovalTask.id.uuidString)" }, "expired approval must be dropped")
    try require(!tray.items.contains { $0.id == "input:\(expiredInputTask.id.uuidString)" }, "expired input must be dropped")
    try require(tray.nextExpiry == activeAsk.expiresAt, "nextExpiry should be the earliest future expiry (activeAsk +300s), got \(String(describing: tray.nextExpiry))")
    try require(!tray.items.contains { $0.id == "session:claude:sess-1" }, "session covered by ask must be deduplicated")
    try require(!tray.items.contains { $0.id == "session:codex:sess-stale" }, "stale session must be dropped")
    try require(tray.offer == nil, "waitingCards offer must be omitted when Dasks turns are already shown")
    try require(tray.quietCount == 1, "quietCount should reflect Attention.quietToday (got \(tray.quietCount))")

    let urgencies = tray.items.map { $0.urgency }
    try require(urgencies == urgencies.sorted(), "items must be strictly sorted by urgency: \(urgencies)")
    try require(tray.items[0].id == "approval:\(approvalTask.id.uuidString)", "oldest approval should be first, got \(tray.items[0].id)")
    try require(tray.items[0].deliverableTitle == "결제 모듈 수정", "approval item should carry its deliverable title badge, got \(String(describing: tray.items[0].deliverableTitle))")
    try require(tray.items[1].id == "ask:ask-1", "second approval should be activeAsk, got \(tray.items[1].id)")
    try require(tray.items.first(where: { $0.id == "dasks:\(dasksCard.id)" })?.recommendation == "추천: A · 한 번에 확인",
                "Dasks turn should carry formatted recommendation")

    let rootBuild = TaskRecord(
        kind: .codex, title: "로그인 인증 개편", prompt: "개편", target: "Codex",
        status: .completed, createdAt: now.addingTimeInterval(-300), updatedAt: now.addingTimeInterval(-200)
    )
    var chainedApproval = TaskRecord(
        kind: .codex, title: "테스트 후속", prompt: "테스트", target: "Codex",
        status: .awaitingApproval, createdAt: now.addingTimeInterval(-100), updatedAt: now.addingTimeInterval(-50)
    )
    chainedApproval.parentTaskID = rootBuild.id
    chainedApproval.pendingApproval = CodexApprovalRequest(
        kind: .command, command: "swift test", cwd: "/Users/alex/Projects/darvis",
        reason: "인증 테스트 실행", expiresAt: now.addingTimeInterval(120)
    )
    let chainedTray = DecisionTray.snapshot(.init(tasks: [rootBuild, chainedApproval], now: now))
    try require(chainedTray.front?.deliverableTitle == "로그인 인증 개편",
                "chained approval should show root deliverable title badge, got \(String(describing: chainedTray.front?.deliverableTitle))")

    let choiceReq = CodexInputRequest(
        questions: [CodexInputQuestion(id: "pick", header: "선택", question: "어느 쪽?",
                                       options: [.init(label: "A", description: "짧음"), .init(label: "B", description: "길음")],
                                       allowsFreeText: false)],
        isBlocking: true, expiresAt: now.addingTimeInterval(300)
    )
    let parsedChoices = NotchDecisionTray.inlineChoices(for: choiceReq)
    try require(parsedChoices?.questionID == "pick" && parsedChoices?.options.count == 2,
                "single-question 2-option input should offer inline choices")
    let freeOnlyReq = CodexInputRequest(
        questions: [CodexInputQuestion(id: "free", header: "입력", question: "직접 입력", options: [], allowsFreeText: true)],
        isBlocking: true, expiresAt: now.addingTimeInterval(300)
    )
    try require(NotchDecisionTray.inlineChoices(for: freeOnlyReq) == nil, "free-text-only input must not render inline choices")

    let chipsWithTask = NotchStarterChips.suggestions(tasks: [rootBuild])
    try require(chipsWithTask.count == 3 && chipsWithTask[0].label.contains("로그인 인증 개편"),
                "starter chips should lead with recent coding work, got \(chipsWithTask.map(\.label))")
    let defaultChips = NotchStarterChips.suggestions(tasks: [])
    try require(defaultChips.count == 3, "starter chips without tasks should return 3 defaults")

    let startableOffer = PlateOffer(
        id: "ci|a/b|1|mac", kind: .redCI, tag: "CI",
        question: "CI 원인 볼까요?", reason: "빨간 검사", action: .openWaitingList
    )
    let offerOnly = DecisionTray.snapshot(.init(offer: startableOffer, now: now))
    try require(!offerOnly.hasWaiting && offerOnly.hasActionable && offerOnly.offer?.id == startableOffer.id,
                "startable offer alone should make tray actionable")

    let blockedOffer = PlateOffer(
        id: "ci|a/b|2|mac", kind: .redCI, tag: "CI",
        question: "직접 확인", reason: "규칙 밖", action: .needsAlex
    )
    let blockedOnly = DecisionTray.snapshot(.init(offer: blockedOffer, now: now))
    try require(!blockedOnly.hasActionable, "needsAlex offer alone must not mark tray actionable")

    let tmpProject = URL(fileURLWithPath: "/tmp/dv-quick-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpProject, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpProject) }
    var safeTask = TaskRecord(
        kind: .codex, title: "테스트 확인", prompt: "테스트", target: "Codex", projectPath: tmpProject.path,
        status: .awaitingApproval, createdAt: now.addingTimeInterval(-30), updatedAt: now.addingTimeInterval(-10)
    )
    safeTask.pendingApproval = CodexApprovalRequest(
        kind: .command, command: "swift test", cwd: tmpProject.path, expiresAt: now.addingTimeInterval(120)
    )
    let safeTray = DecisionTray.snapshot(.init(tasks: [safeTask], now: now))
    try require(safeTray.front.map { QuickDecisionPolicy.canQuickApprove(task: safeTask, item: $0, now: now) } == true,
                "safe read-only/test command inside project should allow quick approve")

    var unsafeTask = safeTask
    unsafeTask.pendingApproval = CodexApprovalRequest(
        kind: .command, command: "rm -rf /tmp/foo", cwd: tmpProject.path, expiresAt: now.addingTimeInterval(120)
    )
    let unsafeTray = DecisionTray.snapshot(.init(tasks: [unsafeTask], now: now))
    try require(unsafeTray.front.map { QuickDecisionPolicy.canQuickApprove(task: unsafeTask, item: $0, now: now) } == false,
                "unsafe shell command must never allow quick approve")

    let fileTray = DecisionTray.snapshot(.init(tasks: [approvalTask], now: now))
    try require(fileTray.front.map { QuickDecisionPolicy.canQuickApprove(task: approvalTask, item: $0, now: now) } == false,
                "file-change approval must require expanding full card")

    let inbox = AgentInboxModel(now: { now })
    inbox.updateAsks([activeAsk, decisionAsk])
    var decidedIDs: [String] = []
    inbox.decide = { ask, _ in
        decidedIDs.append(ask.id)
        inbox.updateAsks([activeAsk, decisionAsk])
        try? await Task.sleep(for: .milliseconds(20))
        return true
    }
    await inbox.answer(activeAsk, .allow)
    try require(decidedIDs == [activeAsk.id] && !inbox.asks.contains(where: { $0.id == activeAsk.id }) && inbox.asks.contains(where: { $0.id == decisionAsk.id }),
                "optimistic answer should remove answered ask without losing remaining asks or resurrecting during in-flight poll")
    try require(inbox.receipt?.askID == activeAsk.id && inbox.receipt?.allowed == true,
                "answered tool permission should show a confirmation receipt")

    let askBar = BubbleBar.bar(for: activeAsk, now: now)
    try require(askBar?.primaryTitle == "허용" && askBar?.glyph == "C", "short outside ask should build 1-row BubbleBar")
    var fullViewAsk = activeAsk
    fullViewAsk.fullView = true
    fullViewAsk.input = "{\"command\":\"echo hi\"}"
    try require(BubbleBar.bar(for: fullViewAsk, now: now) == nil, "full-view outside ask must not open truncated 1-row bar")
    try require(AgentAskRow.allowHint(fullViewAsk, opened: nil) == AgentAskRow.fullViewHint
                    && AgentAskRow.allowHint(fullViewAsk, opened: fullViewAsk.id) == nil
                    && AgentAskRow.allowHint(activeAsk, opened: nil) == nil,
                "a 허용 that waits for the full view shows its hint until that view opens; a short ask shows none")
    if let askBar {
        try require(BubbleBar.synced(askBar, task: nil, asks: [activeAsk], stopping: false) != nil,
                    "synced should keep outside ask bar while ask stays open")
        try require(BubbleBar.synced(askBar, task: nil, asks: [], stopping: false) == nil,
                    "synced should fold outside ask bar once ask closes")
    }

    let activityState = TaskActivity.State(word: StatusWord.working, done: 1, total: 3, light: .working, waitingCount: 3)
    try require(activityState.isValid, "waitingCount 3 should be valid")
    let badWaiting = TaskActivity.State(word: StatusWord.working, light: .working, waitingCount: 0)
    try require(!badWaiting.isValid, "waitingCount 0 must be refused")
    let legacyJSON = Data(#"{"label":"코딩 작업","word":"일하는 중","light":"working"}"#.utf8)
    let decodedLegacy = try JSONDecoder().decode(TaskActivity.State.self, from: legacyJSON)
    try require(decodedLegacy.waitingCount == nil && decodedLegacy.isValid, "legacy state without waitingCount must decode cleanly")

    try require(NotchOverviewView.defaultTab(waitingCount: 1, workingCount: 0) == .live, "waiting work should default hub to live tab")
    try require(NotchOverviewView.defaultTab(waitingCount: 0, workingCount: 2) == .live, "running work should default hub to live tab")
    try require(NotchOverviewView.defaultTab(waitingCount: 0, workingCount: 0) == .history, "idle hub should default to history tab")

    let desktop = CGRect(x: 0, y: 48, width: 1512, height: 896)
    let centered = AgentChatWindowController.centeredFrame(size: AgentChatScreen.openSize, in: desktop)
    try require(centered.width == AgentChatScreen.openSize.width && centered.height == AgentChatScreen.openSize.height
                && centered.minY >= desktop.minY && centered.maxY <= desktop.maxY
                && abs(centered.midX - desktop.midX) <= 1 && abs(centered.midY - desktop.midY) <= 1,
                "centeredFrame must center inside visible frame (got \(centered))")
    let compact = CGRect(x: 0, y: 60, width: 1024, height: 640)
    let clampedCompact = AgentChatWindowController.centeredFrame(size: AgentChatScreen.openSize, in: compact)
    try require(clampedCompact.minX >= compact.minX && clampedCompact.maxX <= compact.maxX
                && clampedCompact.minY >= compact.minY && clampedCompact.maxY <= compact.maxY,
                "centeredFrame must clamp to smaller displays instead of dropping below (got \(clampedCompact))")
    let lowOrigin = CGRect(x: 200, y: -120, width: 1120, height: 760)
    let clampedLow = AgentChatWindowController.clampedFrame(lowOrigin, in: desktop)
    try require(clampedLow.minY == desktop.minY && clampedLow.maxY <= desktop.maxY,
                "clampedFrame must lift windows centered over a low parent back above the Dock (got \(clampedLow))")

    let prCard = DasksCard(id: "darvis.t-links", title: "링크 테스트", status: "review",
                           pr: "https://github.com/example-org/darvis/pull/1012")
    let prLink = DasksDecisionLinks.prLink(for: prCard)
    try require(prLink?.label == "PR #1012 ↗" && prLink?.url.absoluteString == "https://github.com/example-org/darvis/pull/1012",
                "prLink must format PR number and preserve https URL (got \(String(describing: prLink)))")
    let unsafeCard = DasksCard(id: "darvis.t-unsafe", title: "차단 테스트", status: "review", pr: "javascript:alert(1)")
    try require(DasksDecisionLinks.prLink(for: unsafeCard) == nil, "prLink must reject non-http(s) URLs")
    let boardBase = URL(string: "https://dasks.example.test/")!
    let boardCard = DasksDecisionLinks.boardCardURL(board: boardBase, cardID: "darvis.t-links")
    try require(boardCard?.absoluteString.contains("darvis.t-links") == true,
                "boardCardURL must link straight to the card on the board (got \(String(describing: boardCard)))")

    print("decision tray: 6 sources unified, quick-approve, optimistic inbox, bubble ask, hub tabs, window centering & Dasks links verified")
}
