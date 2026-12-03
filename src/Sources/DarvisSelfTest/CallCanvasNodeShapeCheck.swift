import Foundation
import DarvisCore
import DarvisUI

@MainActor
func canvasNodeShapeCheck() async throws {
    #if os(macOS)
    let since = Date(timeIntervalSince1970: 1_791_440_000)
    func at(_ seconds: Double) -> Date { since.addingTimeInterval(seconds) }
    func turn(_ prompt: String, result: String, seconds: Double) -> TaskRecord {
        TaskRecord(kind: .conversation, title: "대화", prompt: prompt, target: "Darvis", status: .completed, result: result,
                   createdAt: at(seconds), updatedAt: at(seconds + 1))
    }
    func job(_ kind: TaskKind, _ title: String, _ status: TaskStatus, seconds: Double, steps: [AgentStep]) -> TaskRecord {
        var task = TaskRecord(kind: kind, title: title, prompt: title, target: kind == .claude ? "Claude Code" : "Codex", status: status,
                              createdAt: at(seconds), updatedAt: at(seconds + 16))
        task.steps = steps
        return task
    }

    let working = job(.claude, "README 오탈자", .running, seconds: 14, steps: [
        AgentStep(kind: .read, tool: "Read", detail: "README.md", state: .done),
        AgentStep(kind: .search, tool: "Grep", detail: "teh ", state: .done),
        AgentStep(kind: .run, tool: "Bash", detail: "swift build", state: .running)])
    let node = CallCanvasAgent.agents(in: [working], since: since)[0]
    try require(CallCanvasNodeCount.agent(node)?.text == "2/3", "steps [done, done, running] count 2/3 (\(String(describing: CallCanvasNodeCount.agent(node))))")
    try require(node.runningStep?.contains("swift build") == true, "a running job shows its running step")
    var finished = working
    finished.status = .completed
    finished.steps = working.steps?.map { var step = $0; step.state = .done; return step }
    let done = CallCanvasAgent.agents(in: [finished], since: since)[0]
    try require(done.runningStep == nil && CallCanvasNodeCount.agent(done)?.text == "3/3", "a finished job has no step line")
    var failed = finished
    failed.status = .failed
    failed.steps?[2].state = .failed
    let broke = CallCanvasAgent.agents(in: [failed], since: since)[0]
    try require(broke.runningStep == nil && CallCanvasNodeCount.agent(broke)?.text == "2/3", "a failed step counts as known, not done")
    let fresh = CallCanvasAgent.agents(in: [job(.codex, "계획", .running, seconds: 20, steps: [])], since: since)[0]
    try require(CallCanvasNodeCount.agent(fresh) == nil, "no step yet: no count")

    let listed = LivePage(title: "할 일", kind: .note, blocks: [LiveBlock(key: "c", content: .checklist([
        LiveCheckItem(text: "로그인 테스트", checked: true), LiveCheckItem(text: "오류 문구", checked: false)]))], created: at(5), updated: at(5))
    try require(CallCanvasNodeCount.page(listed) == CallCanvasNodeCount(text: "2 항목", fill: 0.5), "a page with a 2-item list counts 2 항목")
    let memo = LivePage(title: "계획 메모", kind: .note, blocks: [LiveBlock(key: "n", content: .markdown("1. 로그인 테스트\n2. 오류 문구 정리"))],
                        created: at(5), updated: at(5))
    try require(CallCanvasNodeCount.page(memo)?.text == "2 항목", "a Markdown numbered list counts its items")
    let prose = LivePage(title: "메모", kind: .note, blocks: [LiveBlock(key: "n", content: .markdown("오늘은 쉬어요."))], created: at(5), updated: at(5))
    try require(CallCanvasNodeCount.page(prose) == nil, "a page with no list has no count")
    try require(CallCanvasNodeCount.turn([.completed, .running, .failed])?.text == "1/3", "a turn with 3 jobs, 1 done, counts 1/3")
    try require(CallCanvasNodeCount.turn([]) == nil, "a turn that started nothing has no count")

    let idle = CallCanvasNodeShapeMetrics.agentHeight(done), busy = CallCanvasNodeShapeMetrics.agentHeight(node)
    try require(idle >= 72 && idle <= 100 && busy > idle && busy <= 104, "agent node heights \(idle) / \(busy)")

    var asked = turn("로그인 버그 고치고 다음 할 일 계획도 짜줘", result: "Claude Code가 고치고, Codex가 계획을 짤게요.", seconds: 10)
    asked.updatedAt = at(13)
    var build = job(.claude, "로그인 버그", .completed, seconds: 12, steps: [
        AgentStep(kind: .read, tool: "Read", detail: "LoginView.swift", state: .done),
        AgentStep(kind: .edit, tool: "Edit", detail: "LoginView.swift", added: 6, removed: 2, state: .done),
        AgentStep(kind: .run, tool: "Bash", detail: "swift test", state: .done)])
    build.dispatchedBy = asked.id
    var plan = job(.codex, "다음 할 일 계획", .completed, seconds: 12.5, steps: [AgentStep(kind: .read, tool: "read", detail: "README.md", state: .done)])
    plan.dispatchedBy = asked.id
    var review = job(.codex, "교차 리뷰", .running, seconds: 31, steps: [
        AgentStep(kind: .run, tool: "shell", detail: "git diff main", state: .done),
        AgentStep(kind: .read, tool: "read", detail: "LoginView.swift", state: .running)])
    review.reviewOf = build.id
    let page = LivePage(title: "계획 메모", kind: .note, blocks: memo.blocks, created: at(12.8), updated: at(12.8))
    try checkLayout("canvas-edges", tasks: [asked, build, plan, review], pages: [page], since: since)
    let edgeAgents = CallCanvasAgent.agents(in: [asked, build, plan, review], since: since)
    try require(edgeAgents.count == 3 && edgeAgents.allSatisfy { CallCanvasNodeCount.agent($0) != nil },
                "canvas-edges: three job nodes, each with a count")
    try require(edgeAgents.filter { $0.runningStep != nil }.map(\.id) == [review.id], "canvas-edges: only the running Codex review shows its step")

    let asked2 = turn("README 오탈자 고치고 리뷰까지 맡겨줘", result: "Claude Code에 맡기고, 끝나면 Codex가 볼게요.", seconds: 10)
    let codex = job(.codex, "어제 PR 리뷰", .completed, seconds: 12, steps: [
        AgentStep(kind: .read, tool: "read", detail: "CallCanvasView.swift", state: .done),
        AgentStep(kind: .run, tool: "shell", detail: "git diff main", state: .done)])
    let table = LivePage(title: "SSD 비교표", kind: .note, blocks: [
        LiveBlock(key: "t", content: .table(header: ["제품", "가격"], rows: [["샌디스크 1TB", "10만 9천"], ["삼성 T7", "12만 4천"]]))],
                         created: at(20), updated: at(25))
    try checkLayout("canvas-agents", tasks: [asked2, working, codex], pages: [table], since: since)
    let comparing = turn("@디자이너 @설계자 @리뷰어 로그인 화면 비교해 줘", result: "세 봇에게 보냈어요.", seconds: 600)
    let group = UUID()
    let answers = (0..<3).map { slot -> TaskRecord in
        var task = job(slot == 1 ? .claude : .codex, "비교", slot == 0 ? .completed : .running, seconds: 602 + Double(slot), steps: [])
        task.dispatchedBy = comparing.id
        task.agentMode = .plan
        if slot == 0 { task.agentOutcome = .succeeded }
        task.compare = CompareMark(group: group, slot: slot, size: 3, question: "로그인 화면", bot: ["디자이너", "설계자", "리뷰어"][slot])
        return task
    }
    let compareAll = [comparing] + answers
    let runs = CanvasCompare.groups(in: compareAll, since: since)
    let compareCards = CallCanvasCard.cards(in: compareAll, since: since)
    let plain = CanvasCompare.excluding(CallCanvasAgent.agents(in: compareAll, since: since), runs)
    let compareEdges = CanvasGraph.edges(cards: compareCards, agents: plain, pages: [], tasks: compareAll, compares: runs)
    let counted = CanvasLayout.turnJobs(edges: compareEdges, jobs: plain, compares: runs)[CanvasGraph.turnID(compareCards[0])] ?? []
    try require(CallCanvasNodeCount.turn(counted)?.text == "1/3", "a compare request's turn counts its answers (\(counted))")
    print("DARVIS_CANVAS_NODE_SHAPE_OK")
    #endif
}

#if os(macOS)
@MainActor
private func checkLayout(_ scene: String, tasks: [TaskRecord], pages: [LivePage], since: Date) throws {
    let cards = CallCanvasCard.cards(in: tasks, since: since)
    let agents = CallCanvasAgent.agents(in: tasks, since: since)
    let edges = CanvasGraph.edges(cards: cards, agents: agents, pages: pages, tasks: tasks)
    var frames = CanvasLayout.frames(cards: cards, agents: agents, pages: pages, showsWork: true, edges: edges)
    if let index = cards.lastIndex(where: \.hasWork), let card = frames[CanvasGraph.turnID(cards[index])] {
        frames["work"] = CGRect(origin: CGPoint(x: card.minX, y: card.minY + CallCanvasNodeShapeMetrics.panelTop), size: CallCanvasNodeShapeMetrics.panelSize)
    }
    try require(frames.count == cards.count + agents.count + pages.count + (frames["work"] == nil ? 0 : 1), "\(scene): every node has a frame")
    let list = frames.sorted { $0.key < $1.key }
    for (i, a) in list.enumerated() {
        for b in list[(i + 1)...] where a.value.intersects(b.value) {
            throw PanelCheckFailure("\(scene): \(a.key) \(a.value) overlaps \(b.key) \(b.value)")
        }
    }
    let header = CallCanvasNodeShapeMetrics.headerBottom
    func onHeader(_ point: CGPoint, _ rect: CGRect) -> Bool {
        point.x >= rect.minX - 0.5 && point.x <= rect.maxX + 0.5 && point.y >= rect.minY - 0.5 && point.y <= rect.minY + header + 0.5
    }
    for edge in edges {
        guard let a = frames[edge.from], let b = frames[edge.to] else { throw PanelCheckFailure("\(scene): a line to a node with no frame") }
        let curve = CanvasGraph.curve(from: a, to: b, avoiding: Array(frames.values))
        try require(onHeader(curve.start, a) && onHeader(curve.end, b),
                    "\(scene): the \(edge.kind) line \(edge.from) → \(edge.to) meets both header rows (\(curve.start) → \(curve.end))")
    }
}
#endif
