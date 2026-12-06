import Foundation
import DarvisCore
import DarvisUI

@MainActor
func canvasDeliverableCheck() async throws {
    let base = Date(timeIntervalSince1970: 1_796_400_000)

    var build = TaskRecord(
        kind: .codex, title: "결제 화면 개편", prompt: "개편해줘", target: "Codex",
        status: .completed, result: "결제 화면 바꿨어요.",
        createdAt: base.addingTimeInterval(10), updatedAt: base.addingTimeInterval(40)
    )
    build.workReceipt = WorkReceipt(count: 3, added: 48, removed: 12, paths: ["Pay.swift"], whole: true)

    var review = TaskRecord(
        kind: .claude, title: "결제 화면 리뷰", prompt: "리뷰해줘", target: "Claude Code",
        status: .completed, createdAt: base.addingTimeInterval(45), updatedAt: base.addingTimeInterval(60)
    )
    review.reviewOf = build.id

    var followUp = TaskRecord(
        kind: .codex, title: "버튼 간격 수정", prompt: "간격 넓혀줘", target: "Codex",
        status: .awaitingApproval, createdAt: base.addingTimeInterval(70), updatedAt: base.addingTimeInterval(75)
    )
    followUp.parentTaskID = build.id
    followUp.pendingApproval = CodexApprovalRequest(
        kind: .command, command: "swift test", cwd: "/Users/alex/Projects/darvis",
        reason: "테스트 실행 확인", expiresAt: base.addingTimeInterval(600)
    )

    var teamStep = TaskRecord(
        kind: .claude, title: "재리뷰", prompt: "다시 봐줘", target: "Claude Code",
        status: .completed, createdAt: base.addingTimeInterval(62), updatedAt: base.addingTimeInterval(68)
    )
    teamStep.teamOf = TeamRunLink(build: build.id, step: .recheck)

    var drafting = TaskRecord(
        kind: .claude, title: "설정 검색 개선", prompt: "개선해줘", target: "Claude Code",
        status: .running, progress: "검색 인덱스 정리 중",
        createdAt: base.addingTimeInterval(20), updatedAt: base.addingTimeInterval(50)
    )
    drafting.steps = [AgentStep(kind: .edit, tool: "Edit", detail: "SettingsSidebar.swift", state: .running)]

    var quiet = TaskRecord(
        kind: .codex, title: "문구 오타 수정", prompt: "고쳐줘", target: "Codex",
        status: .completed, createdAt: base.addingTimeInterval(5), updatedAt: base.addingTimeInterval(15)
    )
    quiet.attention = AttentionVerdict(kind: .quiet, judgedAt: base.addingTimeInterval(16))

    var readyLook = TaskRecord(
        kind: .codex, title: "키체인 정리", prompt: "정리해줘", target: "Codex",
        status: .completed, createdAt: base.addingTimeInterval(25), updatedAt: base.addingTimeInterval(35)
    )
    readyLook.workReceipt = WorkReceipt(count: 2, added: 10, removed: 4, paths: ["Keychain.swift"], whole: true)
    readyLook.attention = AttentionVerdict(kind: .look, reason: .riskFile, judgedAt: base.addingTimeInterval(36))

    var compareEntry = TaskRecord(
        kind: .codex, title: "비교 A", prompt: "비교", target: "Codex",
        status: .running, createdAt: base.addingTimeInterval(30), updatedAt: base.addingTimeInterval(31)
    )
    compareEntry.compare = CompareMark(group: UUID(), slot: 0, size: 2, question: "어느 안?")

    var variant = TaskRecord(
        kind: .claude, title: "시안 B", prompt: "시안", target: "Claude Code",
        status: .running, createdAt: base.addingTimeInterval(32), updatedAt: base.addingTimeInterval(33)
    )
    variant.codingVariant = CodingVariant(group: UUID(), letter: "B", count: 2, state: .open)

    let oldBuild = TaskRecord(
        kind: .codex, title: "이전 빌드", prompt: "이전", target: "Codex",
        status: .completed, createdAt: base.addingTimeInterval(-120), updatedAt: base.addingTimeInterval(-60)
    )
    var oldBuildReview = TaskRecord(
        kind: .claude, title: "이전 빌드 리뷰", prompt: "리뷰", target: "Claude Code",
        status: .running, createdAt: base.addingTimeInterval(15), updatedAt: base.addingTimeInterval(16)
    )
    oldBuildReview.reviewOf = oldBuild.id

    var mission = TaskRecord(
        kind: .conversation, title: "경쟁사 가격표", prompt: "조사해줘", target: "Darvis",
        status: .running, createdAt: base.addingTimeInterval(22), updatedAt: base.addingTimeInterval(24)
    )
    mission.mission = MissionState(goal: "가격 조사", browser: "chrome")

    let checkNow = base.addingTimeInterval(80)
    let all = [build, review, followUp, teamStep, drafting, quiet, readyLook, compareEntry, variant, oldBuild, oldBuildReview, mission]
    let items = CanvasDesk.deliverables(in: all, since: base, now: checkNow)

    try require(items.count == 5, "expected 5 collapsed deliverables (4 coding + 1 mission, excluding pre-call review), got \(items.count)")
    try require(!items.contains { $0.id == oldBuild.id || $0.id == oldBuildReview.id }, "pre-call build review must stay excluded")

    try require(items.map(\.stage) == [.needsDecision, .drafting, .drafting, .ready, .quietDone],
                "unexpected stage order: \(items.map(\.stage))")
    try require(CanvasDeliverable.Stage.drafting.label == StatusWord.working, "drafting stage must use COPY.md StatusWord.working")

    let first = items[0]
    try require(first.id == build.id && first.isCoding, "root id should be coding build")
    try require(first.focusTaskID == followUp.id, "focusTaskID should target the waiting follow-up")
    try require(first.workerCount == 4, "all 4 chained tasks must collapse into one deliverable (got \(first.workerCount))")
    try require(first.title == "결제 화면 개편", "title should come from root deliverable")
    try require(first.summary == "테스트 실행 확인", "summary should surface waiting approval reason, got \(first.summary)")

    let second = items[1]
    try require(second.summary == "SettingsSidebar.swift", "running deliverable should summarize active step")

    let missionItem = items[2]
    try require(missionItem.id == mission.id && !missionItem.isCoding, "mission deliverable must mark isCoding == false")

    let third = items[3]
    try require(third.attentionReason == Attention.Reason.riskFile.word, "ready deliverable should carry attention reason")
    try require(third.summary == "파일 2개 · +10 −4", "ready deliverable should show receipt counts, got \(third.summary)")

    let summary = CanvasDesk.summary(of: items)
    try require(summary.countsText == "\(StatusWord.working) 2 · 내 차례 1", "unexpected desk countsText: \(summary.countsText ?? "nil")")
    try require(!(summary.countsText ?? "").contains("일꾼"), "desk countsText must never mention 일꾼")

    let readyOnly = CanvasDesk.summary(of: [third])
    try require(readyOnly.countsText == "검토 1", "ready-only desk should show 검토 1, got \(readyOnly.countsText ?? "nil")")

    let quietOnly = CanvasDesk.summary(of: [items[4]])
    try require(quietOnly.countsText == nil, "quiet-only desk should show no badge")

    #if os(macOS)
    let compareGroup = UUID()
    let compareTurn = UUID()
    var cmpA = TaskRecord(kind: .codex, title: "안 A", prompt: "안 A", target: "Codex", status: .completed, result: "안 A",
                          createdAt: base.addingTimeInterval(30), updatedAt: base.addingTimeInterval(35))
    cmpA.dispatchedBy = compareTurn
    cmpA.compare = CompareMark(group: compareGroup, slot: 0, size: 2, question: "어느 구조?")
    var cmpB = TaskRecord(kind: .claude, title: "안 B", prompt: "안 B", target: "Claude Code", status: .running,
                          createdAt: base.addingTimeInterval(31), updatedAt: base.addingTimeInterval(35))
    cmpB.dispatchedBy = compareTurn
    cmpB.compare = CompareMark(group: compareGroup, slot: 1, size: 2, question: "어느 구조?")
    let compares = CanvasCompare.groups(in: [cmpA, cmpB], since: base)
    try require(compares.count == 1, "expected 1 CompareRun built from fixture tasks")
    let compareRun = compares[0]
    let page = LivePage(id: "p1", title: "비교 정리", kind: .note, blocks: [], created: base.addingTimeInterval(30), updated: base.addingTimeInterval(30))
    let desk = CanvasDeliverableLayout.deskFrames(cards: [], deliverables: items, pages: [page], compares: compares, lead: 0)
    let stableKey = CanvasDeliverableLayout.cardKey(for: first)
    try require(stableKey == CanvasGraph.agentID(build.id), "cardKey must stay pinned to root build id even when focusTaskID changes")
    for memberID in [build.id, review.id, followUp.id, teamStep.id] {
        let memberKey = CanvasGraph.agentID(memberID)
        try require(desk.aliases[memberKey] == stableKey, "every member id must alias to stable root key")
        try require(desk.frames[memberKey] == desk.frames[stableKey], "every member id must resolve to the same card frame")
    }
    let deliverableRects = items.compactMap { desk.frames[CanvasDeliverableLayout.cardKey(for: $0)] }
    let compareQ = desk.frames[CanvasCompare.questionID(compareRun)]!
    let compareAs = compareRun.entries.compactMap { desk.frames[CanvasCompare.answerID($0)] }
    let pageRect = desk.frames[CanvasGraph.pageID(page)]!
    let allNonDeliverable = [compareQ] + compareAs + [pageRect]
    for d in deliverableRects {
        for other in allNonDeliverable {
            try require(!d.intersects(other), "deliverable \(d) must not overlap compare/page \(other)")
        }
    }
    for other in [compareQ] + compareAs {
        try require(!pageRect.intersects(other), "page \(pageRect) must not overlap compare \(other)")
    }
    #endif

    var variantFollowUp = TaskRecord(
        kind: .claude, title: "시안 B 후속", prompt: "조금만 고쳐줘", target: "Claude Code",
        status: .running, createdAt: base.addingTimeInterval(36), updatedAt: base.addingTimeInterval(38)
    )
    variantFollowUp.parentTaskID = variant.id
    let withVariantFollowUp = CanvasDesk.deliverables(in: [variant, variantFollowUp], since: base, excludingTaskIDs: [variant.id], excludeVariants: true)
    try require(withVariantFollowUp.count == 1 && withVariantFollowUp[0].id == variantFollowUp.id,
                "follow-up of an excluded variant must keep its own root id, not the variant's id")

    let chatDeliverables = CanvasDesk.deliverables(in: [variant], since: base, excludeVariants: false)
    try require(chatDeliverables.count == 1 && chatDeliverables[0].id == variant.id,
                "excludeVariants: false must keep coding variants visible for ChatCanvasView")

    var deepChain: [TaskRecord] = []
    let deepRoot = TaskRecord(kind: .codex, title: "긴 체인", prompt: "시작", target: "Codex",
                              status: .completed, createdAt: base.addingTimeInterval(40), updatedAt: base.addingTimeInterval(41))
    deepChain.append(deepRoot)
    var prevID = deepRoot.id
    for hop in 1...10 {
        var step = TaskRecord(kind: .codex, title: "후속 \(hop)", prompt: "후속 \(hop)", target: "Codex",
                              status: hop == 10 ? .running : .completed,
                              createdAt: base.addingTimeInterval(40 + Double(hop)),
                              updatedAt: base.addingTimeInterval(41 + Double(hop)))
        step.parentTaskID = prevID
        deepChain.append(step)
        prevID = step.id
    }
    let deepCollapsed = CanvasDesk.deliverables(in: deepChain, since: base)
    try require(deepCollapsed.count == 1 && deepCollapsed[0].id == deepRoot.id && deepCollapsed[0].workerCount == 11,
                "10-hop follow-up chain must collapse into 1 deliverable rooted at deepRoot (got \(deepCollapsed.count))")

    #if os(macOS)
    let pen = CallCanvasPenState()
    let rootNode = CanvasGraph.agentID(build.id)
    let followNode = CanvasGraph.agentID(followUp.id)
    pen.nodes[followNode] = CanvasNodeFrame(id: followNode, kind: .agent, name: "결제 화면 개편", frame: CGRect(x: 40, y: 32, width: 300, height: 112))
    pen.liveAliases = [rootNode, followNode]
    try require(pen.liveNodes.contains(rootNode) && pen.liveNodes.contains(followNode),
                "pen.liveNodes must keep root alive via liveAliases after focus shifts to follow-up")
    let routed = CanvasLineRoute.decide("이거 좀 고쳐줘",
                                        marks: [CanvasMark(kind: .agent, nodeID: rootNode, name: "결제 화면 개편", jobID: "job-1", box: CGRect(x: 50, y: 40, width: 40, height: 40))],
                                        liveNodes: pen.liveNodes, liveJobs: [rootNode: "job-1"])
    if case .continueJob(let jobID, _, _) = routed {
        try require(jobID == "job-1", "mark on root should continue its live job")
    } else {
        try require(false, "mark on root must not route to .gone while deliverable card is still live, got \(routed)")
    }
    #endif

    let beforeExpiry = base.addingTimeInterval(100)
    let afterExpiry = base.addingTimeInterval(605)
    let beforeTray = DecisionTray.snapshot(.init(tasks: [build, followUp], now: beforeExpiry))
    let beforeCanvas = CanvasDesk.deliverables(in: [build, followUp], since: base, now: beforeExpiry)
    try require(beforeTray.hasWaiting && beforeCanvas.first?.stage == .needsDecision,
                "before expiry both DecisionTray and CanvasDesk must mark needsDecision")
    try require(CanvasDesk.nextExpiry(in: [build, followUp], now: beforeExpiry) == followUp.pendingApproval?.expiresAt,
                "CanvasDesk.nextExpiry must report the earliest future approval expiry")
    let afterTray = DecisionTray.snapshot(.init(tasks: [build, followUp], now: afterExpiry))
    let afterCanvas = CanvasDesk.deliverables(in: [build, followUp], since: base, now: afterExpiry)
    try require(!afterTray.hasWaiting && afterCanvas.first?.stage != .needsDecision,
                "after expiry both DecisionTray and CanvasDesk must drop needsDecision together (got stage=\(String(describing: afterCanvas.first?.stage)))")
    try require(CanvasDesk.nextExpiry(in: [build, followUp], now: afterExpiry) == nil,
                "CanvasDesk.nextExpiry must be nil once all approvals have expired")

    try require(first.steps.count == 4, "collapsed deliverable must keep all 4 steps for in-place 실행 꼬리 (got \(first.steps.count))")
    try require(first.changedPaths == ["Pay.swift"], "changedPaths should carry aggregated receipt basenames, got \(first.changedPaths)")
    try require(!first.previewLines.isEmpty, "deliverable should carry in-place previewLines")

    #if os(macOS)
    let expandedDesk = CanvasDeliverableLayout.deskFrames(cards: [], deliverables: items, pages: [], compares: [],
                                                          expandedIDs: [items[0].id, items[1].id])
    let row0Left = expandedDesk.frames[CanvasDeliverableLayout.cardKey(for: items[0])]!
    let row0Right = expandedDesk.frames[CanvasDeliverableLayout.cardKey(for: items[1])]!
    let row1Left = expandedDesk.frames[CanvasDeliverableLayout.cardKey(for: items[2])]!
    try require(row0Left.height == CanvasDeliverableLayout.expandedHeight && row0Right.height == CanvasDeliverableLayout.expandedHeight,
                "both side-by-side expanded cards must take expandedHeight")
    try require(row1Left.minY > row0Left.maxY && !row1Left.intersects(row0Left) && !row1Left.intersects(row0Right),
                "row 1 must shift cleanly below expanded row 0 without overlap (row0=\(row0Left), row1=\(row1Left))")

    let safeCmd = CodexApprovalRequest(kind: .command, command: "swift test", cwd: "/Users/alex/Projects/darvis", expiresAt: base.addingTimeInterval(600))
    try require(CallCanvasDeliverableCard.allowsInlineAccept(safeCmd), "plain reversible command approval may offer inline accept")
    var irrev = safeCmd
    irrev.irreversible = ConversationToolCatalog.dispatchCoding
    try require(!CallCanvasDeliverableCard.allowsInlineAccept(irrev), "whole-draft / irreversible approval must NOT offer inline accept")
    let cutDiff = CodexApprovalRequest(kind: .fileChange, files: [CodexFileChange(path: "A.swift", operation: "update", diff: "+x\n" + CodexFileChange.truncationMark)], expiresAt: base.addingTimeInterval(600))
    try require(!CallCanvasDeliverableCard.allowsInlineAccept(cutDiff), "diffCut approval must NOT offer inline accept")
    #endif

    print("canvas deliverable: chain collapse, stages, focus targeting, counts and layout as specified")
}
