import Foundation
import CoreGraphics
import DarvisCore
import DarvisUI

@MainActor
func canvasDetailCheck() async throws {
    #if os(macOS)
    let since = Date(timeIntervalSince1970: 1_791_440_000)
    func at(_ seconds: Double) -> Date { since.addingTimeInterval(seconds) }

    let said = ConversationMessage(role: .user, text: "로그인 버그 Codex한테 맡겨줘", createdAt: at(10))
    let answer = ConversationMessage(role: .assistant, text: "Codex에 맡겼어요.\n끝나면 알려 드릴게요.", createdAt: at(12))
    var asked = TaskRecord(kind: .conversation, title: "대화", prompt: said.text, target: "Darvis", status: .completed,
                           messages: [said, answer], createdAt: at(10), updatedAt: at(13))
    asked.result = "Codex에 맡겼어요."
    var codex = TaskRecord(kind: .codex, title: "로그인 버그 고치기", prompt: "로그인 버그 고쳐줘", target: "Codex", status: .running,
                           createdAt: at(12), updatedAt: at(40))
    codex.dispatchedBy = asked.id
    codex.steps = (1...11).map { index in
        AgentStep(kind: .read, tool: "read", detail: "File\(index).swift", startedAt: at(12 + Double(index)),
                  state: index == 4 ? .failed : index == 11 ? .running : .done)
    }
    let page = LivePage(title: "계획 메모", kind: .note, blocks: [LiveBlock(key: "n", content: .markdown("1. 로그인 테스트"))],
                        created: at(11), updated: at(11))
    let tasks = [asked, codex]
    let cards = CallCanvasCard.cards(in: tasks, since: since)
    let agents = CallCanvasAgent.agents(in: tasks, since: since)
    let edges = CanvasGraph.edges(cards: cards, agents: agents, pages: [page], tasks: tasks)
    func detail(_ target: CanvasDetailTarget, tasks: [TaskRecord] = tasks, pages: [LivePage] = [page]) -> CanvasDetail? {
        let cards = CallCanvasCard.cards(in: tasks, since: since)
        let agents = CallCanvasAgent.agents(in: tasks, since: since)
        return CanvasDetail.make(target, cards: cards, agents: agents, pages: pages, tasks: tasks,
                                 edges: CanvasGraph.edges(cards: cards, agents: agents, pages: pages, tasks: tasks), now: at(60))
    }

    try require(agents.first?.lines.count == CallCanvasAgent.shownLines, "the node still shows only its newest steps")
    guard let job = detail(.agent(codex.id)) else { throw CheckError.failed("canvas detail: the running Codex job has no detail") }
    guard case .steps(let steps, _) = job.content else { throw CheckError.failed("canvas detail: a job shows its steps") }
    try require(steps.count == 11, "every step the record holds (\(steps.count))")
    try require(steps.map(\.text).first == "\(AgentLiveLine.verb(.read)) · File1.swift" && steps.last?.text.hasSuffix("File11.swift") == true,
                "steps oldest first")
    try require(steps[3].state == .failed && steps[10].state == .running && steps[0].state == .done, "each step keeps its own state")
    try require(job.name == "Codex", "header name = the node's name")
    try require(job.subtitle == "로그인 버그 고치기 · 9/11", "subtitle: the task title and finished/known steps (\(job.subtitle ?? "nil"))")
    try require(job.rail.first == CanvasDetail.Row(key: "담당", value: "Codex"), "담당 = the agent name")
    try require(job.rail.contains(CanvasDetail.Row(key: "지금", value: steps[10].text)), "지금 = the running step")
    try require(!job.rail.contains { $0.key == "확인" }, "확인 is left out with no receipt")
    try require(job.rail.contains(CanvasDetail.Row(key: "걸린 시간", value: ElapsedClock.text(48))), "걸린 시간 runs to now while running")
    try require(job.actions == [.openAgent(codex.id)], "a running job: 열기 only")
    try require(job.actions.last?.title == "열기", "열기 is the primary, last")

    var talk = codex
    talk.status = .failed
    talk.agentConversation = true
    talk.workReceipt = WorkReceipt(count: 2, added: 6, removed: 2, paths: ["A.swift", "B.swift"])
    let failedTalk = detail(.agent(talk.id), tasks: [asked, talk])
    try require(failedTalk?.actions == [.retry(talk.id), .openAgent(talk.id)], "a failed agent conversation: 다시 하기, then 열기")
    try require(failedTalk?.actions.first?.title == "다시 하기", "다시 하기 wording")
    try require(failedTalk?.rail.contains { $0.key == "확인" && $0.value.contains("파일 2개") } == true, "확인 = the changed files when the record has them")
    var failedBuild = codex
    failedBuild.status = .failed
    try require(detail(.agent(failedBuild.id), tasks: [asked, failedBuild])?.actions == [.openAgent(failedBuild.id)],
                "a failed build that is no agent conversation: no 다시 하기")
    var acp = codex
    acp.kind = .acp
    acp.target = "Gemini"
    try require(detail(.agent(acp.id), tasks: [asked, acp])?.name == "Gemini", "an ACP job's header names its worker")

    guard let paged = detail(.page(page.id)) else { throw CheckError.failed("canvas detail: the page has no detail") }
    try require(paged.content == .page(page), "a page shows the page itself")
    try require(paged.actions == [.openPage(page.id)] && paged.actions.first?.title == "열기", "a page: 열기")
    try require(paged.subtitle == page.title && paged.rail.first?.key == "담당", "page subtitle and 담당")

    guard let turnCard = cards.first, let turn = detail(.turn(turnCard.id)) else { throw CheckError.failed("canvas detail: the turn has no detail") }
    guard case .turn(let words, let reply, let jobs) = turn.content else { throw CheckError.failed("canvas detail: a turn shows its words") }
    try require(words == said.text && reply == answer.text, "the turn's words and its full answer (\(reply ?? "nil"))")
    try require(jobs == [CanvasDetail.Job(text: "Codex · 로그인 버그 고치기", status: .running)], "one line per job the turn started")
    try require(edges.contains { $0.from == CanvasGraph.turnID(turnCard) && $0.kind == .spawn }, "the job matches the turn by its edge")
    try require(turn.actions == [.openConversation(asked.id)] && turn.actions.first?.title == "대화 열기", "a turn: 대화 열기")
    try require(turn.rail.first == CanvasDetail.Row(key: "담당", value: "나"), "a turn's 담당 is 나")
    var waiting = asked
    waiting.messages = [said]
    waiting.status = .running
    waiting.result = nil
    if case .turn(_, let none, _)? = detail(.turn(said.id), tasks: [waiting, codex])?.content {
        try require(none == nil, "no answer yet")
    } else { throw CheckError.failed("canvas detail: a waiting turn has no detail") }
    try require(CanvasDetail.waitingAnswer == StatusWord.awaitingAnswer, "the waiting word is 답 기다리는 중")

    let group = UUID()
    let compared = [TaskKind.claude, .codex].enumerated().map { slot, kind -> TaskRecord in
        var task = TaskRecord(kind: kind, title: "로그인 화면 비교", prompt: "비교해 줘", target: kind == .claude ? "Claude Code" : "Codex",
                              status: .running, createdAt: at(12 + Double(slot)), updatedAt: at(20))
        task.dispatchedBy = asked.id
        task.compare = CompareMark(group: group, slot: slot, size: 2, question: "비교해 줘")
        return task
    }
    let compareTasks = [asked] + compared
    let compareCards = CallCanvasCard.cards(in: compareTasks, since: since)
    let runs = CanvasCompare.groups(in: compareTasks, since: since)
    let plain = CanvasCompare.excluding(CallCanvasAgent.agents(in: compareTasks, since: since), runs)
    let compareTurn = CanvasDetail.make(.turn(said.id), cards: compareCards, agents: plain, pages: [], tasks: compareTasks,
                                        edges: CanvasGraph.edges(cards: compareCards, agents: plain, pages: [], tasks: compareTasks, compares: runs),
                                        compares: runs, now: at(60))
    if case .turn(_, _, let started)? = compareTurn?.content {
        try require(started.count == 2, "a compare run's jobs each get a line (\(started.count))")
    } else { throw CheckError.failed("canvas detail: the compare turn has no detail") }

    try require(CanvasClick.threshold == 3, "the threshold is the node drag's minimum distance")
    try require(CanvasClick.isClick(CGSize(width: 1, height: 2), passed: false), "a 2 pt wobble is a click")
    try require(!CanvasClick.isClick(CGSize(width: 3, height: 0), passed: false), "3 pt is a drag")
    try require(!CanvasClick.isClick(CGSize(width: 20, height: 20), passed: true), "a long move is a drag")
    try require(!CanvasClick.isClick(.zero, passed: true), "a drag that came back is still a drag")
    try require(CanvasClick.passes(CGSize(width: 0, height: 3)) && !CanvasClick.passes(CGSize(width: 2, height: 2)), "passes at 3 pt")

    let state = CallWindowState()
    state.canvas = true
    state.openDetail(.agent(codex.id))
    state.openDetail(.page(page.id))
    try require(state.canvasDetail == .page(page.id), "one window at a time: the newest press wins")
    state.followDetail(detail(.page(page.id)))
    try require(state.canvasDetail == .page(page.id), "a node still on the canvas keeps its window")
    state.followDetail(detail(.page(page.id), pages: []))
    try require(state.canvasDetail == nil, "the page left the page list: the window closes")
    state.openDetail(.agent(codex.id))
    state.followDetail(detail(.agent(codex.id), tasks: [asked]))
    try require(state.canvasDetail == nil, "the task was removed: the window closes")
    state.openDetail(.agent(codex.id))
    try require(state.closeDetail(), "esc with the window open closes it")
    try require(state.canvasDetail == nil && state.canvas, "only the window: the canvas stays")
    try require(!state.closeDetail(), "esc with no window goes on down the chain")
    try require(CanvasDetailTarget(nodeID: CanvasGraph.agentID(codex.id)) == .agent(codex.id)
                    && CanvasDetailTarget(nodeID: "page-\(page.id)") == .page(page.id)
                    && CanvasDetailTarget(nodeID: "app-\(codex.id)") == nil, "node ids map to targets; an app frame has none")
    print("DARVIS_CANVAS_DETAIL_OK")
    #endif
}
