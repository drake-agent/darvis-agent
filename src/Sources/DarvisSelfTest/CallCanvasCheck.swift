import Foundation
import DarvisCore
import DarvisUI

@MainActor
func callCanvasCheck() async throws {
    #if os(macOS)
    let since = Date(timeIntervalSince1970: 1_791_440_000)
    func turn(_ prompt: String, at seconds: Double, status: TaskStatus = .completed, plan: Bool = false, screen: Bool = false,
              result: String? = nil) -> TaskRecord {
        var record = TaskRecord(kind: .conversation, title: "대화", prompt: prompt, target: "Darvis", status: status, result: result,
                                createdAt: since.addingTimeInterval(seconds), updatedAt: since.addingTimeInterval(seconds + 1))
        if plan {
            record.conversationPlan = ConversationPlan(title: "비교표", steps: [AgentPlanItem(text: "화면 읽기", status: .inProgress)],
                                                       startedAt: since.addingTimeInterval(seconds))
        }
        if screen {
            record.conversationSteps = [ConversationStep(tool: "press_element", verb: "누르기", target: "Numbers", result: nil, state: .running,
                                                         acts: true, thumbnail: nil)]
        }
        return record
    }

    let planning = turn("비교표 만들어줘", at: 5, status: .running, plan: true)
    try require(CallLayout.layout(for: planning) == .work, "a planning turn asks for the work panel")
    try require(CallLayout.resolved(.work, canvas: false, desktop: false, lite: false) == .work, "unpressed: the work panel, not the canvas")
    try require(CallLayout.resolved(.call, canvas: false, desktop: false, lite: false) == .call, "unpressed: the plain call")

    let done = turn("오늘 남은 일 뭐 있어?", at: 2, result: "세 개요.\n둘째 줄")
    for task in [planning, done, turn("메일 보내줘", at: 9, status: .awaitingInput)] {
        try require(CallLayout.resolved(CallLayout.layout(for: task), canvas: true, desktop: false, lite: false) == .canvas,
                    "pressed: \(task.prompt) keeps the canvas")
    }

    let acting = turn("Numbers에 넣어줘", at: 12, status: .running, plan: true, screen: true)
    try require(CallLayout.layout(for: acting) == .column, "a running screen turn asks for the column")
    try require(CallLayout.resolved(.column, canvas: true, desktop: false, lite: false) == .column, "pressed: the column still wins while Darvis acts")
    var finished = acting
    finished.status = .completed
    try require(CallLayout.resolved(CallLayout.layout(for: finished), canvas: true, desktop: false, lite: false) == .canvas,
                "pressed: the canvas comes back after the screen work")

    try require(CallLayout.resolved(CallLayout.layout(for: planning), canvas: false, desktop: false, lite: false) == .work,
                "face pressed: back to the layout the turn asks for")

    try require(CallLayout.resolved(.work, canvas: true, desktop: false, lite: true) == .pill, "lite stays the pill")
    try require(CallLayout.resolved(.work, canvas: true, desktop: true, lite: false) == .bubble, "desktop mode stays the bubble")

    let before = turn("어제 거", at: -60)
    let cards = CallCanvasCard.cards(in: [planning, before, done], since: since)
    try require(cards.map(\.said) == ["오늘 남은 일 뭐 있어?", "비교표 만들어줘"], "this call's turns only, in time order")
    try require(cards.first?.result == "세 개요.", "a card shows the answer's first line")
    try require(cards.map(\.hasWork) == [false, true], "the planning turn carries the work panel")

    var parent = turn("오늘 일정 알려줘", at: -300, result: "10시 회의 하나요.")
    parent.messages = [ConversationMessage(role: .user, text: "오늘 일정 알려줘", createdAt: since.addingTimeInterval(-300)),
                       ConversationMessage(role: .assistant, text: "10시 회의 하나요.", createdAt: since.addingTimeInterval(-298)),
                       ConversationMessage(role: .user, text: "고마워", createdAt: since.addingTimeInterval(30)),
                       ConversationMessage(role: .assistant, text: "네", createdAt: since.addingTimeInterval(31))]
    let followed = CallCanvasCard.cards(in: [done, parent], since: since)
    try require(followed.map(\.said) == ["오늘 남은 일 뭐 있어?", "고마워"] && followed.last?.result == "네",
                "a follow-up said in the call is a card with its own answer")

    let pinned = turn("오늘 남은 일 뭐 있어?", at: 3, result: "세 개요.")
    try require(CallCanvasCard.cards(in: [done, pinned], since: since, skipping: [pinned.id]).count == 1,
                "the call's own chat row is not a second card")

    var waiting = turn("새 문서 만들어줘", at: 20, status: .awaitingApproval, plan: true)
    var approval = CodexApprovalRequest(kind: .browser, command: "앱 버튼 누르기: Numbers · 새 문서", cwd: CallApproval.screenTarget, reason: "r")
    approval.proposalDigest = String(repeating: "cd", count: 32)
    waiting.pendingApproval = approval
    let shown = CallWindowState.shownApproval(tasks: [done, waiting], since: since, lite: false, liteCard: .none, layout: .canvas, visible: true)
    try require(shown?.taskID == waiting.id, "the canvas shows the waiting turn's approval")
    try require(CallWindowState.shownApproval(tasks: [done, waiting], since: since, lite: false, liteCard: .none, layout: .call, visible: true) == nil,
                "the plain call still shows none")
    let working = turn("메일 초안 써 둬", at: 6, status: .running)
    try require(CallCanvasCard.working(in: [done, planning, working], since: since) == 2, "the badge counts this call's unfinished turns")
    try require(CallCanvasCard.working(in: [done], since: since) == 0, "no unfinished turn, no badge")

    let long = "장바구니 거 비교표로 만들어서 Numbers에 넣고 제일 싼 것도 짚어줘"
    try require(CallCanvasCard.short(long) == String(long.prefix(28)) + "…" && CallCanvasCard.short("고마워") == "고마워",
                "a pill shortens a long turn")
    let coding = TaskRecord(kind: .claude, title: "로그인 테스트", prompt: "로그인 모듈 테스트 추가해 줘", target: "Claude Code", status: .running,
                            createdAt: since.addingTimeInterval(50), updatedAt: since.addingTimeInterval(51))
    try require(CallCanvasCard.working(in: [done, coding], since: since) == 1, "a running coding job of the call counts on the badge")
    let pills = CallCanvasCard.pills(in: [done, coding], since: since, count: 2)
    try require(pills.map(\.text) == ["오늘 남은 일 뭐 있어?", "Claude Code · 로그인 테스트"], "a coding job is a pill, in time order")
    var claude = TaskRecord(kind: .claude, title: "README 오탈자", prompt: "README 오탈자만 고쳐줘", target: "Claude Code", status: .running,
                            createdAt: since.addingTimeInterval(40), updatedAt: since.addingTimeInterval(60))
    claude.steps = [AgentStep(kind: .read, tool: "Read", detail: "README.md", state: .done),
                    AgentStep(kind: .edit, tool: "Edit", detail: "README.md", added: 2, removed: 1, state: .done),
                    AgentStep(kind: .run, tool: "Bash", detail: "swift build", state: .running)]
    let older = TaskRecord(kind: .codex, title: "옛 일", prompt: "x", target: "Codex", status: .completed,
                           createdAt: since.addingTimeInterval(-90), updatedAt: since.addingTimeInterval(-80))
    let agents = CallCanvasAgent.agents(in: [older, claude, done], since: since)
    try require(agents.count == 1 && agents[0].agent == .claude, "only this call's coding jobs are agent nodes")
    try require(agents[0].lines.map(\.text) == ["읽는 중 · README.md", "고치는 중 · README.md +2 −1", "실행 중 · swift build"],
                "an agent node lists its steps as terminal lines")
    try require(agents[0].lines.last?.state == .running && agents[0].now.hasPrefix("실행 중"), "the running step leads the tag")

    let oldPage = LivePage(title: "어제 보드", kind: .note, created: since.addingTimeInterval(-900), updated: since.addingTimeInterval(-800))
    let newPage = LivePage(title: "비교표", kind: .note, created: since.addingTimeInterval(50), updated: since.addingTimeInterval(55))
    try require(CallCanvasPages.pages([oldPage, newPage], since: since).map(\.title) == ["비교표"], "only pages made in the call")

    let memos = (1...4).map { LivePage(title: "메모 \($0)", kind: .note, created: since.addingTimeInterval(Double(60 + $0)), updated: since.addingTimeInterval(Double(60 + $0))) }
    try require(CallCanvasPages.pages(memos, since: since).count == 4, "every page made in the call is framed")

    var refreshed = oldPage
    refreshed.updated = since.addingTimeInterval(120)
    refreshed.refreshedAt = since.addingTimeInterval(120)
    try require(CallCanvasPages.pages([refreshed], since: since).isEmpty, "a background refresh does not bring an old page in")

    let handedEarlier = TaskRecord(kind: .claude, title: "고치기", prompt: "고쳐줘", target: "Claude Code", status: .completed,
                            createdAt: since.addingTimeInterval(-120), updatedAt: since.addingTimeInterval(10))
    var autoReview = TaskRecord(kind: .codex, title: "리뷰", prompt: "리뷰", target: "Codex", status: .running,
                                createdAt: since.addingTimeInterval(12), updatedAt: since.addingTimeInterval(13))
    autoReview.reviewOf = handedEarlier.id
    var ownReview = autoReview
    ownReview.id = UUID()
    ownReview.reviewOf = claude.id
    ownReview.createdAt = since.addingTimeInterval(70)
    let reviewed = CallCanvasAgent.agents(in: [handedEarlier, autoReview, claude, ownReview], since: since).map(\.id)
    try require(reviewed == [claude.id, ownReview.id], "a review belongs to the call its work began in")

    var followUp = TaskRecord(kind: .codex, title: "이어서", prompt: "테스트도 추가해", target: "Codex", status: .running,
                              createdAt: since.addingTimeInterval(80), updatedAt: since.addingTimeInterval(81))
    followUp.parentTaskID = handedEarlier.id
    try require(CallCanvasAgent.agents(in: [handedEarlier, followUp], since: since).map(\.id) == [followUp.id],
                "a follow-up sent in the call is a node even when its parent is older")

    let view = CallCanvasViewport(pan: CGSize(width: 30, height: -20), scale: 1)
    let anchor = CGPoint(x: 400, y: 300)
    let zoomed = view.zoomed(by: 1.5, at: anchor)
    let kept = view.world(anchor), moved = zoomed.world(anchor)
    try require(abs(kept.x - moved.x) < 0.001 && abs(kept.y - moved.y) < 0.001 && zoomed.scale == 1.5, "zoom keeps the anchor's point")
    try require(view.zoomed(by: 100, at: anchor).scale == CallCanvasViewport.range.upperBound && view.zoomed(by: 0, at: anchor) == view,
                "zoom stays in range; a bad factor changes nothing")

    let asking = turn("로그인 고치고 계획도 짜줘", at: 100, status: .completed, result: "둘에게 맡겼어요.")
    var build = TaskRecord(kind: .claude, title: "로그인 고치기", prompt: "고쳐줘", target: "Claude Code", status: .completed,
                           createdAt: since.addingTimeInterval(102), updatedAt: since.addingTimeInterval(140))
    build.dispatchedBy = asking.id
    var plan = TaskRecord(kind: .codex, title: "계획", prompt: "계획", target: "Codex", status: .running,
                          createdAt: since.addingTimeInterval(103), updatedAt: since.addingTimeInterval(110))
    plan.dispatchedBy = asking.id
    var review = TaskRecord(kind: .codex, title: "리뷰", prompt: "리뷰", target: "Codex", status: .running,
                            createdAt: since.addingTimeInterval(141), updatedAt: since.addingTimeInterval(150))
    review.reviewOf = build.id
    var more = TaskRecord(kind: .claude, title: "테스트 추가", prompt: "테스트도", target: "Claude Code", status: .completed,
                          createdAt: since.addingTimeInterval(160), updatedAt: since.addingTimeInterval(170))
    more.parentTaskID = build.id
    var asking2 = asking
    asking2.updatedAt = since.addingTimeInterval(101)
    let made = LivePage(title: "계획 메모", kind: .note, created: since.addingTimeInterval(100.5), updated: since.addingTimeInterval(100.5))
    let stray = LivePage(title: "따로", kind: .note, created: since.addingTimeInterval(400), updated: since.addingTimeInterval(400))
    let graphTasks = [asking2, build, plan, review, more]
    let graphCards = CallCanvasCard.cards(in: graphTasks, since: since)
    let graphAgents = CallCanvasAgent.agents(in: graphTasks, since: since)
    let graph = CanvasGraph.edges(cards: graphCards, agents: graphAgents, pages: [made, stray], tasks: graphTasks)
    let turnNode = "turn-\(graphCards[0].id)"
    try require(graph.contains(CanvasEdge(from: turnNode, to: "agent-\(build.id)", kind: .spawn, live: false))
                && graph.contains(CanvasEdge(from: turnNode, to: "agent-\(plan.id)", kind: .spawn, live: true)),
                "a turn has a line to each job it started; a running job's line is live")
    try require(graph.contains(CanvasEdge(from: "agent-\(build.id)", to: "agent-\(review.id)", kind: .review, live: true)),
                "a build has a line to its cross review")
    try require(graph.contains(CanvasEdge(from: "agent-\(build.id)", to: "agent-\(more.id)", kind: .followUp, live: false)),
                "a job has a line to Alex's follow-up")
    try require(graph.contains(CanvasEdge(from: turnNode, to: "page-\(made.id)", kind: .page, live: false))
                && !graph.contains { $0.to == "page-\(stray.id)" }, "a page made during a turn hangs off that turn; a stray page has no line")
    try require(graph.count == 5, "one line per relation, no extras (got \(graph.count))")
    try require(CanvasLayout.stacked(graphAgents, edges: graph).map(\.id) == [build.id, review.id, more.id, plan.id],
                "a review and a follow-up stand under the job they hang off")
    let lonely = CanvasGraph.edges(cards: graphCards, agents: graphAgents.filter { $0.id != build.id }, pages: [], tasks: graphTasks)
    try require(!lonely.contains { $0.kind == .review || $0.kind == .followUp }, "a line needs both ends on the canvas")

    var overlapA = turn("메모 남겨줘", at: 500), overlapB = turn("날씨 알려줘", at: 505)
    overlapA.updatedAt = since.addingTimeInterval(540); overlapB.updatedAt = since.addingTimeInterval(535)
    let memo = LivePage(title: "메모", kind: .note, created: since.addingTimeInterval(520), updated: since.addingTimeInterval(520))
    let both = [overlapA, overlapB]
    try require(CanvasGraph.edges(cards: CallCanvasCard.cards(in: both, since: since), agents: [], pages: [memo], tasks: both).isEmpty,
                "a page made while two turns ran has no line")
    let turnRect = CGRect(x: 40, y: 32, width: 260, height: 96), jobRect = CGRect(x: 340, y: 32, width: 340, height: 214)
    let pageRect = CGRect(x: 720, y: 32, width: 380, height: 300)
    let arc = CanvasGraph.curve(from: turnRect, to: pageRect, avoiding: [turnRect, jobRect, pageRect])
    try require(arc.start == CGPoint(x: turnRect.midX, y: 32) && arc.c1.y < 32 && arc.end == CGPoint(x: pageRect.midX, y: 32),
                "a line with a node in its way arcs over the top")

    let left = CanvasGraph.curve(from: CGRect(x: 500, y: 0, width: 340, height: 214), to: CGRect(x: 0, y: 300, width: 340, height: 214))
    let right = CanvasGraph.curve(from: CGRect(x: 0, y: 0, width: 260, height: 96), to: CGRect(x: 400, y: 0, width: 340, height: 214))
    try require(left.start.x == 500 && left.end.x == 340 && right.start.x == 260 && right.end.x == 400 && right.start.y == right.end.y,
                "lines run side to side toward the other node")

    let history = (0..<10).map { turn("말 \($0)", at: Double(1000 + $0 * 10)) }
    let span = WorkCanvasSpan.since(history)
    try require(CallCanvasCard.cards(in: history, since: span).map(\.said) == (2..<10).map { "말 \($0)" }, "the chat canvas keeps the newest eight turns")
    try require(WorkCanvasSpan.since(Array(history.prefix(3))) == .distantPast, "a short history is shown whole")
    let wide = CGRect(x: 40, y: 32, width: 3000, height: 600)
    let fit = CallCanvasViewport.fitting(wide, in: CGSize(width: 1120, height: 700))
    try require(fit.scale < 1 && 40 + 3000 * fit.scale <= 1120 + 40 * fit.scale + 1, "a wide canvas starts zoomed out to fit")
    try require(CallCanvasViewport.fitting(CGRect(x: 40, y: 32, width: 300, height: 100), in: CGSize(width: 1120, height: 700)).scale == 1,
                "a small canvas is not zoomed in past 100 %")

    let comparing = turn("@디자이너 @설계자 로그인 화면 비교해 줘", at: 600)
    let group = UUID()
    let compareTasks = (0..<2).map { slot -> TaskRecord in
        var task = TaskRecord(kind: slot == 0 ? .codex : .claude, title: "비교", prompt: "로그인 화면", target: "Codex", status: .completed,
                              result: slot == 0 ? "버튼을 키워요." : "구조를 나눠요.", createdAt: since.addingTimeInterval(602 + Double(slot)),
                              updatedAt: since.addingTimeInterval(640))
        task.dispatchedBy = comparing.id
        task.agentMode = .plan
        task.agentOutcome = .succeeded
        task.compare = CompareMark(group: group, slot: slot, size: 2, question: "로그인 화면", bot: slot == 0 ? "디자이너" : "설계자")
        task.compareOutcome = CompareOutcome(synthesis: "B를 추천해요.", recommended: 1, summarizedAt: since.addingTimeInterval(650))
        return task
    }
    let compareAll = [comparing] + compareTasks
    let runs = CanvasCompare.groups(in: compareAll, since: since)
    let compareCards = CallCanvasCard.cards(in: compareAll, since: since)
    let plain = CanvasCompare.excluding(CallCanvasAgent.agents(in: compareAll, since: since), runs)
    try require(runs.count == 1 && runs[0].entries.map(\.agent) == ["디자이너", "설계자"] && plain.isEmpty,
                "a compare group is one block; its entries are not plain agent nodes")
    let compareEdges = CanvasGraph.edges(cards: compareCards, agents: plain, pages: [], tasks: compareAll, compares: runs)
    let questionNode = CanvasCompare.questionID(runs[0])
    try require(compareEdges.contains(CanvasEdge(from: "turn-\(compareCards[0].id)", to: questionNode, kind: .spawn, live: false))
                && runs[0].entries.allSatisfy { entry in compareEdges.contains(CanvasEdge(from: questionNode, to: CanvasCompare.answerID(entry), kind: .compare, live: false)) }
                && compareEdges.count == 3, "lines: the asking turn to the question, the question to each answer")
    let blockFrames = CanvasLayout.frames(cards: compareCards, agents: plain, pages: [], showsWork: false, edges: compareEdges, compares: runs)
    let questionFrame = blockFrames[questionNode]!, answerFrames = runs[0].entries.map { blockFrames[CanvasCompare.answerID($0)]! }
    try require(answerFrames.allSatisfy { $0.minX > questionFrame.maxX && $0.minX == answerFrames[0].minX } && answerFrames[1].minY > answerFrames[0].maxY,
                "the question on the left, the answers in one column on its right")
    try require(runs[0].recommended == 1 && CanvasCompare.canPick(runs[0], runs[0].entries[1]), "B is recommended and can be picked")
    try require(CanvasCompare.pickLine(runs[0], runs[0].entries[1]).contains(group.uuidString)
                && CanvasCompare.pickLine(runs[0], runs[0].entries[1]).contains("B(설계자)")
                && CanvasCompare.pickLine(runs[0], runs[0].entries[1]).contains("pick_variant"), "이걸로 names the group, the slot and pick_variant")
    var pickedTasks = compareTasks
    for index in pickedTasks.indices { pickedTasks[index].compareOutcome?.picked = 0 }
    let pickedRun = CanvasCompare.groups(in: [comparing] + pickedTasks, since: since)[0]
    try require(pickedRun.entries.allSatisfy { !CanvasCompare.canPick(pickedRun, $0) }, "after a pick, no 이걸로")
    let composer = DarvisViewModel()
    let finishedJob = turn("오늘 일정 정리해 줘", at: 700, result: "세 개요.")
    composer.tasks = [finishedJob]
    let target = finishedJob.id
    try require(composer.selectFollowUpTask(target), "a finished turn can be the 이어서 지시 target")
    composer.draft = "나중에 보낼 초안"
    composer.sendCanvasLine(CanvasCompare.pickLine(runs[0], runs[0].entries[1]))
    try require(composer.draft == "나중에 보낼 초안" && composer.followUpTaskID == target, "이걸로 keeps the draft and the 이어서 지시 target")
    print("DARVIS_CALL_CANVAS_OK")
    #endif
}
