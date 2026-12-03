import AppKit
import DarvisCore
import DarvisUI

@MainActor
enum CanvasBoardLiveCheck {
    static func run(snapshots: URL?) async -> [String] {
        var failures: [String] = []
        func check(_ ok: Bool, _ label: String) { if ok { print("PASS \(label)") } else { failures.append(label); print("FAIL \(label)") } }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-canvas-board-live-" + UUID().uuidString)
        let project = scratch.appendingPathComponent("halo", isDirectory: true)
        try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        if let snapshots { try? FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true) }

        let controller = CallWindowController.shared
        let savedStore = controller.boardStore, savedAllowed = controller.boardAllowedFolders
        defer { controller.boardStore = savedStore; controller.boardAllowedFolders = savedAllowed }
        let store = CanvasBoardStore(directory: scratch.appendingPathComponent("canvas-boards", isDirectory: true))
        let folder = CanvasBoard.folder(project.path)
        controller.boardStore = store
        controller.boardAllowedFolders = { [folder] }

        let model = DarvisViewModel()
        model.isDemo = true
        model.projectPath = project.path
        controller.model = model
        func snap(_ name: String) {
            guard let snapshots, let view = controller.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            do { try rep.representation(using: .png, properties: [:])?.write(to: snapshots.appendingPathComponent("\(name).png")) }
            catch { failures.append("snapshot \(name) not written: \(error.localizedDescription)") }
        }
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

        controller.openForMeasurement(model: model, desktop: false, listen: false)
        controller.startSync()
        await wait(0.6)
        check(controller.state.canvasBoard?.folder == folder, "call open: a board for the call's coding folder (\(controller.state.canvasBoard?.name ?? "-"))")

        check(controller.handleBoardLine("새 캔버스 halo 로그인"), "새 캔버스 halo 로그인 is a board line")
        await wait(0.3)
        guard let boardA = controller.state.canvasBoard, boardA.name == "halo 로그인" else {
            failures.append("board A did not open (\(controller.state.canvasBoard?.name ?? "-"))"); controller.close(); return failures
        }
        var job = TaskRecord(kind: .codex, title: "halo 로그인", prompt: "로그인 화면 만들어줘", target: "Codex", status: .completed,
                             result: "DARVIS-PREVIEW: http://127.0.0.1:9\n로그인 화면을 만들었어요.", createdAt: Date(), updatedAt: Date())
        job.steps = [AgentStep(kind: .edit, tool: "apply_patch", detail: "login.html", added: 40, removed: 0, state: .done)]
        model.tasks = [job]
        let moveKey = "app-\(job.id)"
        controller.state.canvasMoves[moveKey] = CGSize(width: -380, height: 250)
        let diagramA = CanvasDiagram(boxes: [.init(id: "login", label: "로그인 화면")])
        try? CanvasDiagramBoard.shared.draw(diagramA)
        let picture = AppPreviewRenderFixture.image()
        controller.state.appShots[job.id] = CallCanvasAppShot(image: picture, failed: false)
        await wait(2.8)
        snap("1-board-a")
        let savedA = store.load(boardA.id)
        check(savedA?.taskIDs == [job.id], "board A: the job started while it was open is on it")
        check(savedA?.moves[moveKey] == CanvasBoard.Move(x: -380, y: 250), "board A: the moved node is saved")
        check(savedA?.diagram == diagramA, "board A: its 구조도 is saved")
        check(store.picture(board: boardA.id, task: job.id) != nil && savedA?.pictures[job.id] != nil, "board A: the app frame's picture is saved")

        _ = controller.handleBoardLine("새 캔버스 halo 알림")
        await wait(0.6)
        let boardB = controller.state.canvasBoard
        check(boardB?.name == "halo 알림" && boardB?.taskIDs.isEmpty == true, "board B opens empty")
        check(CanvasDiagramBoard.shared.diagram == nil && controller.state.canvasDiagram == nil, "board B shows no 구조도 of board A")
        snap("2-board-b")

        _ = controller.handleBoardLine("전 캔버스")
        await wait(0.3)
        check(controller.state.canvasBoard?.id == boardA.id && controller.state.canvasDiagram == diagramA, "전 캔버스 → board A with its 구조도")
        _ = controller.handleBoardLine("전 캔버스")
        await wait(0.3)
        check(controller.state.canvasBoard?.id == boardB?.id, "전 캔버스 again → board B")

        controller.close()
        await wait(1.5)
        controller.openForMeasurement(model: model, desktop: false, listen: false)
        controller.startSync()
        await wait(0.6)
        check(controller.state.canvasBoard?.id == boardB?.id, "call 2: the board open at hang-up (halo 알림) opens again")

        controller.state.appShots = [:]
        check(controller.handleBoardLine("halo 로그인 캔버스 열어"), "halo 로그인 캔버스 열어 is a board line")
        await wait(0.6)
        let reopened = controller.state.canvasBoard
        check(reopened?.id == boardA.id && reopened?.taskIDs == [job.id], "board A reopens with its job")
        check(controller.state.canvasMoves[moveKey] == CGSize(width: -380, height: 250), "board A's moved node is where it was left")
        check(controller.state.canvasDiagram == diagramA, "board A's 구조도 is back")
        check(controller.state.canvasBoardPictures[job.id] != nil, "board A's app frame shows its saved picture")
        snap("3-board-a-reopened")

        let folderA = scratch.appendingPathComponent("canvas-boards/\(boardA.id.uuidString)", isDirectory: true)
        func lockA(_ locked: Bool) { try? FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: folderA.path) }
        defer { lockA(false) }
        func failSaveAndLeaveA(move: CGSize) {
            controller.state.canvasMoves[moveKey] = move
            lockA(true)
            controller.syncBoard(force: true)
            check(store.load(boardA.id)?.moves[moveKey] != CanvasBoard.Move(x: Double(move.width), y: Double(move.height)),
                  "board A: with its folder locked the move is not saved")
            _ = controller.handleBoardLine("halo 알림 캔버스 열어")
            check(controller.state.canvasBoard?.id == boardB?.id && controller.boardUnsaved[boardA.id] != nil,
                  "board B opens; A's unsaved copy is kept")
            controller.boardRetriedAt = Date()
            lockA(false)
        }
        func retryTwice(_ label: String, _ holds: (CanvasBoard?) -> Bool) {
            controller.syncBoard(now: Date().addingTimeInterval(6)) // pattern-ok:
            check(holds(store.load(boardA.id)), "\(label), after a retry")
            controller.syncBoard(now: Date().addingTimeInterval(12)) // pattern-ok:
            check(holds(store.load(boardA.id)), "\(label), after a second retry")
        }

        let approval = UUID(), card = "darvis.t-r11-link"
        CanvasBoardCardLinks.shared.noteDraft(approval)
        failSaveAndLeaveA(move: CGSize(width: 120, height: -60))
        CanvasBoardCardLinks.shared.made(approval, card: card)
        CanvasBoardCardLinks.shared.finished(approval)
        let linked: (CanvasBoard?) -> Bool = { $0?.cardIDs.contains(card) == true && $0?.moves[moveKey] == CanvasBoard.Move(x: 120, y: -60) }
        controller.syncBoard()
        check(linked(store.load(boardA.id)), "closed unsaved board A: the card link is saved with the move")
        retryTwice("closed unsaved board A keeps the card link and the move", linked)

        _ = controller.handleBoardLine("halo 로그인 캔버스 열어")
        await wait(0.3)
        let again = UUID(), cardAgain = "darvis.t-r11-reopen"
        CanvasBoardCardLinks.shared.noteDraft(again)
        failSaveAndLeaveA(move: CGSize(width: 200, height: 10))
        CanvasBoardCardLinks.shared.made(again, card: cardAgain)
        CanvasBoardCardLinks.shared.finished(again)
        controller.openBoard(boardA.id)
        check(controller.state.canvasBoard?.cardIDs.contains(cardAgain) == true, "board A opened right after the link shows the new card")
        controller.state.canvasMoves[moveKey] = CGSize(width: 210, height: 10)
        controller.syncBoard(force: true)
        check(store.load(boardA.id).map { $0.cardIDs.contains(cardAgain) && $0.moves[moveKey] == CanvasBoard.Move(x: 210, y: 10) } == true,
              "board A's next save keeps the new card")

        _ = controller.handleBoardLine("halo 로그인 캔버스 열어")
        await wait(0.3)
        let draft = CanvasDraft(words: "로그인 오류 문구 정리")
        controller.state.canvasBoard?.drafts = [draft]
        guard let withDraft = controller.state.canvasBoard, let batch = CanvasCardBatch.make(board: withDraft, drafts: [draft]) else {
            failures.append("board A: no batch for its draft"); controller.close(); return failures
        }
        controller.state.canvasBoard?.pendingBatch = batch
        failSaveAndLeaveA(move: CGSize(width: 40, height: 40))
        let batchCard = "darvis.t-r11-batch"
        controller.settleBatch(boardA.id, batch: batch, made: [batch.cards[0].requestID: batchCard], error: nil)
        let settled: (CanvasBoard?) -> Bool = {
            $0?.cardIDs.contains(batchCard) == true && $0?.drafts.isEmpty == true && $0?.pendingBatch == nil
                && $0?.moves[moveKey] == CanvasBoard.Move(x: 40, y: 40)
        }
        check(settled(store.load(boardA.id)), "closed unsaved board A: the settled batch is saved with the move")
        retryTwice("closed unsaved board A keeps the settled batch and the move", settled)
        controller.close()
        await wait(1.5)
        return failures
    }
}
