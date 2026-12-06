import Foundation
import CoreGraphics
import DarvisCore
import DarvisUI

@MainActor
func canvasMarkCheck() throws {
    #if os(macOS)
    let task = UUID()
    let agent = CanvasNodeFrame(id: "agent-\(task)", kind: .agent, name: "로그인 고치기", frame: CGRect(x: 600, y: 32, width: 340, height: 214))
    let page = CanvasNodeFrame(id: "page-p1", kind: .page, name: "비교표", frame: CGRect(x: 980, y: 32, width: 380, height: 300))
    let turn = CanvasNodeFrame(id: "turn-t1", kind: .turn, name: "로그인 고쳐줘", frame: CGRect(x: 40, y: 32, width: 260, height: 110))
    let nodes = [turn, agent, page]

    let circle = CGRect(x: 640, y: 60, width: 200, height: 120)
    try require(CanvasMark.target(circle, nodes: nodes)?.id == agent.id, "a box over one agent node picks that agent")

    let spill = CGRect(x: 900, y: 80, width: 300, height: 100)
    try require(CanvasMark.target(spill, nodes: nodes)?.id == page.id, "over two nodes: the one with more overlap")

    let small = CanvasNodeFrame(id: "agent-small", kind: .agent, name: "작은", frame: CGRect(x: 100, y: 100, width: 100, height: 100))
    let big = CanvasNodeFrame(id: "page-big", kind: .page, name: "큰", frame: CGRect(x: 50, y: 50, width: 400, height: 400))
    let inside = CGRect(x: 120, y: 120, width: 50, height: 50)
    try require(CanvasMark.target(inside, nodes: [big, small])?.id == small.id, "equal overlap: the smaller node")
    try require(CanvasMark.target(inside, nodes: [small, big])?.id == small.id, "equal overlap: the smaller node, whatever the order")

    try require(CanvasMark.target(CGRect(x: 320, y: 400, width: 120, height: 80), nodes: nodes) == nil, "over empty canvas: none")
    try require(CanvasMark.target(CGRect(x: 880, y: 200, width: 200, height: 200), nodes: [agent]) == nil, "under 30% of the box: none")

    let worldStroke = [CGPoint(x: 650, y: 70), CGPoint(x: 820, y: 60), CGPoint(x: 830, y: 190), CGPoint(x: 660, y: 200)]
    for viewport in [CallCanvasViewport(), CallCanvasViewport(pan: CGSize(width: -300, height: 120), scale: 1.6),
                     CallCanvasViewport(pan: CGSize(width: 220, height: -40), scale: 0.5)] {
        let viewPoints = worldStroke.map { CGPoint(x: $0.x * viewport.scale + viewport.pan.width, y: $0.y * viewport.scale + viewport.pan.height) }
        let back = viewPoints.map(viewport.world)
        guard let box = CanvasMark.box(back) else { throw CheckError.failed("stroke box") }
        try require(CanvasMark.target(box, nodes: nodes)?.id == agent.id, "same canvas stroke under pan \(viewport.pan) zoom \(viewport.scale): same node")
    }

    try require(CanvasNodeKind(nodeID: "agent-\(task)") == .agent && CanvasNodeKind(nodeID: "work") == .work
                && CanvasNodeKind(nodeID: "page-x") == .page && CanvasNodeKind(nodeID: "turn-x") == .turn
                && CanvasNodeKind(nodeID: "app-42") == .app && CanvasNodeKind(nodeID: "box-a") == .box
                && CanvasNodeKind(nodeID: "zzz-1") == nil, "node kinds from canvas ids")

    let agentMark = CanvasMark(kind: .agent, nodeID: agent.id, name: agent.name, jobID: "2")
    let pageMark = CanvasMark(kind: .page, nodeID: page.id, name: page.name)
    let other = CanvasNodeFrame(id: "agent-\(UUID())", kind: .agent, name: "문서 쓰기", frame: CGRect(x: 600, y: 270, width: 340, height: 214))
    let otherMark = CanvasMark(kind: .agent, nodeID: other.id, name: other.name, jobID: "3")
    let words = "테스트도 추가해"
    try require(CanvasMark.text(words, marks: [agentMark, otherMark]).contains("캔버스 표시: agent 로그인 고치기\n캔버스 표시: agent 문서 쓰기"),
                "marks on two call jobs: both mark lines, in drawing order")
    let again = CanvasMark(kind: .agent, nodeID: agent.id, name: agent.name, jobID: "2")
    try require(CanvasMark.text(words, marks: [agentMark, pageMark, again]).components(separatedBy: "캔버스 표시:").count == 4,
                "several strokes: every mark rides the line")

    let heardEnd = Date(timeIntervalSince1970: 2_000_000)
    let lastWord = heardEnd.addingTimeInterval(-VoiceActivityDetector.Config.callEndSilence)
    var queue = CanvasMarkQueue()
    queue.add(agentMark, at: lastWord.addingTimeInterval(-3))
    queue.add(pageMark, at: lastWord.addingTimeInterval(RedlineCall.grace / 2))
    queue.add(otherMark, at: lastWord.addingTimeInterval(RedlineCall.grace + 1))
    let taken = queue.take(upTo: heardEnd)
    try require(taken.map(\.id) == [agentMark.id, pageMark.id] && queue.waiting.map(\.id) == [otherMark.id],
                "a line takes marks made before its last word plus the grace; later ones wait")
    queue.clear()
    try require(queue.waiting.isEmpty, "leaving the canvas drops the waiting marks")

    let cardA = CanvasNodeFrame(id: "agent-a", kind: .agent, name: "로그인 UI", frame: CGRect(x: 40, y: 40, width: 300, height: 112))
    let cardB = CanvasNodeFrame(id: "agent-b", kind: .agent, name: "AuthSession.swift", frame: CGRect(x: 380, y: 40, width: 300, height: 112))
    let arrowAB = [CGPoint(x: 180, y: 95), CGPoint(x: 360, y: 95), CGPoint(x: 500, y: 95)]
    try require(CanvasMark.targets(points: arrowAB, nodes: [cardA, cardB]).map(\.id) == [cardA.id, cardB.id],
                "cross-card arrow A → B must return [A, B] in drawing order")
    let arrowBA = arrowAB.reversed().map { $0 }
    try require(CanvasMark.targets(points: arrowBA, nodes: [cardA, cardB]).map(\.id) == [cardB.id, cardA.id],
                "cross-card arrow B → A must return [B, A] in drawing order")
    let lassoAB = [
        CGPoint(x: 20, y: 20), CGPoint(x: 700, y: 20), CGPoint(x: 700, y: 170),
        CGPoint(x: 20, y: 170), CGPoint(x: 24, y: 24)
    ]
    try require(CanvasMark.targets(points: lassoAB, nodes: [cardA, cardB]).map(\.id) == [cardA.id, cardB.id],
                "closed lasso encircling A and B must return both cards")
    let singleCard = [CGPoint(x: 100, y: 60), CGPoint(x: 240, y: 60), CGPoint(x: 240, y: 120), CGPoint(x: 100, y: 120)]
    try require(CanvasMark.targets(points: singleCard, nodes: [cardA, cardB]).map(\.id) == [cardA.id],
                "single-card circle must still pick only that card")
    let emptyStroke = [CGPoint(x: 100, y: 300), CGPoint(x: 220, y: 340)]
    try require(CanvasMark.targets(points: emptyStroke, nodes: [cardA, cardB]).isEmpty,
                "stroke over empty canvas must return no targets")

    try canvasLineRulesCheck()
    #endif
}

@MainActor
private func canvasLineRulesCheck() throws {
    let job2 = UUID(), job3 = UUID(), gone = UUID()
    let app2 = CanvasMark(kind: .app, nodeID: "app-\(job2)", name: "가계부 앱", box: CGRect(x: 700, y: 400, width: 120, height: 60))
    let agent2 = CanvasMark(kind: .agent, nodeID: "agent-\(job2)", name: "가계부 앱")
    let agent3 = CanvasMark(kind: .agent, nodeID: "agent-\(job3)", name: "문서 쓰기")
    let box2 = CanvasMark(kind: .box, nodeID: "box-summary", name: "합계")
    let page = CanvasMark(kind: .page, nodeID: "page-p1", name: "비교표")
    let card = CanvasMark(kind: .card, nodeID: "card-darvis.t-login-copy", name: "로그인 문구")
    let appGone = CanvasMark(kind: .app, nodeID: "app-\(gone)", name: "")
    let live: Set<String> = [app2.nodeID, agent2.nodeID, agent3.nodeID, box2.nodeID, page.nodeID, card.nodeID, appGone.nodeID]
    let jobs = [app2.nodeID: "2", agent2.nodeID: "2", box2.nodeID: "2", agent3.nodeID: "3"]
    let cards: Set<String> = [card.nodeID]
    func decide(_ words: String, _ marks: [CanvasMark], gone: [String: String] = [:]) -> CanvasLineOutcome {
        CanvasLineRoute.decide(words, marks: marks, liveNodes: live, liveJobs: jobs, cards: cards, goneFrames: gone)
    }

    try require(decide("이거 어디서 나와?", [app2]) == .trace(app2), "app mark + a where-question → 코드 찾기")
    guard case .draft(let draftWords, let draftMarks) = decide("이것도 나중에 해야 돼", [agent2]) else { throw CheckError.failed("agent mark + later → not a draft") }
    try require(draftWords == "이것도 나중에 해야 돼" && draftMarks == [agent2], "agent mark + later words → one draft, nothing sent")
    try require(decide("이거 어디서 나와? 나중에 고쳐", [app2]) == .trace(app2), "the order is fixed: 코드 찾기 before 초안")
    try require(CanvasLineRoute.asksDraft("보드에 올려 줘") && CanvasLineRoute.asksDraft("카드로 남겨") && !CanvasLineRoute.asksDraft("이 버튼 더 크게"),
                "draft words: later, to a card, onto the board")
    try require(CanvasLineRoute.asksGrouping("카드로 정리해") && !CanvasLineRoute.asksDraft("카드로 정리해"), "카드로 정리해 groups drafts; it is not a draft")
    guard case .continueJob("2", let text, let appMark) = decide("이 버튼 더 크게", [app2]) else { throw CheckError.failed("app mark → not 이어서 job 2") }
    try require(appMark == app2 && text.hasPrefix("이 버튼 더 크게"), "app mark (job 2) → 이어서 job 2 with the frame for its crop")
    guard case .continueJob("2", _, nil) = decide("합계를 맨 위로", [box2]) else { throw CheckError.failed("box mark → not 이어서 job 2") }
    guard case .continueJob("2", _, _) = decide("색 바꿔", [agent2, app2, page]) else { throw CheckError.failed("one job twice + a page → not 이어서") }
    guard case .continueCard("darvis.t-login-copy", _) = decide("테스트도 추가해 줘", [card]) else { throw CheckError.failed("card mark → not 이어서 card") }
    guard case .desk = decide("이거 둘 다 고쳐", [agent2, agent3]) else { throw CheckError.failed("two jobs → not desk") }
    guard case .desk = decide("이거 표로 만들어", [page]) else { throw CheckError.failed("only a page → not desk") }
    try require(decide("오늘 날씨 어때", []) == .unchanged("오늘 날씨 어때"), "no mark and no named agent → as today (the desk)")
    try require(decide("Codex로 README.md 고쳐줘", []) == .unchanged("Codex로 README.md 고쳐줘"), "no mark + a named agent → as today (#669's coding prompt)")
    guard case .desk(let goneText) = decide("이 화면 다시 만들어", [appGone], gone: [appGone.nodeID: "알림 설정 화면"]) else { throw CheckError.failed("gone job frame → not desk") }
    try require(goneText.contains("캔버스 표시: app 알림 설정 화면"), "a frame whose job is gone names its task title in the desk line")
    try require(CanvasLineRoute.decide("고쳐", marks: [agent2], liveNodes: [], liveJobs: jobs) == .gone, "a marked node gone → sent nowhere")
    try require(CanvasBoardCommand.parse("전 캔버스") == .previous, "job mark + 전 캔버스 → the board switches (a control line)")
    print("PASS: canvas-mark every line becomes exactly one outcome in the fixed order")

    try require(CanvasLineRoute.chip(.continueJob(jobID: "2", text: "", appMark: nil)) == "2번에 이어서"
                && CanvasLineRoute.chip(.continueCard(cardID: "x", text: "")) == "카드 고치는 중"
                && CanvasLineRoute.chip(.desk(""), newJob: "3") == "새 작업 3번" && CanvasLineRoute.chip(.trace(app2)) == "코드 찾는 중"
                && CanvasLineRoute.chip(.draft(words: "", marks: [])) == "초안 +1" && CanvasLineRoute.chatChip == "대화", "one chip per outcome")
    print("PASS: canvas-mark a chip names each outcome")

    let board = CanvasBoard(name: "halo 로그인", folder: "/Users/alex/Projects/halo")
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let drafts = [CanvasDraft(words: "버튼 색", marks: [agent2.line], nodeID: agent2.nodeID, jobTitle: "가계부 앱", folder: "/p", branch: "darvis/ab12", lastResult: "작동해요", createdAt: t0),
                  CanvasDraft(words: "문구 다듬기", nodeID: agent2.nodeID, createdAt: t0.addingTimeInterval(1)),
                  CanvasDraft(words: "아이콘", nodeID: agent2.nodeID, createdAt: t0.addingTimeInterval(2)),
                  CanvasDraft(words: "로그 정리", createdAt: t0.addingTimeInterval(3)),
                  CanvasDraft(words: "알림 테스트", createdAt: t0.addingTimeInterval(4))]
    guard let batch = CanvasCardBatch.make(board: board, drafts: drafts) else { throw CheckError.failed("no batch") }
    try require(batch.cards.count == 3 && batch.cards[0].draftIDs.count == 3, "five drafts (three on one node) → three cards")
    try require(batch.cards[0].body.contains("## Context") && batch.cards[0].body.contains("## State") && batch.cards[0].body.contains("## Next")
                && batch.cards[0].body.contains("브랜치: darvis/ab12") && batch.cards[0].body.contains("마지막 결과: 작동해요"),
                "a card body holds Context / State / Next with the drafts' job, branch and last result")
    try require(CanvasCardBatch.make(board: board, drafts: drafts.reversed()) == batch, "the same drafts make the same batch (request ids keyed by board and drafts)")
    try require(Set(batch.cards.map(\.requestID)).count == 3 && batch.cards.allSatisfy { $0.body.contains($0.requestID) }, "each card carries its own request id")
    var withDrafts = board
    withDrafts.drafts = drafts
    let data = try JSONEncoder().encode(withDrafts)
    try require(try JSONDecoder().decode(CanvasBoard.self, from: data).drafts.count == 5, "drafts are saved with the board")
    let old = try JSONSerialization.data(withJSONObject: ["version": 1, "id": UUID().uuidString, "name": "예전", "folder": "", "createdAt": 0.0,
                                                          "changedAt": 0.0, "taskIDs": [], "cardIDs": [], "moves": [:], "pageIDs": [], "pictures": []])
    try require((try? JSONDecoder().decode(CanvasBoard.self, from: old))?.drafts.isEmpty == true, "a board saved before drafts still loads")
    print("PASS: canvas-mark drafts on one node become one card; five drafts → three cards in one batch")

    let goals = [DasksGoal(id: "darvis", repo: "example-org/darvis", versionTarget: "darvis.m-v1",
                           milestones: [.init(id: "darvis.m-v0", status: "done"), .init(id: "darvis.m-v1", status: "active")]),
                 DasksGoal(id: "halo", repo: nil, milestones: [.init(id: "halo.m-a", status: "active")])]
    try require(DasksGoal.goal(remote: "git@github.com:example-org/darvis.git", folder: "/x/whatever", in: goals)?.id == "darvis", "goal from the folder's remote")
    try require(DasksGoal.goal(remote: nil, folder: "/Users/alex/Projects/halo", in: goals)?.activeMilestone == "halo.m-a", "goal from the folder name; its active milestone")
    let filed = try DasksDraft(project: "darvis", title: batch.cards[0].title, body: batch.cards[0].body).filed(milestone: "darvis.m-v1", project: board.name)
    let create = DasksRequests.create(URL(string: "https://board.example")!, draft: filed, session: "s", csrf: "c")
    let sent = try JSONSerialization.jsonObject(with: create.httpBody ?? Data()) as? [String: Any]
    try require(sent?["milestone"] as? String == "darvis.m-v1" && sent?["project"] as? String == "halo 로그인" && sent?["goal"] as? String == "darvis",
                "create sends goal, milestone and project")
    do { _ = try filed.filed(milestone: "everest.m-v1", project: nil); throw CheckError.failed("a milestone of another goal was accepted") } catch is DasksBoardError {}
    let message = try DasksRequests.message(URL(string: "https://board.example")!, card: "darvis.t-login-copy", requestID: "darvis-fix-1234abcd",
                                            text: "Darvis 통화에서 고침: 테스트 추가", session: "s", csrf: "c")
    let body = try JSONSerialization.jsonObject(with: message.httpBody ?? Data()) as? [String: Any]
    try require(message.url?.path == "/api/tasks/darvis.t-login-copy/messages" && body?["kind"] as? String == "fyi" && body?["request_id"] as? String == "darvis-fix-1234abcd",
                "the conclusion is one fyi card message with a request id")
    print("PASS: canvas-mark cards are filed with goal, milestone and project; the conclusion is one card message")

    guard let plan = CanvasCardFixPlan.make(card: "darvis.t-login-copy", status: "review", claimedBy: nil, prHead: "human/darvis.t-login-copy",
                                           prOpen: true, base: "main", stamp: "20261127040000") else { throw CheckError.failed("no plan") }
    try require(plan.source == "human/darvis.t-login-copy" && plan.pushTo == plan.source && !plan.ownBranch && plan.worktree.hasPrefix(CanvasCardFixPlan.prefix),
                "no live builder: the job works on the card's PR branch and pushes back to it")
    try require(CallJobPool.lane(plan.jobText("테스트도 추가해 줘", title: "로그인 문구")) == .coding, "the card fix is a coding call job")
    let done = plan.conclusion(change: "로그인 문구 테스트 추가", commit: "0123456789abcdef", check: "에이전트 성공")
    try require(done.contains("브랜치: human/darvis.t-login-copy@0123456789") && done.contains("확인: 에이전트 성공") && done.split(separator: "\n").count == 3,
                "the conclusion: what changed, branch@commit, the check line; no transcript")
    guard let busy = CanvasCardFixPlan.make(card: "darvis.t-login-copy", status: "doing", claimedBy: "human-claude@studio-1", prHead: "human/darvis.t-login-copy",
                                           prOpen: true, base: "main", stamp: "20261127040000") else { throw CheckError.failed("no busy plan") }
    try require(busy.ownBranch && busy.source == "human/darvis.t-login-copy" && busy.pushTo != busy.source && busy.pushTo.hasPrefix("darvis/fix-")
                && busy.conclusion(change: "x", commit: "abc", check: "ok").contains(busy.pushTo), "a live builder: own branch from the card's; the conclusion names it")
    let fresh = CanvasCardFixPlan.make(card: "darvis.t-new", status: "todo", claimedBy: nil, prHead: nil, prOpen: false, base: "main", stamp: "1")
    try require(fresh?.source == "main" && fresh?.pushTo == "darvis/darvis.t-new", "no PR: a new branch from the base")
    try require(CanvasCardFixPlan.make(card: "x", status: "todo", claimedBy: nil, prHead: "main", prOpen: true, base: "main", stamp: "1") == nil,
                "never pushes to main")
    print("PASS: canvas-mark a card node line fixes the card on its branch, or on an own branch while another session builds it")

    let node = CGRect(x: 680, y: 380, width: 460, height: 320)
    guard let crop = CodeTrace.crop(mark: app2.box!, node: node, bar: 28, imageSize: CGSize(width: 1280, height: 800)) else { throw CheckError.failed("no crop") }
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-canvas-line-\(UUID())")
    defer { try? FileManager.default.removeItem(at: base) }
    let picture = try PointingFolder(base: base).save(Data([0x89, 0x50, 0x4E, 0x47]), number: 1, kind: .stroke, seconds: nil, rect: crop)
    let steer = RedlineCall.withPictures("이 버튼 더 크게", marks: [RedlineMark(number: 1, wordIndex: 3, path: picture.path)], english: false)
    try require(picture.path.hasPrefix(base.standardizedFileURL.resolvingSymlinksInPath().path) || picture.path.hasPrefix(base.path),
                "the crop is saved inside the pointing store")
    try require(steer.components(separatedBy: picture.path).count == 2, "the follow-up carries exactly one cropped picture")
    print("PASS: canvas-mark an app frame follow-up carries one cropped picture from the pointing store")

    let session = CallVisibleSession()
    let first = CallVisible.makeSend(kind: .steer(jobID: "2", text: "버튼 더 크게"), jobs: [], nextID: "2", say: "2번에 전할게요")
    session.present(.countdown(first), jobs: [], decidedAt: Date(), now: Date())
    guard let pending = session.countdownSend, case .steer("2", let earlier) = pending.kind else { throw CheckError.failed("no countdown send") }
    try require(decide("색도 파랗게", [app2]) == .continueJob(jobID: "2", text: CanvasMark.text("색도 파랗게", marks: [app2]), appMark: app2),
                "the second line is aimed at the same job")
    let merged = earlier + "\n" + CanvasMark.text("색도 파랗게", marks: [app2])
    try require(merged.hasPrefix("버튼 더 크게\n색도 파랗게"), "inside the undo window the two lines join one prompt, in order")
    _ = session.fire(now: Date().addingTimeInterval(CallVisible.countdown + 1))
    try require(session.countdownSend == nil, "after the window a third line finds no countdown: its own unit")
    print("PASS: canvas-mark lines to one job inside the undo window join one prompt")
}
