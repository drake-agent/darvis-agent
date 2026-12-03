import Foundation
import CoreGraphics
import DarvisCore
import DarvisUI

@MainActor
func canvasAskCheck() async throws {
    #if os(macOS)
    let since = Date(timeIntervalSince1970: 1_791_440_000)
    func at(_ seconds: Double) -> Date { since.addingTimeInterval(seconds) }
    func job(_ kind: TaskKind, _ title: String, target: String, status: TaskStatus, seconds: Double, waited: Double) -> TaskRecord {
        TaskRecord(kind: kind, title: title, prompt: title, target: target, status: status, createdAt: at(seconds), updatedAt: at(waited))
    }
    func turn(_ prompt: String, status: TaskStatus, seconds: Double, waited: Double) -> TaskRecord {
        TaskRecord(kind: .conversation, title: "대화", prompt: prompt, target: "Darvis", status: status, createdAt: at(seconds),
                   updatedAt: at(waited))
    }
    func asks(_ tasks: [TaskRecord]) -> [CallCanvasAsk] {
        CallCanvasAsk.asks(cards: CallCanvasCard.cards(in: tasks, since: since), agents: CallCanvasAgent.agents(in: tasks, since: since),
                           tasks: tasks)
    }

    var tests = job(.codex, "로그인 버그 고치기", target: "Codex", status: .awaitingApproval, seconds: 10, waited: 40)
    tests.pendingApproval = CodexApprovalRequest(kind: .command, command: "swift test --filter Login\ncd ..", cwd: "/tmp/app", reason: "테스트")
    let one = asks([tests])
    try require(one.map(\.chip) == ["Codex 물어요 · swift test --filter Login"], "one waiting job, one chip (\(one.map(\.chip)))")
    try require(one.first?.target == .agent(tests.id), "the chip opens the job's node")
    try require(CallCanvasAsk.chips(one).more == 0, "one ask: no 외 n")

    var colon = tests
    colon.pendingApproval?.command = "git commit -m \"fix: login\""
    try require(CallCanvasAsk.subject(colon) == CallCanvasCard.short("git commit -m \"fix: login\""), "a coding command is not cut at its colon")

    var files = job(.claude, "README 정리", target: "Claude Code", status: .awaitingApproval, seconds: 12, waited: 30)
    files.pendingApproval = CodexApprovalRequest(kind: .fileChange, files: [CodexFileChange(path: "/repo/docs/README.md", operation: "update", diff: "")])
    var worker = job(.acp, "번역 검수", target: "Gemini", status: .awaitingApproval, seconds: 14, waited: 50)
    worker.pendingApproval = CodexApprovalRequest(kind: .command, command: "npm run lint", cwd: "/repo")
    let three = asks([tests, files, worker])
    let chips = CallCanvasAsk.chips(three)
    try require(chips.shown.map(\.chip) == ["Claude Code 물어요 · README.md", "Codex 물어요 · swift test --filter Login"],
                "the two oldest asks are chips, oldest first (\(chips.shown.map(\.chip)))")
    try require(chips.more == 1 && CallCanvasAsk.moreText(chips.more) == "외 1", "the third is 외 1")
    try require(three.last?.chip == "Gemini 물어요 · npm run lint", "an ACP worker asks under its own name")

    var tieA = tests, tieB = files
    tieA.updatedAt = at(60); tieB.updatedAt = at(60)
    try require(asks([tieB, tieA]).map(\.id) == [tieA.id, tieB.id], "a tie goes to the node's own time")

    var question = turn("보고서 열어줘", status: .awaitingInput, seconds: 20, waited: 22)
    question.pendingInput = CodexInputRequest(questions: [CodexInputQuestion(id: "q", header: "어느 보고서를 열까요?", question: "보고서가 두 개 있어요.",
                                                                             options: [CodexInputOption(label: "3월", description: "")],
                                                                             allowsFreeText: false)], isBlocking: true)
    try require(asks([question]).map(\.chip) == ["Darvis 물어요 · 어느 보고서를 열까요?"], "a turn's question is Darvis's chip")

    let bare = turn("앱 켜줘", status: .awaitingApproval, seconds: 24, waited: 25)
    try require(asks([bare]).map(\.chip) == ["Darvis 물어요 · \(StatusWord.awaitingApproval)"], "no subject: the state word")

    let running = turn("메일 써 줘", status: .running, seconds: 5, waited: 6)
    try require(asks([running]).isEmpty, "nothing waits: no my node")

    var answered = tests
    answered.status = .running
    answered.pendingApproval = nil
    try require(asks([answered, files]).map(\.id) == [files.id], "an answered ask leaves; the other stays")
    try require(!CallCanvasAsk.isAsking(answered.status) && CallCanvasAsk.isAsking(files.status), "only a waiting node is amber")

    var press = turn("장바구니 거 비교표로 만들어서 Numbers에 넣어줘", status: .awaitingApproval, seconds: 30, waited: 62)
    press.conversationPlan = ConversationPlan(title: "장바구니 비교표 만들기", steps: [AgentPlanItem(text: "Numbers에 비교표 만들기", status: .inProgress)],
                                              startedAt: at(31))
    press.conversationSteps = [ConversationStep(tool: "read_lines", verb: "읽기", target: "3–14줄", result: nil, state: .done, acts: false),
                               ConversationStep(tool: "press_element", verb: "누르기", target: "Numbers · 새 문서", result: nil, state: .running, acts: true)]
    var request = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Numbers · 새 문서", cwd: CallApproval.screenTarget,
                                       reason: CallWorkPanel.defaultApprovalReason)
    request.proposalDigest = String(repeating: "ab", count: 32)
    press.pendingApproval = request
    let scene = asks([press])
    try require(scene.map(\.chip) == ["Darvis 물어요 · 앱 버튼 누르기"], "the scene's chip (\(scene.map(\.chip)))")
    try require(!CallWorkPanel.showsApprovalCard(press, inline: false), "the canvas's work panel draws no approval form")
    try require(CallWorkPanel.showsApprovalCard(press, inline: true), "the call column and the work layout keep it")
    try require(CallWindowState.shownApproval(tasks: [press], since: since, lite: false, liteCard: .none, layout: .canvas, visible: true)?.taskID
                == press.id, "the keys 1 · 2 · 3 and voice still answer the same shown approval on the canvas")
    let cards = CallCanvasCard.cards(in: [press], since: since)
    guard let detail = CanvasDetail.make(.turn(cards[0].id), cards: cards, agents: [], pages: [], tasks: [press], edges: [], now: at(63)),
          let ask = detail.ask, case .approval(let shown) = ask.item else {
        throw CheckError.failed("canvas ask: the asking turn's window shows its approval")
    }
    try require(shown == request && ask.record.id == press.id, "the window's form is the record's own pending approval")
    try require(ask.steps.map(\.text) == ["읽기 · 3–14줄", "누르기 · Numbers · 새 문서"] && ask.steps.last?.state == .running,
                "the turn's steps are listed under the form")

    var replaced = press
    var newer = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Numbers · 저장", cwd: CallApproval.screenTarget, reason: "r")
    newer.proposalDigest = String(repeating: "cd", count: 32)
    replaced.pendingApproval = newer
    let again = CanvasDetail.make(.turn(cards[0].id), cards: CallCanvasCard.cards(in: [replaced], since: since), agents: [], pages: [],
                                  tasks: [replaced], edges: [], now: at(64))
    if case .approval(let live)? = again?.ask?.item { try require(live == newer, "the open window follows the new approval") }
    else { throw CheckError.failed("canvas ask: the replaced approval is shown") }
    try require(ask.record.pendingApproval != replaced.pendingApproval, "the stale form's record differs from the live one")

    var asking = job(.codex, "배포 설정", target: "Codex", status: .awaitingInput, seconds: 8, waited: 9)
    asking.pendingInput = question.pendingInput
    let agents = CallCanvasAgent.agents(in: [asking, answered], since: since)
    let jobDetail = CanvasDetail.make(.agent(asking.id), cards: [], agents: agents, pages: [], tasks: [asking, answered], edges: [], now: at(10))
    guard case .question(let input)? = jobDetail?.ask?.item else { throw CheckError.failed("canvas ask: a job's question is in its window") }
    try require(input.id == question.pendingInput?.id && jobDetail?.ask?.steps.isEmpty == true, "the job's own question, its steps stay the body")
    try require(CanvasDetail.make(.agent(answered.id), cards: [], agents: agents, pages: [], tasks: [asking, answered], edges: [], now: at(10))?.ask == nil,
                "a job that asks nothing has no ask in its window")

    let four = (0..<4).map { turn("일 \($0)", status: .completed, seconds: Double(1 + $0), waited: Double(2 + $0)) } + [tests]
    let frames = CanvasLayout.frames(cards: CallCanvasCard.cards(in: four, since: since), agents: CallCanvasAgent.agents(in: four, since: since),
                                     pages: [], showsWork: false)
    let firstRow = frames.values.map(\.minY).min() ?? 0
    let mine = asks(four)
    let place = CallCanvasAskPlace.node(mine, origin: CGPoint(x: CallCanvasAskPlace.origin.x, y: firstRow))
    try require((frames["agent-\(tests.id)"]?.minX ?? 0) > 1240, "the asking job stands past a 1240pt canvas")
    try require(place.x == CallCanvasAskPlace.origin.x, "my node is at the canvas's left edge")
    try require(place.y + CallCanvasAskPlace.height < firstRow, "my node is above the first row")

    func screenTurn(_ prompt: String, seconds: Double, digest: String) -> TaskRecord {
        var record = turn(prompt, status: .awaitingApproval, seconds: seconds, waited: seconds + 1)
        record.conversationSteps = [ConversationStep(tool: "press_element", verb: "누르기", target: prompt, state: .running, acts: true)]
        var approval = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: \(prompt)", cwd: CallApproval.screenTarget, reason: "r")
        approval.proposalDigest = String(repeating: digest, count: 32)
        record.pendingApproval = approval
        return record
    }
    let turnA = screenTurn("Numbers · 새 문서", seconds: 30, digest: "a1"), turnB = screenTurn("Pages · 저장", seconds: 40, digest: "b2")
    func shownOnCanvas(_ detail: CanvasDetailTarget?, _ tasks: [TaskRecord]) -> ShownApproval? {
        CallWindowState.shownApproval(tasks: tasks, since: since, lite: false, liteCard: .none, layout: .canvas, visible: true, detail: detail)
    }
    try require(shownOnCanvas(.turn(turnA.id), [turnA, turnB]) == ShownApproval(pendingOf: turnA), "A's window open: voice and keys answer A")
    try require(shownOnCanvas(nil, [turnA, turnB]) == ShownApproval(pendingOf: turnB), "no window: the work panel's turn B, as before")
    try require(shownOnCanvas(.agent(asking.id), [turnA, turnB, asking]) == nil, "a question's window: no approval is answered by voice or keys")
    try require(shownOnCanvas(.page("p"), [turnA, turnB]) == ShownApproval(pendingOf: turnB), "a window with no ask changes nothing")

    let group = UUID()
    var codexEntry = job(.codex, "비교 A", target: "Codex", status: .awaitingApproval, seconds: 70, waited: 80)
    codexEntry.pendingApproval = CodexApprovalRequest(kind: .fileChange, files: [CodexFileChange(path: "/repo/App.swift", operation: "update", diff: "")])
    var claudeEntry = job(.claude, "비교 B", target: "Claude Code", status: .running, seconds: 70, waited: 71)
    for (slot, index) in [(0, 0), (1, 1)] {
        var entry = index == 0 ? codexEntry : claudeEntry
        entry.dispatchedBy = question.id
        entry.compare = CompareMark(group: group, slot: slot, size: 2, question: "비교해 줘")
        if index == 0 { codexEntry = entry } else { claudeEntry = entry }
    }
    let compareTasks = [codexEntry, claudeEntry]
    let runs = CanvasCompare.groups(in: compareTasks, since: since)
    let compareAgents = CallCanvasAgent.agents(in: compareTasks, since: since)
    let compareAsks = CallCanvasAsk.asks(cards: [], agents: compareAgents, tasks: compareTasks, compares: runs)
    try require(compareAsks.map(\.chip) == ["Codex 물어요 · App.swift"] && compareAsks.first?.nodeID == "answer-\(codexEntry.id)",
                "a compare entry's ask sits on its answer node (\(compareAsks.map(\.nodeID)))")
    guard case .approval? = CanvasDetail.make(.agent(codexEntry.id), cards: [], agents: compareAgents, pages: [], tasks: compareTasks,
                                              edges: [], compares: runs, now: at(81))?.ask?.item else {
        throw CheckError.failed("canvas ask: the compare entry's chip opens its job's window with the approval")
    }

    var waitA = tests, waitB = files, waitC = worker
    waitA.updatedAt = at(90); waitB.updatedAt = at(30); waitC.updatedAt = at(50)
    let seenAt: [UUID: Date] = [waitA.pendingApproval!.id: at(20), waitB.pendingApproval!.id: at(30), waitC.pendingApproval!.id: at(50)]
    let ordered = CallCanvasAsk.asks(cards: [], agents: CallCanvasAgent.agents(in: [waitA, waitB, waitC], since: since),
                                     tasks: [waitA, waitB, waitC], waited: seenAt)
    try require(CallCanvasAsk.chips(ordered).shown.map(\.id) == [waitA.id, waitB.id] && CallCanvasAsk.chips(ordered).more == 1,
                "a note that bumps updatedAt does not reorder the chips")
    print("DARVIS_CANVAS_ASK_OK")
    #endif
}
