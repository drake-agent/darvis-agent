import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func canvasDiagramCheck() async throws {
    #if os(macOS)
    setbuf(stdout, nil)
    let groups = ["data", "ui", "ops"].map { CanvasDiagram.Group(id: $0, label: $0.uppercased()) }
    let boxes: [CanvasDiagram.Box] = [
        .init(id: "board-api", label: "Dasks 보드 API", group: "data", kind: "api"),
        .init(id: "cards", label: "카드 읽기", group: "data"),
        .init(id: "counts", label: "진행 카드 수", group: "data"),
        .init(id: "chart", label: "차트", group: "ui"),
        .init(id: "list", label: "카드 목록", group: "ui"),
        .init(id: "page", label: "대시보드 화면", group: "ui", kind: "page"),
        .init(id: "refresh", label: "1분마다 새로 고침", group: "ops"),
        .init(id: "deploy", label: "배포", group: "ops")
    ]
    let edges: [CanvasDiagram.Edge] = [
        .init(from: "board-api", to: "cards", label: "JSON"), .init(from: "cards", to: "counts"), .init(from: "counts", to: "chart"),
        .init(from: "cards", to: "list"), .init(from: "chart", to: "page"), .init(from: "list", to: "page"),
        .init(from: "refresh", to: "board-api", label: "1분")
    ]
    let plan = CanvasDiagram(groups: groups, boxes: boxes, edges: edges)
    func tool(_ arguments: [String: Any]) throws -> ConversationToolCall { try ConversationTools.parse("canvas_diagram", arguments: arguments) }
    func wire(_ diagram: CanvasDiagram) -> [String: Any] {
        ["action": "draw",
         "groups": diagram.groups.map { ["id": $0.id, "label": $0.label] },
         "boxes": diagram.boxes.map { ["id": $0.id, "label": $0.label, "group": $0.group ?? "", "kind": $0.kind ?? ""] },
         "edges": diagram.edges.map { ["from": $0.from, "to": $0.to, "label": $0.label ?? ""] },
         "remove_boxes": [String](), "remove_edges": [[String: String]]()]
    }

    let board = CanvasDiagramBoard.shared
    board.end()
    defer { board.end() }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-canvas-draw-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try TaskStore(directory: folder)
    board.bind(store)
    board.setBots(BotCatalog())
    let tools = ConversationTools(diagrams: board)
    let outside = try await tools.performConfirmed(try tool(wire(plan)), confirm: nil)
    try require(outside.hasPrefix(CanvasDiagramBoard.notDrawn) && board.diagram == nil, "no calling turn: refused, nothing stored (\(outside))")
    let ghost = try await ConversationTurn.$id.withValue(UUID()) { try await tools.performConfirmed(try tool(wire(plan)), confirm: nil) }
    try require(ghost.hasPrefix(CanvasDiagramBoard.notDrawn), "a turn the store does not have: refused (\(ghost))")
    try require(tools.mcpDefinitions.contains { $0["name"] as? String == "canvas_diagram" }, "offered with a diagram board")
    try require(!ConversationTools().mcpDefinitions.contains { $0["name"] as? String == "canvas_diagram" }, "not offered without one")

    let call = board.begin()
    let request = TaskRequest(kind: .conversation, prompt: "Dasks 카드 현황 대시보드 만들어줘", target: "Darvis")
    board.noteSent(request.requestID)
    let asked = try await store.submit(request)
    func darvis(_ arguments: [String: Any]) async throws -> String {
        try await ConversationTurn.$id.withValue(asked.id) { try await tools.performConfirmed(try tool(arguments), confirm: nil) }
    }
    let drew = try await darvis(wire(plan))
    try require(drew == CanvasDiagramBoard.drawn && drawnShape(board.diagram) == plan, "a valid diagram is stored (\(drew))")
    try require(board.diagram?.boxes.allSatisfy { $0.author == .darvis } == true, "Darvis's turn signs its boxes as Darvis")
    try require(drawnShape(await store.get(asked.id)?.canvasDiagram) == plan && board.root == asked.id, "saved on the call's conversation")
    let first = CallCanvasDiagramLayout.layout(plan), second = CallCanvasDiagramLayout.layout(plan)
    try require(first == second && first.boxes.count == 8 && first.groups.count == 3, "same diagram twice -> same positions")
    try require(first.boxes["board-api"]!.minX < first.boxes["cards"]!.minX && first.boxes["cards"]!.minX < first.boxes["counts"]!.minX
                && first.boxes["counts"]!.minX < first.boxes["chart"]!.minX && first.boxes["chart"]!.minX < first.boxes["page"]!.minX,
                "left to right by the longest path from the sources")
    try require(first.boxes["refresh"]!.minX < first.boxes["board-api"]!.minX, "a source box stands left of what it feeds")
    let rects = Array(first.boxes.values)
    try require(rects.indices.allSatisfy { a in rects.indices.allSatisfy { b in a == b || !rects[a].intersects(rects[b]) } }, "no two boxes overlap")
    for box in boxes { try require(first.groups[box.group!]!.contains(first.boxes[box.id]!), "\(box.id) sits inside its group") }

    func refused(_ diagram: CanvasDiagram, _ label: String) async throws {
        let text = try await darvis(wire(diagram))
        try require(text.hasPrefix(CanvasDiagramBoard.notDrawn) && drawnShape(board.diagram) == plan, "\(label): refused, nothing stored (\(text))")
    }
    var many = plan; many.boxes = (0..<25).map { .init(id: "b\($0)", label: "상자 \($0)") }; many.edges = []
    try await refused(many, "25 boxes")
    var unknown = plan; unknown.edges.append(.init(from: "page", to: "nowhere"))
    try await refused(unknown, "an edge to an unknown box")
    var badID = plan; badID.boxes[0].id = "Board API"; badID.edges.removeAll { $0.from == "board-api" || $0.to == "board-api" }
    try await refused(badID, "a bad id")
    var long = plan; long.boxes[1].label = String(repeating: "가", count: 41)
    try await refused(long, "a 41-character label")
    var fits = plan; fits.boxes[1].label = String(repeating: "가", count: 40)
    try require(fits.refusal == nil, "a 40-character label fits")

    let added = try await darvis(["action": "update", "groups": [[String: String]](),
        "boxes": [["id": "alert", "label": "알림", "group": "ui", "kind": ""]], "edges": [["from": "counts", "to": "alert", "label": ""]],
        "remove_boxes": [String](), "remove_edges": [[String: String]]()])
    try require(added == CanvasDiagramBoard.drawn && board.diagram?.boxes.count == 9 && board.diagram?.edges.count == 8, "update adds a box and an edge")
    _ = try await darvis(["action": "update", "remove_boxes": ["list"]])
    try require(board.diagram?.box("list") == nil && board.diagram?.edges.contains { $0.from == "list" || $0.to == "list" } == false,
                "removing a box removes its edges")
    let before = board.diagram
    let mixed = try await darvis(["action": "update", "boxes": [["id": "ok-box", "label": "괜찮음", "group": "", "kind": ""]],
                                  "edges": [["from": "ok-box", "to": "list", "label": ""]]])
    try require(mixed.hasPrefix(CanvasDiagramBoard.notDrawn) && board.diagram == before, "a partly bad update is refused whole")

    try await canvasDispatchCases(board: board, call: call)

    board.end()
    try require(board.diagram == nil && board.call == nil, "the call's copy is gone when the call ends")
    try require(await store.get(asked.id)?.canvasDiagram?.box("counts") != nil, "the saved diagram stays after the call")

    try canvasBoxStateCases()
    try await canvasAgentDrawCases()
    try await canvasCallChatCases()
    print("CANVAS_DIAGRAM_OK")
    #endif
}

#if os(macOS)
func drawnShape(_ diagram: CanvasDiagram?) -> CanvasDiagram? {
    diagram.map { diagram in
        CanvasDiagram(groups: diagram.groups.map { .init(id: $0.id, label: $0.label) },
                      boxes: diagram.boxes.map { .init(id: $0.id, label: $0.label, group: $0.group, kind: $0.kind, style: $0.style, frame: $0.frame) },
                      edges: diagram.edges.map { .init(from: $0.from, to: $0.to, label: $0.label) })
    }
}

@MainActor
private func canvasDispatchCases(board: CanvasDiagramBoard, call: UUID) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-canvas-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let project = root.appendingPathComponent("project"), logs = root.appendingPathComponent("logs")
    for folder in [project, logs] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    let claude = root.appendingPathComponent("fake-claude.py")
    try Data(SelfTest.dispatchClaudeFixture.utf8).write(to: claude)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claude.path)
    let store = try TaskStore(directory: root.appendingPathComponent("store"))
    let host = HostClient(store: store, codexExecutable: claude, allowedProjects: [project], claudeExecutable: claude, approvalDirectory: root)
    let dispatcher = CodingDispatcher(available: true)
    dispatcher.bind(host)
    let tools = ConversationTools(memory: ConversationMemory(directory: root.appendingPathComponent("memory")), dispatcher: dispatcher, diagrams: board)
    func dispatch(_ box: String?, brief: String = "진행 카드 수 위젯 만들기") throws -> ConversationToolCall {
        var arguments: [String: Any] = ["agent": "claude", "mode": "build", "folder": project.path, "brief": brief]
        if let box { arguments["box"] = box }
        return try tools.pinned(try ConversationTools.parse("dispatch_coding", arguments: arguments))
    }
    try await ConversationTurn.$id.withValue(UUID()) {
        let linked = try dispatch("counts")
        guard let card = await tools.approval(for: linked) else { throw CheckError.failed("a card is asked for a known box") }
        try require(card.canvasBox?.id == "counts" && card.canvasBox?.label == "진행 카드 수", "the card shows the box it approves")
        try require(card.command == "Claude Code · 만들기\n\n진행 카드 수 위젯 만들기", "the box label is not added to the command text the phone gets")
        let phone = PhoneTaskFilter.record({ var r = TaskRecord(kind: .conversation, title: "t", prompt: "p", target: "Darvis"); r.pendingApproval = card; return r }())
        try require(phone.pendingApproval?.canvasBox?.id == "counts" && phone.pendingApproval?.canvasBox?.label == nil
                    && phone.pendingApproval?.canvasBox?.call == nil, "the phone sees only the box id")
        let text = try await tools.performApproved(linked, pin: nil, approved: card)
        let records = await store.all().filter { $0.dispatchedBy != nil }
        try require(records.count == 1 && records.first?.canvasBox == "counts" && ConversationTools.ran(text), "the job carries canvasBox (\(text))")
        try require(PhoneTaskFilter.record(records[0]).canvasBox == "counts", "canvasBox goes to the phone as the id")

        let unknown = try dispatch("nope")
        try require(await tools.approval(for: unknown) == nil, "an unknown box gets no card")
        let said = try await tools.performApproved(unknown, pin: nil)
        try require(said.hasPrefix(ConversationTools.notStarted), "an unknown box is refused (\(said))")

        let waiting = try dispatch("chart", brief: "차트 만들기")
        guard let chartCard = await tools.approval(for: waiting) else { throw CheckError.failed("a card for the chart box") }
        try board.update(CanvasDiagramUpdate(boxes: [.init(id: "chart", label: "막대 차트", group: "ui")]))
        let changed = try await tools.performApproved(waiting, pin: nil, approved: chartCard)
        let storedNow = await store.all().filter { $0.dispatchedBy != nil }.count
        try require(changed.hasPrefix(ConversationTools.notStarted) && storedNow == 1,
                    "a box changed after the card: refused, nothing stored (\(changed))")
        var pinned = CodingDispatch(agent: .claude, mode: .build, folder: project.resolvingSymlinksInPath().path, brief: "차트")
        pinned.box = CanvasBoxPin(id: "chart", label: "차트", call: call)
        do { _ = try await host.submitDispatch(pinned, requestID: UUID(), turn: UUID()); throw CheckError.failed("the host stored a changed box") }
        catch let error as DarvisError { try require(error.localizedDescription.contains("상자"), "the host refuses a changed box (\(error.localizedDescription))") }

        let fresh = try dispatch("counts", brief: "두 번째")
        guard let freshCard = await tools.approval(for: fresh) else { throw CheckError.failed("a card for counts") }
        board.end(); _ = board.begin(); try board.draw(CanvasDiagram(boxes: [.init(id: "counts", label: "진행 카드 수")]))
        let late = try await tools.performApproved(fresh, pin: nil, approved: freshCard)
        try require(late.hasPrefix(ConversationTools.notStarted), "a card from the last call starts nothing in the next (\(late))")
        board.end(); _ = board.begin()
        try require(await tools.approval(for: try dispatch("counts")) == nil, "no diagram -> refused")
        try require(await tools.approval(for: try dispatch(nil, brief: "상자 없이")) != nil, "no box: the old dispatch")
    }
    for record in await store.all() where record.dispatchedBy != nil { _ = try await SelfTest.waitStore(store, record.id) { $0.status.isTerminal } }
    var current = TaskRecord(kind: .claude, title: "t", prompt: "p", target: "Claude Code")
    current.canvasBox = "counts"
    var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as! [String: Any]
    try require(saved.removeValue(forKey: "canvasBox") != nil, "canvasBox is a stored key")
    let old = try JSONSerialization.data(withJSONObject: saved)
    let decoded = try JSONDecoder().decode(TaskRecord.self, from: old)
    try require(decoded.canvasBox == nil, "an old record decodes with no canvasBox")
    var forged = TaskRequest(kind: .claude, prompt: "x", target: "Claude Code", projectPath: project.path)
    forged.canvasBox = "counts"
    do { _ = try await host.submit(forged); throw CheckError.failed("a forged canvasBox was stored") } catch is DarvisError {}
}

private func canvasBoxStateCases() throws {
    let since = Date(timeIntervalSince1970: 1_800_000_000)
    func job(_ kind: TaskKind, _ status: TaskStatus, at seconds: Double, outcome: AgentOutcome? = nil, box: String = "counts") -> TaskRecord {
        var record = TaskRecord(kind: kind, title: "진행 카드 수", prompt: "p", target: kind == .claude ? "Claude Code" : "Codex", status: status,
                                createdAt: since.addingTimeInterval(seconds), updatedAt: since.addingTimeInterval(seconds + 1))
        record.canvasBox = box; record.agentOutcome = outcome
        return record
    }
    let working = CallCanvasBoxState.of(box: "counts", in: [job(.claude, .running, at: 5)], since: since)
    try require(working.tone == .working(.claude) && working.tag?.hasPrefix("Claude Code · ") == true, "working: agent tint and tag (\(working))")
    try require(CallCanvasBoxState.of(box: "counts", in: [job(.claude, .completed, at: 5, outcome: .succeeded)], since: since).tone == .succeeded, "succeeded")
    try require(CallCanvasBoxState.of(box: "counts", in: [job(.claude, .failed, at: 5)], since: since).tone == .failed, "host failure -> error")
    try require(CallCanvasBoxState.of(box: "counts", in: [job(.claude, .completed, at: 5, outcome: .failed)], since: since).tone == .failed, "agent failure -> error")
    let two = CallCanvasBoxState.of(box: "counts", in: [job(.codex, .running, at: 9), job(.claude, .completed, at: 5, outcome: .succeeded)], since: since)
    try require(two.tone == .working(.codex) && two.tag?.hasPrefix("Codex · ") == true, "two jobs on one box -> the newest (\(two))")
    try require(CallCanvasBoxState.of(box: "counts", in: [job(.claude, .running, at: -5)], since: since).tone == .idle, "a job from before the call is not shown")
    try require(CallCanvasBoxState.of(box: "chart", in: [job(.claude, .running, at: 5)], since: since).tone == .idle, "a box with no job is idle")
    var acp = job(.acp, .running, at: 5); acp.target = "OpenCode"
    try require(CallCanvasBoxState.of(box: "counts", in: [acp], since: since).tag?.hasPrefix("OpenCode · ") == true, "an ACP job's tag names the worker")
}

@MainActor
private func canvasAgentDrawCases() async throws {
    let board = CanvasDiagramBoard()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-canvas-agents-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try TaskStore(directory: folder)
    board.bind(store)
    var catalog = BotCatalog()
    let architect = BotProfile(name: "설계자"), designer = BotProfile(name: "디자이너"), reviewer = BotProfile(name: "리뷰어")
    catalog.profiles += [architect, designer, reviewer]
    board.setBots(catalog)
    let namespace = UUID()
    let architectRef = BotReference(namespace: namespace, botID: architect.id), designerRef = BotReference(namespace: namespace, botID: designer.id)
    let tools = ConversationTools(diagrams: board)
    func turn(_ prompt: String, bot: BotReference? = nil, parent: UUID? = nil, sent: Bool = false) async throws -> TaskRecord {
        var request = TaskRequest(kind: .conversation, prompt: prompt, target: "Darvis", parentTaskID: parent)
        request.botReference = bot
        if sent { board.noteSent(request.requestID) }
        return try await store.submit(request)
    }
    func draw(_ turn: TaskRecord, _ arguments: [String: Any]) async throws -> String {
        try await ConversationTurn.$id.withValue(turn.id) {
            try await tools.performConfirmed(try ConversationTools.parse("canvas_diagram", arguments: arguments), confirm: nil)
        }
    }
    func box(_ id: String, _ label: String, style: String = "box", frame: String = "", group: String = "") -> [String: String] {
        ["id": id, "label": label, "group": group, "kind": "", "style": style, "frame": frame]
    }
    func update(boxes: [[String: String]] = [], edges: [[String: String]] = [], groups: [[String: String]] = [],
                removeBoxes: [String] = [], removeEdges: [[String: String]] = []) -> [String: Any] {
        ["action": "update", "groups": groups, "boxes": boxes, "edges": edges, "remove_boxes": removeBoxes, "remove_edges": removeEdges]
    }
    func whole(boxes: [[String: String]], edges: [[String: String]] = [], groups: [[String: String]] = []) -> [String: Any] {
        ["action": "draw", "groups": groups, "boxes": boxes, "edges": edges, "remove_boxes": [String](), "remove_edges": [[String: String]]()]
    }
    func status(_ record: TaskRecord, _ status: TaskStatus) -> TaskRecord { var copy = record; copy.status = status; return copy }
    func refused(_ text: String, _ label: String, keeps before: CanvasDiagram?, on root: UUID) async throws {
        let now = await store.get(root)?.canvasDiagram
        try require(text.hasPrefix(CanvasDiagramBoard.notDrawn) && now == before, "\(label): refused, nothing changed (\(text))")
    }

    let call = board.begin()
    let darvisTurn = try await turn("로그인 화면 새로 만들자", sent: true)
    let architectTurn = try await turn("설계자에게 구조 그려 달라고 해", bot: architectRef, sent: true)
    let designerTurn = try await turn("디자이너에게 시안 두 개", bot: designerRef, sent: true)
    let root = darvisTurn.id
    _ = board.adopt(root: root, saved: nil, call: call)
    do { _ = try ConversationTools.parse("canvas_diagram", arguments: whole(boxes: [box("api", "API").merging(["author": "디자이너"]) { $1 }]))
        throw CheckError.failed("an author key from the model was accepted") } catch DarvisError.unsupported {}
    let forged = CanvasDiagram(boxes: [.init(id: "api", label: "API", author: CanvasAuthor(bot: designerRef, name: "디자이너"))])
    let resigned = try CanvasDiagram(boxes: []).applying(.draw(forged), by: board.author(of: architectTurn)!, turn: architectTurn.id)
    try require(resigned.box("api")?.author == CanvasAuthor(bot: architectRef, name: "설계자"), "the host signs from the calling turn, not the input")

    let architecture = try await draw(architectTurn, whole(boxes: [box("app", "앱"), box("api", "로그인 API"), box("db", "사용자 DB")],
                                                            edges: [["from": "app", "to": "api", "label": "HTTPS"], ["from": "api", "to": "db", "label": ""]],
                                                            groups: [["id": "server", "label": "서버"]]))
    try require(architecture == CanvasDiagramBoard.drawn, "the 설계자 draws (\(architecture))")
    var saved = await store.get(root)?.canvasDiagram
    try require(saved?.box("api")?.author == CanvasAuthor(bot: architectRef, name: "설계자") && saved?.edges.allSatisfy { $0.author?.bot == architectRef } == true
                && saved?.groups.first?.author?.bot == architectRef, "the 설계자's boxes, lines and group carry its name")
    try require(board.diagram == saved && board.root == root, "the call's copy follows the saved diagram on the call's root")

    let job = try await store.submit(TaskRequest(kind: .claude, prompt: "로그인 화면 만들기", target: "Claude Code", projectPath: folder.path))
    let note = "B는 버튼이 커서 누르기 쉬워요"
    let mockups = try await draw(designerTurn, update(boxes: [box("mock-a", "시안 A", style: "frame", frame: "agent-\(job.id)"),
                                                            box("mock-b", "시안 B", style: "frame", frame: "agent-\(job.id)"), box("why", note, style: "note")],
                                                     edges: [["from": "mock-a", "to": "app", "label": ""]]))
    try require(mockups == CanvasDiagramBoard.drawn, "the 디자이너 adds frames and a note (\(mockups))")
    saved = await store.get(root)?.canvasDiagram
    try require(saved?.box("mock-a")?.style == .frame && saved?.box("mock-a")?.frame == "agent-\(job.id)", "a frame pointing at an agent node is stored")
    try require(saved?.box("why")?.label == note && saved?.box("api")?.author?.bot == architectRef, "the note is kept beside the 설계자's boxes")
    let gone = try await draw(designerTurn, update(boxes: [box("mock-c", "시안 C", style: "frame", frame: "agent-\(UUID())")]))
    try await refused(gone, "a frame at a node that is not there", keeps: saved, on: root)

    let before = saved
    try await refused(try await draw(designerTurn, update(boxes: [box("api", "내 API")])), "B changes A's box", keeps: before, on: root)
    try await refused(try await draw(designerTurn, update(removeBoxes: ["db"])), "B removes A's box", keeps: before, on: root)
    try await refused(try await draw(designerTurn, update(edges: [["from": "app", "to": "api", "label": "바꿈"]])), "B relabels A's line", keeps: before, on: root)
    try await refused(try await draw(designerTurn, update(removeEdges: [["from": "api", "to": "db"]])), "B removes A's line", keeps: before, on: root)
    try await refused(try await draw(designerTurn, update(groups: [["id": "server", "label": "내 묶음"]])), "B renames A's group", keeps: before, on: root)
    try await refused(try await draw(darvisTurn, update(boxes: [box("app", "앱 화면")])), "Darvis changes a bot's box", keeps: before, on: root)
    try await refused(try await draw(designerTurn, update(boxes: [box("mock-d", "시안 D", style: "note"), box("db", "내 DB")])), "a mixed change", keeps: before, on: root)
    try await refused(try await draw(designerTurn, whole(boxes: [box("why", note, style: "note"), box("api", "API 사본")])), "a draw that reuses A's id", keeps: before, on: root)
    try await refused(try await draw(architectTurn, update(removeBoxes: ["app"])), "A's removal would drop B's line", keeps: before, on: root)

    let redraw = try await draw(architectTurn, whole(boxes: [box("app", "앱"), box("api", "인증 API"), box("cache", "세션 캐시")],
                                                      edges: [["from": "app", "to": "api", "label": ""], ["from": "api", "to": "cache", "label": ""]]))
    saved = await store.get(root)?.canvasDiagram
    try require(redraw == CanvasDiagramBoard.drawn && saved?.box("db") == nil && saved?.box("cache") != nil && saved?.groups.isEmpty == true
                && saved?.box("mock-a") != nil && saved?.box("why") != nil && saved?.edges.contains { $0.from == "mock-a" } == true,
                "a whole draw keeps the other bot's items (\(redraw))")
    let renamed = try await draw(architectTurn, update(boxes: [box("cache", "Redis 캐시")]))
    let cache = await store.get(root)?.canvasDiagram?.box("cache")?.label
    try require(renamed == CanvasDiagramBoard.drawn && cache == "Redis 캐시", "the bot's own update succeeds (\(renamed))")
    let removed = try await draw(architectTurn, update(removeBoxes: ["cache"]))
    let left = await store.get(root)?.canvasDiagram?.box("cache")
    try require(removed == CanvasDiagramBoard.drawn && left == nil, "the bot's own removal succeeds (\(removed))")

    let long = String(repeating: "가", count: CanvasDiagram.noteLimit)
    let kept = try await draw(designerTurn, update(boxes: [box("long", long, style: "note")]))
    let keptLabel = await store.get(root)?.canvasDiagram?.box("long")?.label
    try require(kept == CanvasDiagramBoard.drawn && keptLabel == long, "a 200-character note is kept (\(kept))")
    saved = await store.get(root)?.canvasDiagram
    try await refused(try await draw(designerTurn, update(boxes: [box("longer", long + "가", style: "note")])), "a 201-character note", keeps: saved, on: root)
    let secret = "gh" + "p_" + String(repeating: "a1B2c3D4e5", count: 4)
    try require(try await draw(designerTurn, update(boxes: [box("key", "키는 \(secret) 예요", style: "note")])) == CanvasDiagramBoard.drawn, "a note with a key draws")
    let stored = await store.get(root)?.canvasDiagram?.box("key")?.label ?? ""
    try require(!stored.contains(secret) && stored.hasPrefix("키는"), "a secret-looking label is scrubbed before it is stored (\(stored))")

    let callBefore = await store.get(root)?.canvasDiagram
    let sideChat = try await turn("다른 얘기: 가계부 구조")
    let side = try await draw(sideChat, whole(boxes: [box("chat-db", "가계부 DB")]))
    let callAfter = await store.get(root)?.canvasDiagram, sideSaved = await store.get(sideChat.id)?.canvasDiagram
    try require(side == CanvasDiagramBoard.drawn && callAfter == callBefore && sideSaved?.box("chat-db") != nil && board.diagram == callBefore,
                "a separate chat's draw during a call saves on its own conversation (\(side))")
    let reviewerTurn = try await turn("리뷰어에게 연결 봐 달라고 해", bot: BotReference(namespace: namespace, botID: reviewer.id), sent: true)
    let joined = try await draw(reviewerTurn, update(edges: [["from": "why", "to": "api", "label": "검토"]]))
    let joinedTags = (await store.get(root)?.canvasDiagram)?.liveTags([status(reviewerTurn, .running)]) ?? [:]
    try require(joined == CanvasDiagramBoard.drawn && joinedTags["api"]?.name == "리뷰어", "a bot that only drew a line has its tag (\(joinedTags))")

    let legacyTurn = try await turn("예전 구조도")
    _ = try await store.changeCanvasDiagram(root: legacyTurn.id) { _ in CanvasDiagram(boxes: [.init(id: "old", label: "예전 상자")]) }
    let legacyBot = try await turn("설계자 이어서", bot: architectRef)
    board.end()
    _ = try await store.changeCanvasDiagram(root: legacyBot.id) { _ in CanvasDiagram(boxes: [.init(id: "old", label: "예전 상자")]) }
    let legacy = await store.get(legacyBot.id)?.canvasDiagram
    try await refused(try await draw(legacyBot, update(boxes: [box("old", "바꿈")])), "a bot changes an unsigned box", keeps: legacy, on: legacyBot.id)
    let relabelled = try await draw(legacyTurn, update(boxes: [box("old", "새 상자")]))
    let oldLabel = await store.get(legacyTurn.id)?.canvasDiagram?.box("old")?.label
    try require(relabelled == CanvasDiagramBoard.drawn && oldLabel == "새 상자", "Darvis changes an unsigned box (\(relabelled))")

    let stranger = try await turn("모르는 봇", bot: BotReference(namespace: namespace, botID: UUID()))
    let strangerSaid = try await draw(stranger, whole(boxes: [box("x", "x")]))
    let strangerDiagram = await store.get(stranger.id)?.canvasDiagram
    try require(strangerSaid.hasPrefix(CanvasDiagramBoard.notDrawn) && strangerDiagram == nil, "an unknown bot: refused (\(strangerSaid))")

    let chat = try await turn("가계부 앱 구조 그려줘")
    try require(try await draw(chat, whole(boxes: [box("ledger", "가계부"), box("chart", "월별 차트")], edges: [["from": "ledger", "to": "chart", "label": ""]]))
                == CanvasDiagramBoard.drawn, "a chat turn draws outside a call")
    let followUp = try await turn("알림도 넣어", parent: chat.id)
    try require(try await draw(followUp, update(boxes: [box("alert", "알림")])) == CanvasDiagramBoard.drawn, "a follow-up draws on the same conversation")

    let solo = try await turn("디자이너에게 상자 하나", bot: designerRef)
    _ = try await draw(solo, whole(boxes: [box("api", "API")]))
    let cleared = try await draw(solo, update(removeBoxes: ["api"]))
    let soloSaved = await store.get(solo.id)?.canvasDiagram
    try require(cleared == CanvasDiagramBoard.drawn && soloSaved?.isEmpty == true, "a bot removes its last box (\(cleared))")

    let reopened = try TaskStore(directory: folder)
    let afterCall = await reopened.get(root)?.canvasDiagram
    try require(afterCall?.box("app")?.author?.bot == architectRef && afterCall?.box("mock-b")?.author?.bot == designerRef,
                "two bots' items on the call diagram survive a store reopen")
    let onFollowUp = await reopened.get(followUp.id)?.canvasDiagram, onChat = await reopened.get(chat.id)?.canvasDiagram
    try require(onFollowUp == nil && onChat?.box("alert") != nil, "the chat drawing is saved on its conversation's first turn")
    let tasks = await reopened.all()
    let cards = CallCanvasCard.cards(in: tasks.filter { $0.id == chat.id || $0.id == followUp.id }, since: .distantPast)
    let shown = WorkCanvasSpan.diagram(tasks, cards: cards)
    try require(shown?.box("ledger") != nil && shown?.box("alert") != nil, "the chat canvas built from the reopened store shows the conversation's diagram")
    let next = board.begin()
    let continued = try await turn("통화로 이어서", parent: followUp.id, sent: true)
    if let root = board.callRoot(in: await store.all(), since: continued.createdAt) {
        board.adopt(root: root.id, saved: root.canvasDiagram, call: next)
    }
    try require(board.root == chat.id && board.diagram?.box("alert") != nil, "a later call on that conversation shows its diagram")
    board.end()
    try require(PhoneTaskFilter.record(await reopened.get(chat.id)!).canvasDiagram == nil, "the phone copy has no diagram")

    let final = await reopened.get(root)!.canvasDiagram!
    let running = final.liveTags([status(architectTurn, .running), status(designerTurn, .running)])
    try require(Set(running.values.map(\.name)) == ["설계자", "디자이너"] && running.count == 2, "two bots drawing at once: two tags (\(running))")
    try require(running.first { $0.value.name == "디자이너" }.map { final.box($0.key)?.author?.bot == designerRef } == true, "a tag sits on its author's box")
    for ended in [TaskStatus.completed, .failed, .cancelled] {
        let tags = final.liveTags([status(architectTurn, ended), status(designerTurn, .running)])
        try require(tags.values.map(\.name) == ["디자이너"], "\(ended): the 설계자's tag is gone (\(tags))")
    }
    var without = catalog; without.profiles.removeAll { $0.id == designer.id }
    try require(running.values.first { $0.bot == designerRef }?.displayName(in: without) == CanvasAuthor.deletedBot, "a deleted bot shows as 봇")
    let marks = CallCanvasDiagramMarks.of(final, tasks: [status(architectTurn, .running), job], pages: [], bots: catalog)
    try require(marks.titles["agent-\(job.id)"] == job.title && marks.tags.values.contains("설계자"), "the canvas marks: frame titles and tags (\(marks))")
    try require(CallCanvasDiagramMarks.frameEdges(final).contains { $0.from == "box-mock-a" && $0.to == "agent-\(job.id)" }, "a frame has a line to its node")
    let pair = CallCanvasDiagramLayout.layout(CanvasDiagram(boxes: [.init(id: "a", label: "시안 A", style: .frame, frame: "agent-\(job.id)"),
                                                                    .init(id: "b", label: "시안 B", style: .frame, frame: "agent-\(job.id)"),
                                                                    .init(id: "n", label: note, style: .note)]))
    try require(pair.boxes["a"]!.maxX <= pair.boxes["b"]!.minX && pair.boxes["b"]!.maxX <= pair.boxes["n"]!.minX
                && pair.boxes["a"]!.minY == pair.boxes["b"]!.minY, "frames and a note with no line stand side by side")
    let layout = CallCanvasDiagramLayout.layout(final)
    let rects = Array(layout.boxes.values)
    try require(rects.indices.allSatisfy { a in rects.indices.allSatisfy { b in a == b || !rects[a].intersects(rects[b]) } }, "notes and frames do not overlap")
}

@MainActor
private func canvasCallChatCases() async throws {
    let board = CanvasDiagramBoard()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-canvas-chat-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try TaskStore(directory: folder)
    board.bind(store)
    var catalog = BotCatalog()
    let architect = BotProfile(name: "설계자")
    catalog.profiles.append(architect)
    board.setBots(catalog)
    let architectRef = BotReference(namespace: UUID(), botID: architect.id)
    let tools = ConversationTools(diagrams: board)
    func turn(_ prompt: String, parent: UUID? = nil, sent: Bool) async throws -> TaskRecord {
        var request = TaskRequest(kind: .conversation, prompt: prompt, target: "Darvis", parentTaskID: parent)
        request.botReference = architectRef
        if sent { board.noteSent(request.requestID) }
        return try await store.submit(request)
    }
    func draw(_ turn: TaskRecord, _ id: String, _ label: String) async throws -> String {
        try await ConversationTurn.$id.withValue(turn.id) {
            try await tools.performConfirmed(try ConversationTools.parse("canvas_diagram", arguments: [
                "action": "draw", "groups": [[String: String]](), "edges": [[String: String]](),
                "boxes": [["id": id, "label": label, "group": "", "kind": "", "style": "box", "frame": ""]],
                "remove_boxes": [String](), "remove_edges": [[String: String]]()]), confirm: nil)
        }
    }

    let call = board.begin()
    let first = try await turn("@설계자 가계부 DB 그려줘", sent: false)
    let firstSaid = try await draw(first, "chat-db", "가계부 DB")
    let firstSaved = await store.get(first.id)?.canvasDiagram
    try require(firstSaid == CanvasDiagramBoard.drawn && firstSaved?.box("chat-db") != nil, "the first chat draw saves on the chat (\(firstSaid))")
    try require(board.root == nil && board.diagram == nil, "the call gets no root and no copy from a chat's first turn")
    try require(board.callRoot(in: await store.all(), since: board.began!) == nil, "the call window does not pick the chat as its root")

    let inCall = try await turn("설계자에게 구조 그려 달라고 해", sent: true)
    try require(try await draw(inCall, "call-api", "통화 API") == CanvasDiagramBoard.drawn && board.root == inCall.id, "the call's 설계자 draws on the call")
    try require(board.callRoot(in: await store.all(), since: board.began!)?.id == inCall.id, "the call window picks the call's own turn")
    let callBefore = await store.get(inCall.id)?.canvasDiagram, copyBefore = board.diagram
    try require(callBefore?.box("call-api") != nil && copyBefore == callBefore, "the call diagram holds call-api")
    let chat = try await turn("@설계자 가계부 DB만 그려줘", sent: false)
    let chatSaid = try await draw(chat, "chat-db", "가계부 DB")
    let callAfter = await store.get(inCall.id)?.canvasDiagram, chatSaved = await store.get(chat.id)?.canvasDiagram
    try require(chatSaid == CanvasDiagramBoard.drawn, "the separate chat's draw succeeds (\(chatSaid))")
    try require(callAfter == callBefore && board.diagram == copyBefore && callAfter?.box("chat-db") == nil, "the call's saved diagram and copy are unchanged")
    try require(chatSaved?.box("chat-db") != nil && chatSaved?.box("call-api") == nil, "the chat's conversation holds chat-db only")
    let reopened = try TaskStore(directory: folder)
    let callReread = await reopened.get(inCall.id)?.canvasDiagram, chatReread = await reopened.get(chat.id)?.canvasDiagram
    try require(callReread?.box("call-api") != nil && callReread?.box("chat-db") == nil && chatReread?.box("chat-db") != nil, "both stay so after a reopen")

    let later = try await turn("설계자 이어서 캐시도", parent: inCall.id, sent: false)
    let laterSaid = try await ConversationTurn.$id.withValue(later.id) {
        try await tools.performConfirmed(try ConversationTools.parse("canvas_diagram", arguments: [
            "action": "update", "groups": [[String: String]](), "edges": [[String: String]](),
            "boxes": [["id": "cache", "label": "캐시", "group": "", "kind": "", "style": "box", "frame": ""]],
            "remove_boxes": [String](), "remove_edges": [[String: String]]()]), confirm: nil)
    }
    let joined = await store.get(inCall.id)?.canvasDiagram
    try require(laterSaid == CanvasDiagramBoard.drawn && joined?.box("cache") != nil && joined?.box("call-api") != nil && board.diagram == joined,
                "a later turn of the call's chain draws on the call diagram (\(laterSaid))")

    let late = try await turn("늦게 도착한 통화 요청", sent: true)
    board.end(); _ = board.begin()
    let lateSaid = try await draw(late, "late", "늦은 상자")
    let lateSaved = await store.get(late.id)?.canvasDiagram, callKept = await store.get(inCall.id)?.canvasDiagram
    try require(lateSaid.hasPrefix(CanvasDiagramBoard.notDrawn) && lateSaved == nil && callKept == joined && board.diagram == nil,
                "a turn an ended call sent draws nothing (\(lateSaid))")
    board.end()
    try require(board.sender(of: late.requestID) == call, "the ended call's requests are still known")
}
#endif
