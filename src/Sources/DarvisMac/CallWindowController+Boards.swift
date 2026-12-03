import AppKit
import ImageIO
import DarvisHost
import DarvisCore
import DarvisUI

extension CallWindowController {
    static let boardSaveDelay: TimeInterval = 2
    static let notAllowedLine = "폴더 허용 안 됨 · 설정 → 연결"
    static let noPreviousLine = "전 캔버스 없음"
    static let tieLine = "같은 이름 여럿 · 띠에서 고르기"
    static func notFoundLine(_ name: String) -> String { "'\(name)' 캔버스 없음" }

    func openBoardAtCallOpen() {
        state.canvasBoard = nil
        state.canvasBoardExpanded = []
        state.canvasBoardNote = nil
        state.canvasSince = nil
        boardLooking = false
        let saved = boardStore.loadState()
        boardFlip = CanvasBoardFlip(open: nil, previous: saved.previous)
        boardOpenings = []
        boardLanded = []
        if let id = saved.open, let board = boardUnsaved[id] ?? boardStore.load(id) { show(board) } else { makeBoard(nil) }
    }

    func closeBoard() {
        if boardLooking { leaveBoardLook(Date()) }
        boardLooking = false
        guard var board = state.canvasBoard else { return }
        offerBatchAfterCall(&board)
        state.canvasBoard = board
        if boardDirtySince == nil { boardDirtySince = Date() }
        syncBoard(force: true)
        keepIfUnsaved()
        CanvasBoardCardLinks.shared.setOpen(nil)
    }

    func handleBoardLine(_ text: String) -> Bool {
        guard let command = CanvasBoardCommand.parse(text) else { return false }
        switch command {
        case .make(let name): makeBoard(name)
        case .open(let name): openBoard(named: name)
        case .previous: openPreviousBoard()
        }
        setCanvas(true)
        return true
    }

    func makeBoard(_ name: String?) {
        let folder = CanvasBoard.folder(model?.projectPath ?? "")
        let board = CanvasBoard(name: name ?? CanvasBoard.defaultName(folder: folder, existing: allBoards()), folder: folder)
        leaveBoard()
        do { try boardStore.save(board) } catch { state.canvasBoardNote = "캔버스 저장 실패 · \(error.localizedDescription)" }
        show(board)
    }

    func openBoard(_ id: UUID) {
        guard id != state.canvasBoard?.id else { return }
        leaveBoard()
        guard let board = boardUnsaved[id] ?? boardStore.load(id) else { state.canvasBoardNote = "캔버스 읽기 실패"; refreshBoards(); return }
        show(board)
    }

    func openBoard(named name: String) {
        switch CanvasBoard.match(name, in: allBoards()) {
        case .one(let board):
            state.canvasBoardTies = []
            openBoard(board.id)
        case .tie(let boards):
            state.canvasBoardTies = Set(boards.map(\.id))
            state.canvasBoardExpanded.formUnion(boards.map(\.folder))
            state.canvasBoardNote = Self.tieLine
        case .none:
            state.canvasBoardNote = Self.notFoundLine(name)
        }
    }

    func openPreviousBoard() {
        guard let previous = boardFlip.back else { state.canvasBoardNote = Self.noPreviousLine; return }
        openBoard(previous)
    }

    func allBoards() -> [CanvasBoard] {
        var boards = boardStore.list().map { boardUnsaved[$0.id] ?? $0 }
        if let open = state.canvasBoard {
            boards.removeAll { $0.id == open.id }
            boards.append(open)
        }
        return boards
    }

    func refreshBoards() { state.canvasBoards = allBoards() }

    private func leaveBoard() {
        guard state.canvasBoard != nil else { return }
        if boardLooking { leaveBoardLook(Date()) }
        syncBoard(force: true)
        keepIfUnsaved()
    }

    private func keepIfUnsaved() {
        guard boardDirtySince != nil, let board = state.canvasBoard else { return }
        boardUnsaved[board.id] = board
    }

    private func show(_ board: CanvasBoard) {
        boardFlip.show(board.id)
        state.canvasBoard = board
        state.canvasBoardTies = []
        state.canvasBoardNote = nil
        state.canvasMoves = board.moves.mapValues { CGSize(width: $0.x, height: $0.y) }
        state.canvasLive = [:]
        CanvasDiagramBoard.shared.replace(with: board.diagram)
        state.canvasDiagram = CanvasDiagramBoard.shared.diagram
        var pictures: [UUID: CGImage] = [:]
        for task in board.pictures.keys {
            if let data = boardStore.picture(board: board.id, task: task), let source = CGImageSourceCreateWithData(data as CFData, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { pictures[task] = image }
        }
        state.canvasBoardPictures = pictures
        state.canvasBoardCards = []
        boardCardsReadAt = .distantPast
        briefAnswered.formUnion((model?.tasks ?? []).filter { board.taskIDs.contains($0.id) && $0.status.isTerminal }.map(\.id))
        boardSavedShots = [:]
        boardOpenedAt = Date()
        boardOpenings.append((board.id, boardOpenedAt))
        boardDirtySince = boardUnsaved[board.id] == nil ? nil : boardOpenedAt
        CanvasBoardCardLinks.shared.setOpen(board.id)
        if !board.folder.isEmpty {
            if boardAllowedFolders().contains(board.folder) { model?.projectPath = board.folder }
            else { state.canvasBoardNote = Self.notAllowedLine }
        }
        do { try boardStore.saveState(.init(open: board.id, previous: boardFlip.previous)) }
        catch { state.canvasBoardNote = "캔버스 저장 실패 · \(error.localizedDescription)" }
        state.canvasSince = nil
        if boardLooking { arriveAtBoard(Date()) }
        refreshBoards()
    }

    private var looksAtBoard: Bool {
        guard state.canvasBoard != nil, state.layout == .canvas, let window, window.isVisible, !window.isMiniaturized,
              !closing, !hiddenForRedline else { return false }
        return window.occlusionState.contains(.visible)
    }

    func followBoardLook(now: Date = Date()) {
        let looking = looksAtBoard
        if looking != boardLooking {
            boardLooking = looking
            if looking { arriveAtBoard(now) } else { leaveBoardLook(now) }
        } else if looking, state.canvasSince?.isDone == true {
            state.canvasSince = nil
            markBoardSeen(now)
        }
    }

    private func arriveAtBoard(_ now: Date) {
        guard var board = state.canvasBoard else { return }
        let tasks = model?.tasks ?? [], pages = LivePagesSetup.pages()
        let landedJobs = board.land(tasks, openedAt: boardOpenedAt)
        let landedPages = board.land(pages: pages, openedAt: boardOpenedAt)
        if landedJobs || landedPages {
            board.changedAt = now
            state.canvasBoard = board
            if boardDirtySince == nil { boardDirtySince = now }
        }
        var written: [UUID: Date] = [:]
        for task in board.pictures.keys {
            let path = boardStore.pictureURL(board: board.id, task: task).path
            if let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date { written[task] = date }
        }
        state.canvasSince = CanvasSinceLook.make(board: board, jobs: tasks, pages: pages, pictures: written)
        if state.canvasSince == nil { markBoardSeen(now) }
    }

    private func leaveBoardLook(_ now: Date) {
        state.canvasSince = nil
        syncBoard(force: true)
        markBoardSeen(Date())
    }

    private func markBoardSeen(_ now: Date) {
        guard var board = state.canvasBoard else { return }
        board.markSeen(now)
        state.canvasBoard = board
        if boardDirtySince == nil { boardDirtySince = now }
    }

    func syncBoard(force: Bool = false, now: Date = Date()) {
        guard var board = state.canvasBoard else { return }
        var changed = false
        for link in CanvasBoardCardLinks.shared.take() {
            if link.board == board.id {
                if !board.cardIDs.contains(link.card) { board.cardIDs.append(link.card); changed = true }
            } else if let other = changeClosedBoard(link.board, now: now, { other in
                guard !other.cardIDs.contains(link.card) else { return false }
                other.cardIDs.append(link.card); return true
            }), !other.saved {
                state.canvasBoardNote = "카드 연결 저장 실패 · \(other.board.name)"
            }
        }
        let tasks = model?.tasks ?? []
        if board.land(tasks, openedAt: boardOpenedAt) { changed = true }
        for task in tasks where task.kind.isCodingAgent && task.createdAt >= state.since && task.createdAt < boardOpenedAt
            && !boardLanded.contains(task.id) {
            boardLanded.insert(task.id)
            guard let owner = CanvasBoard.owner(at: task.createdAt, openings: boardOpenings) else { continue }
            if owner.board == board.id {
                if board.land([task], openedAt: owner.from, until: owner.until) { changed = true }
            } else {
                changeClosedBoard(owner.board, now: now) { $0.land([task], openedAt: owner.from, until: owner.until) }
            }
        }
        let moves = state.canvasMoves.mapValues { CanvasBoard.Move(x: Double($0.width), y: Double($0.height)) }
        if moves != board.moves { board.moves = moves; changed = true }
        let diagram = CanvasDiagramBoard.shared.diagram
        if diagram != board.diagram { board.diagram = diagram; changed = true }
        let pages = force && state.layout != .canvas ? LivePagesSetup.pages() : state.canvasPages
        if board.land(pages: pages, openedAt: boardOpenedAt) { changed = true }
        if answerBriefQuestions(tasks, board: &board) { changed = true }
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var fresh: [(UUID, CGImage)] = []
        for id in board.taskIDs {
            guard let image = state.appShots[id]?.image, boardSavedShots[id] != ObjectIdentifier(image) else { continue }
            guard let url = byID[id]?.previewURL ?? state.appPreviewsSeen[id] else { continue }
            fresh.append((id, image))
            if board.pictures[id] != url.absoluteString { board.pictures[id] = url.absoluteString; changed = true }
        }
        if changed || !fresh.isEmpty {
            if changed { board.changedAt = now }
            state.canvasBoard = board
            boardPendingShots.merge(fresh.map { ($0.0, $0.1) }) { _, new in new }
            if boardDirtySince == nil { boardDirtySince = now }
        }
        retryUnsaved(now: now)
        checkCardFixes()
        refreshBoardCards(now: now)
        guard let since = boardDirtySince, force || now.timeIntervalSince(since) >= Self.boardSaveDelay else { return }
        saveBoard(board)
    }

    @discardableResult
    private func changeClosedBoard(_ id: UUID, now: Date = Date(), _ change: (inout CanvasBoard) -> Bool) -> (board: CanvasBoard, saved: Bool)? {
        guard var board = boardUnsaved[id] ?? boardStore.load(id), change(&board) else { return nil }
        board.changedAt = now
        do { try boardStore.save(board); boardUnsaved[id] = nil; return (board, true) }
        catch { boardUnsaved[id] = board; return (board, false) }
    }

    private func retryUnsaved(now: Date) {
        guard !boardUnsaved.isEmpty, now.timeIntervalSince(boardRetriedAt) >= 5 else { return }
        boardRetriedAt = now
        for (id, board) in boardUnsaved where id != state.canvasBoard?.id {
            do { try boardStore.save(board); boardUnsaved[id] = nil } catch { continue }
        }
    }

    private func saveBoard(_ board: CanvasBoard) {
        for (task, image) in boardPendingShots {
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { continue }
            do {
                try boardStore.savePicture(png, board: board.id, task: task)
                boardSavedShots[task] = ObjectIdentifier(image)
                boardPendingShots.removeValue(forKey: task)
            } catch { state.canvasBoardNote = "캔버스 그림 저장 실패"; return }
        }
        do {
            try boardStore.save(board)
            boardDirtySince = nil
            boardUnsaved[board.id] = nil
            refreshBoards()
        } catch {
            state.canvasBoardNote = "캔버스 저장 실패 · \(error.localizedDescription)"
            boardDirtySince = Date()
        }
    }
}

struct CardFixRun {
    var plan: CanvasCardFixPlan
    var folder: URL
    var title: String
    var words: String
    var startedAt: ContinuousClock.Instant
}

extension CallWindowController {
    static let cardsReadEvery: TimeInterval = 30
    static let goalsReadEvery: TimeInterval = 600
    static let noDraftsLine = "초안 없음"
    static let noFolderLine = "폴더 없는 캔버스 · 카드로 못 만듦 · 초안은 그대로"
    static let noGoalLine = "이 폴더의 Dasks 목표 없음 · 초안은 그대로"

    @discardableResult
    func addDraft(_ words: String, marks: [CanvasMark]) -> Bool {
        guard var board = state.canvasBoard else { model?.showCallNotice("캔버스 보드 없음"); return false }
        let work = marks.first { [.agent, .app, .box, .card].contains($0.kind) }
        var draft = CanvasDraft(words: words.trimmingCharacters(in: .whitespacesAndNewlines), marks: marks.map(\.line), nodeID: work?.nodeID)
        draft.context = draftLayout(marks)
        if let work, let task = canvasTask(work.nodeID) {
            draft.jobTitle = task.title
            draft.folder = task.projectPath
            draft.branch = task.buildStart?.branch ?? task.projectPath.flatMap(CanvasDraft.branch(in:))
            draft.lastResult = DasksTurns.firstLine(AgentOutcome.read(task.result ?? "").text).nilIfEmpty
        } else if let work, work.kind == .card {
            draft.jobTitle = work.name
        }
        let now = Date()
        board.drafts.append(draft)
        board.changedAt = now
        state.canvasBoard = board
        if boardDirtySince == nil { boardDirtySince = now }
        sayLine("초안에 넣었어요") // copy:voice
        return true
    }

    func groupDrafts() {
        guard var board = state.canvasBoard else { model?.showCallNotice("캔버스 보드 없음"); return }
        guard !board.drafts.isEmpty else { state.canvasBatchNote = Self.noDraftsLine; return }
        guard !board.folder.isEmpty else { state.canvasBatchNote = Self.noFolderLine; return }
        let ids = Set(board.drafts.map(\.id))
        if board.pendingBatch.map({ Set($0.cards.flatMap(\.draftIDs)) }) != ids {
            board.pendingBatch = CanvasCardBatch.make(board: board, drafts: board.drafts)
        }
        state.canvasBatchNote = nil
        board.changedAt = Date()
        state.canvasBoard = board
        markBoardChanged()
        syncBoard(force: true)
        setCanvas(true)
        sayLine("카드 \(board.pendingBatch?.cards.count ?? 0)장으로 묶었어요. 화면에서 만들기를 눌러 주세요") // copy:voice
    }

    func approveBatch() {
        guard let board = state.canvasBoard, let batch = board.pendingBatch, !state.canvasBatchBusy else { return }
        state.canvasBatchBusy = true
        Task { [weak self] in
            guard let self else { return }
            let result = await self.makeCards(board: board, batch: batch)
            self.state.canvasBatchBusy = false
            self.settleBatch(board.id, batch: batch, made: result.made, error: result.error)
        }
    }

    func declineBatch() {
        guard var board = state.canvasBoard, board.pendingBatch != nil else { return }
        board.pendingBatch = nil
        board.changedAt = Date()
        state.canvasBoard = board
        state.canvasBatchNote = nil
        markBoardChanged()
        syncBoard(force: true)
    }

    func makeCards(board: CanvasBoard, batch: CanvasCardBatch) async -> (made: [String: String], error: String?) {
        guard !board.folder.isEmpty else { return ([:], Self.noFolderLine) }
        let client = boardDasks
        let goals: [DasksGoal]
        if let cached = boardGoals, ContinuousClock.now - cached.at < .seconds(Self.goalsReadEvery) { goals = cached.goals }
        else {
            do { goals = try await client.goals(); boardGoals = (ContinuousClock.now, goals) }
            catch { return ([:], error.localizedDescription) }
        }
        let remote = await CardWorktree.remote(URL(fileURLWithPath: board.folder))
        guard let goal = DasksGoal.goal(remote: remote, folder: board.folder, in: goals) else { return ([:], Self.noGoalLine) }
        var made: [String: String] = [:]
        for card in batch.cards where board.madeCards?[card.requestID] == nil {
            do {
                let draft = try DasksDraft(project: goal.id, title: card.title, body: board.brief.leading(card: card.body))
                    .filed(milestone: goal.activeMilestone, project: board.name)
                made[card.requestID] = try await client.create(draft).id
            } catch {
                return (made, error.localizedDescription)
            }
        }
        return (made, nil)
    }

    func settleBatch(_ boardID: UUID, batch: CanvasCardBatch, made: [String: String], error: String?) {
        func settle(_ board: inout CanvasBoard) -> Bool {
            var record = board.madeCards ?? [:]
            record.merge(made) { _, new in new }
            board.madeCards = record
            for card in batch.cards {
                guard let id = record[card.requestID] else { continue }
                if !board.cardIDs.contains(id) { board.cardIDs.append(id) }
                board.drafts.removeAll { card.draftIDs.contains($0.id) }
            }
            if batch.cards.allSatisfy({ record[$0.requestID] != nil }) { board.pendingBatch = nil }
            board.changedAt = Date()
            return true
        }
        if var board = state.canvasBoard, board.id == boardID {
            _ = settle(&board)
            state.canvasBoard = board
            state.canvasBatchNote = error
            markBoardChanged()
            syncBoard(force: true)
            boardCardsReadAt = .distantPast
        } else if changeClosedBoard(boardID, settle) == nil {
            return
        }
        if error == nil, !made.isEmpty { sayLine("카드 \(made.count)장을 만들었어요") } // copy:voice
    }

    func refreshBoardCards(now: Date) {
        guard state.layout == .canvas, let board = state.canvasBoard, now.timeIntervalSince(boardCardsReadAt) >= Self.cardsReadEvery else { return }
        boardCardsReadAt = now
        Task { [weak self] in
            guard let self, let cards = try? await self.boardDasks.cards() else { return }
            let goals = self.boardGoals?.goals ?? []
            let remote = board.folder.isEmpty ? nil : await CardWorktree.remote(URL(fileURLWithPath: board.folder))
            let goal = board.folder.isEmpty ? nil : DasksGoal.goal(remote: remote, folder: board.folder, in: goals)?.id
            let shown = cards.filter { board.cardIDs.contains($0.id) || (goal != nil && $0.goal == goal && $0.project == board.name) }
                .sorted { (board.cardIDs.firstIndex(of: $0.id) ?? .max, $0.id) < (board.cardIDs.firstIndex(of: $1.id) ?? .max, $1.id) }
            guard self.state.canvasBoard?.id == board.id, shown != self.state.canvasBoardCards else { return }
            self.state.canvasBoardCards = shown
        }
    }

    func startCardFix(_ cardID: String, text: String, words: String) {
        guard let model, let board = state.canvasBoard, !board.folder.isEmpty, boardAllowedFolders().contains(board.folder) else {
            model?.showCallNotice(Self.notAllowedLine)
            return
        }
        guard let card = state.canvasBoardCards.first(where: { $0.id == cardID }) else { model.showCallNotice(CanvasMark.goneLine); return }
        let repo = URL(fileURLWithPath: board.folder), selection = model.captureCallJobSelection(), block = boardBlock()
        sayLine("카드를 고쳐 볼게요") // copy:voice
        Task { [weak self] in
            guard let self else { return }
            let base = await CardWorktree.base(repo)
            var head: String?, open = false
            if let pr = card.pr, let ref = Self.pullRequest(pr), let gh = GitHubCLI.locateGH(),
               let state = await GitHubCLI.read(repo: ref.repo, number: ref.number, gh: gh, run: ChildProcess.executeLocal) {
                guard DasksGoal.repoName(await CardWorktree.remote(repo) ?? "") == ref.repo.lowercased() else {
                    self.model?.showCallNotice("다른 저장소의 카드 · 이 폴더에서 못 고침"); return
                }
                head = state.headRefName; open = state.isOpen
            }
            if head == nil, await CardWorktree.remoteBranchExists(repo, "human/\(card.id)") { head = "human/\(card.id)"; open = true }
            let stamp = Self.stamp.string(from: Date())
            guard let plan = CanvasCardFixPlan.make(card: card.id, status: card.status, claimedBy: card.claimedBy, prHead: head, prOpen: open,
                                                    base: base, stamp: stamp) else {
                self.model?.showCallNotice("카드 브랜치를 정하지 못함"); return
            }
            let folder: URL
            do { folder = try await CardWorktree.prepare(repo: repo, plan: plan) }
            catch { self.model?.showCallNotice(error.localizedDescription); return }
            self.launchCardFix(plan, folder: folder, title: card.titleKo ?? card.title, text: text, words: words, selection: selection, block: block)
        }
    }

    private func launchCardFix(_ plan: CanvasCardFixPlan, folder: URL, title: String, text: String, words: String, selection: CallJobSelection,
                               block: String?) {
        guard let model else { return }
        let body = block.map { $0 + "\n\n" + plan.jobText(text, title: title) } ?? plan.jobText(text, title: title)
        let draft: CallJobDraft
        do {
            draft = try model.prepareCallJob(body, selection: CallJobSelection(catalog: selection.catalog, botID: nil, codingFolder: folder.path),
                                             addressedText: body)
        } catch { model.showCallNotice(error.localizedDescription); return }
        ensureDesk()
        let jobs = model.callJobs.snapshots(activeOnly: false)
        let jobID = model.callJobs.nextSpokenID
        var send = CallVisible.makeSend(kind: .newJob(body), jobs: jobs, nextID: jobID, say: "카드 \(plan.card)를 고칠게요", draft: draft) // copy:voice
        send.kind = .newJob(body)
        cardFixes[jobID] = CardFixRun(plan: plan, folder: folder, title: title, words: words, startedAt: .now)
        presentRoute(send, riskyHeld: false, jobs: jobs, decided: Date())
        watchCardFixes()
    }

    func watchCardFixes() {
        guard cardFixWatch == nil else { return }
        cardFixWatch = Task { [weak self] in
            while let self, !self.cardFixes.isEmpty, !Task.isCancelled {
                self.checkCardFixes()
                try? await Task.sleep(for: .seconds(2))
            }
            self?.cardFixWatch = nil
        }
    }

    func markBoardChanged() { if boardDirtySince == nil { boardDirtySince = Date() } }

    func checkCardFixes() {
        guard let model, !cardFixes.isEmpty else { return }
        for (jobID, run) in cardFixes {
            guard let job = model.callJobs.job(jobID) else {
                if ContinuousClock.now - run.startedAt > .seconds(60) { cardFixes[jobID] = nil }
                continue
            }
            guard job.state.isTerminal else { continue }
            cardFixes[jobID] = nil
            guard let task = job.taskID.flatMap({ id in model.tasks.first { $0.id == id } }), task.status == .completed || task.status == .failed else { continue }
            finishCardFix(run, task: task)
        }
    }

    private func finishCardFix(_ run: CardFixRun, task: TaskRecord) {
        let change = DasksTurns.firstLine(AgentOutcome.read(task.result ?? "").text).nilIfEmpty ?? run.words
        let outcome = task.agentOutcome == .succeeded ? "에이전트 성공" : task.agentOutcome == .failed ? "에이전트 실패" : task.status.title // copy:prompt
        let check = [outcome, CrossReview.shownLine(task)].compactMap { $0 }.joined(separator: " · ")
        let request = "darvis-fix-\(task.id.uuidString.prefix(13).lowercased())"
        let dasks = boardDasks
        Task { [weak self] in
            var commit: String?
            if task.status == .completed {
                do { commit = try await CardWorktree.finish(run.folder, plan: run.plan, message: "\(run.plan.card): \(change)") }
                catch { self?.model?.showCallNotice(error.localizedDescription) }
            }
            do {
                try await dasks.message(card: run.plan.card, requestID: request, text: run.plan.conclusion(change: change, commit: commit, check: check))
                self?.sayLine("카드에 결론을 남겼어요") // copy:voice
            } catch { self?.model?.showCallNotice(error.localizedDescription) }
        }
    }

    func offerBatchAfterCall(_ board: inout CanvasBoard) {
        guard !board.drafts.isEmpty, !board.folder.isEmpty else { return }
        let ids = Set(board.drafts.map(\.id))
        if board.pendingBatch.map({ Set($0.cards.flatMap(\.draftIDs)) }) != ids {
            board.pendingBatch = CanvasCardBatch.make(board: board, drafts: board.drafts)
        }
        guard let count = board.pendingBatch?.cards.count, count > 0 else { return }
        let boardID = board.id
        notch?.boardNote = (boardNoteID, { [weak self] in self?.confirmBatchAfterCall(boardID) })
        notch?.showThoughtNote(boardNoteID, text: "카드 \(count)장 정리할까요?", failed: false)
    }

    func confirmBatchAfterCall(_ boardID: UUID) {
        guard let board = boardUnsaved[boardID] ?? boardStore.load(boardID), let batch = board.pendingBatch else { return }
        let alert = NSAlert()
        alert.messageText = "카드 \(batch.cards.count)장 만들기"
        alert.informativeText = "‘\(board.name)’ 캔버스 초안에서:\n" + batch.cards.map { "· \($0.title)" }.joined(separator: "\n")
        alert.addButton(withTitle: "만들기")
        alert.addButton(withTitle: "나중에")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { [weak self] in
            guard let self else { return }
            let result = await self.makeCards(board: board, batch: batch)
            self.settleBatch(boardID, batch: batch, made: result.made, error: result.error)
            if let error = result.error { self.model?.showCallNotice(error) }
        }
    }

    static func pullRequest(_ url: String) -> (repo: String, number: Int)? {
        guard let match = url.range(of: #"github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/pull/(\d+)"#, options: .regularExpression) else { return nil }
        let parts = url[match].split(separator: "/")
        guard parts.count >= 5, let number = Int(parts[4]) else { return nil }
        return ("\(parts[1])/\(parts[2])", number)
    }

    static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter
    }()
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

extension CallWindowController {
    func boardBlock() -> String? {
        guard !liveFrame.sendingElement, let brief = state.canvasBoard?.brief, !brief.isEmpty else { return nil }
        guard let block = brief.block else { model?.showCallNotice(CanvasBoardBrief.leftOut); return nil }
        return block
    }

    func withBrief(_ text: String) -> String { boardBlock().map { $0 + "\n\n" + text } ?? text }

    func noteBrief(_ words: String, target: String?) {
        guard var board = state.canvasBoard else { return }
        board.brief.note(words, target: target)
        board.changedAt = Date()
        state.canvasBoard = board
        markBoardChanged()
    }

    func noteBriefDecision(_ text: String) {
        guard var board = state.canvasBoard else { return }
        board.brief.decided(text, target: nil)
        state.canvasBoard = board
        markBoardChanged()
    }

    func clearBrief() {
        guard var board = state.canvasBoard else { model?.showCallNotice("캔버스 보드 없음"); return }
        board.brief.clear()
        board.changedAt = Date()
        state.canvasBoard = board
        markBoardChanged()
        syncBoard(force: true)
        sayLine("브리프를 비웠어요") // copy:voice
    }

    func answerBriefQuestions(_ tasks: [TaskRecord], board: inout CanvasBoard) -> Bool {
        var changed = false
        for task in tasks where board.taskIDs.contains(task.id) && task.status == .completed && !briefAnswered.contains(task.id) {
            briefAnswered.insert(task.id)
            let before = board.brief.questions.count
            board.brief.answered("agent-\(task.id)")
            board.brief.answered("app-\(task.traceOf ?? task.id)")
            if board.brief.questions.count != before { changed = true }
        }
        return changed
    }
}
