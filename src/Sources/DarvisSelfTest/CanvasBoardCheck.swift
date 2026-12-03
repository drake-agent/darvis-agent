import Foundation
import CoreGraphics
import DarvisCore
import DarvisUI

extension SelfTest {
    static func canvasBoardCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-canvas-board-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CanvasBoardStore(directory: root)
        let folder = CanvasBoard.folder(root.appendingPathComponent("halo").path)
        let other = CanvasBoard.folder(root.appendingPathComponent("ember").path)

        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var login = CanvasBoard(name: "halo 로그인", folder: folder, createdAt: start)
        var alarm = CanvasBoard(name: "halo 알림", folder: folder, createdAt: start.addingTimeInterval(10))
        try store.save(login); try store.save(alarm)
        let folderMode = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int
        try require(folderMode == 0o700, "the boards folder is 0700 (\(String(describing: folderMode)))")
        try require(store.load(login.id) == login && Set(store.list().map(\.id)) == [login.id, alarm.id], "boards save and list back")
        print("PASS: canvas-board two boards in one folder save and read back")

        func job(_ title: String, at seconds: Double) -> TaskRecord {
            TaskRecord(kind: .codex, title: title, prompt: title, target: "Codex", status: .running,
                       createdAt: start.addingTimeInterval(seconds), updatedAt: start.addingTimeInterval(seconds))
        }
        let loginJob = job("로그인 화면", at: 20), alarmJob = job("알림 설정", at: 40)
        let chat = TaskRecord(kind: .conversation, title: "대화", prompt: "안녕", target: "Darvis", status: .completed,
                              createdAt: start.addingTimeInterval(21), updatedAt: start.addingTimeInterval(21))
        try require(login.land([loginJob, chat], openedAt: start.addingTimeInterval(15)) && login.taskIDs == [loginJob.id],
                    "board A (open from 15 s) takes its coding job, not the chat turn")
        try require(alarm.land([loginJob, alarmJob, chat], openedAt: start.addingTimeInterval(30)) && alarm.taskIDs == [alarmJob.id],
                    "board B (open from 30 s) takes only the job started while it was open")
        try require(!login.land([loginJob], openedAt: start.addingTimeInterval(15)), "a job lands once")
        let openings: [(board: UUID, at: Date)] = [(login.id, start.addingTimeInterval(15)), (alarm.id, start.addingTimeInterval(30))]
        let owner = CanvasBoard.owner(at: start.addingTimeInterval(20), openings: openings)
        try require(owner?.board == login.id && owner?.until == start.addingTimeInterval(30), "a late-heard job belongs to the board open when it started")
        try require(CanvasBoard.owner(at: start.addingTimeInterval(5), openings: openings) == nil, "nothing before the first board")
        var elsewhere = job("다른 폴더 작업", at: 50)
        elsewhere.projectPath = other
        try require(!alarm.land([elsewhere], openedAt: start.addingTimeInterval(30)), "a job in another folder does not land on the board")
        print("PASS: canvas-board a job started on each board lands on its own board only")

        var flip = CanvasBoardFlip()
        flip.show(login.id); flip.show(alarm.id)
        try require(flip.back == login.id, "전 캔버스 goes to the board shown before")
        flip.show(flip.back!)
        try require(flip.open == login.id && flip.back == alarm.id, "pressed once: board A; back is B")
        flip.show(flip.back!)
        try require(flip.open == alarm.id && flip.back == login.id, "pressed twice: back on board B")
        try require(CanvasBoardFlip().back == nil, "no board before: 전 캔버스 has nowhere to go")
        print("PASS: canvas-board 전 캔버스 flips between two boards")

        alarm.moves = ["agent-\(alarmJob.id)": .init(x: 120, y: -40)]
        alarm.diagram = CanvasDiagram(boxes: [.init(id: "alarm", label: "알림")])
        alarm.pictures = [alarmJob.id: "http://localhost:5180"]
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try store.savePicture(png, board: alarm.id, task: alarmJob.id)
        try store.save(alarm)
        try store.saveState(.init(open: alarm.id, previous: login.id))
        let reopened = store.loadState().open.flatMap(store.load)
        try require(reopened == alarm && reopened?.taskIDs == [alarmJob.id] && reopened?.moves == alarm.moves
                    && reopened?.diagram == alarm.diagram && store.picture(board: alarm.id, task: alarmJob.id) == png,
                    "the board open at hang-up reads back with its tasks, moves, diagram and picture")
        print("PASS: canvas-board the board open at hang-up reopens with tasks, moves, diagram and picture")

        try require(CanvasBoardCommand.parse("halo 로그인 캔버스 열어") == .open("halo 로그인"), "open by name parses")
        try require(CanvasBoard.match("halo 로그인", in: [login, alarm]) == .one(login), "the exact name opens that board")
        try require(CanvasBoard.match("할로 로그인", in: [login]) == .none, "a different word does not match")
        try require(CanvasBoard.match("halo 로그", in: [login, alarm]) == .one(login), "a name held in one board opens it")
        let twinA = CanvasBoard(name: "결제 A", folder: other, createdAt: start), twinB = CanvasBoard(name: "결제 B", folder: other, createdAt: start)
        guard case .tie(let tied) = CanvasBoard.match("결제", in: [twinA, twinB, login]) else { throw CheckError.failed("two equal matches tie") }
        try require(Set(tied.map(\.id)) == [twinA.id, twinB.id], "the tie names both boards")
        for (line, command) in [("새 캔버스 halo 로그인", CanvasBoardCommand.make("halo 로그인")), ("새 캔버스", .make(nil)),
                                ("새 캔버스 열어", .make(nil)), ("새 캔버스 halo 알림 만들어 줘", .make("halo 알림")),
                                ("전 캔버스", .previous), ("전 캔버스로 가", .previous), ("이전 캔버스 열어 줘", .previous)] {
            try require(CanvasBoardCommand.parse(line) == command, "\(line) → \(command) (got \(String(describing: CanvasBoardCommand.parse(line))))")
        }
        for line in ["캔버스 열어", "오늘 날씨 어때", "Codex로 캔버스 화면 고쳐줘", "캔버스 모드 켜"] {
            try require(CanvasBoardCommand.parse(line) == nil, "not a board line: \(line)")
        }
        try require(CanvasBoard.defaultName(folder: folder, existing: [CanvasBoard(name: "halo 1", folder: folder)]) == "halo 2",
                    "no name said: the folder's name and the next free number")
        print("PASS: canvas-board names open by closest match; a tie highlights both; board lines parse")

        let damaged = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: true)
        try Data("{ not a board".utf8).write(to: damaged.appendingPathComponent("board.json"))
        try require(store.list().count == 2 && FileManager.default.fileExists(atPath: damaged.appendingPathComponent("board.json").path),
                    "a damaged board is skipped and left on disk")
        print("PASS: canvas-board a damaged board file is skipped and left on disk")

        let many = (0..<13).map { CanvasBoard(name: "ember \($0)", folder: other, createdAt: start.addingTimeInterval(Double($0))) }
        for board in many { try store.save(board) }
        let strip = CanvasBoardStripLayout.make(store.list(), open: alarm.id)
        let ember = strip.sections.first { $0.folder == other }
        try require(strip.open?.id == alarm.id && strip.sections.first?.folder == folder, "the open board first, then its own folder")
        try require(ember?.boards.count == 12 && ember?.more == 1 && ember?.boards.first?.name == "ember 12", "12 newest shown, 1 behind 더 보기")
        try require(CanvasBoardStripLayout.make(store.list(), open: alarm.id, expanded: [other]).sections.first { $0.folder == other }?.boards.count == 13,
                    "더 보기 shows the rest")
        try require(store.list().count == 15, "no board is deleted")
        let openEmber = CanvasBoardStripLayout.make(store.list(), open: many[5].id).sections.first { $0.folder == other }
        try require(openEmber?.boards.count == 11 && openEmber?.more == 1, "the open board counts toward its folder's 12")
        print("PASS: canvas-board the strip shows 12 a folder plus 더 보기; nothing is deleted")

        let diagrams = CanvasDiagramBoard()
        let call = diagrams.begin()
        try diagrams.draw(CanvasDiagram(boxes: [.init(id: "login", label: "로그인")]))
        diagrams.replace(with: alarm.diagram)
        try require(diagrams.call == call && diagrams.diagram == alarm.diagram, "switching boards replaces the diagram under the same call")
        diagrams.replace(with: nil)
        try require(diagrams.call == call && diagrams.diagram == nil, "a board with no diagram shows none, not the last board's")
        diagrams.end(); diagrams.replace(with: alarm.diagram)
        try require(diagrams.diagram == nil, "between calls nothing is replaced")
        print("PASS: canvas-board the diagram swaps with the board under one call id")

        let links = CanvasBoardCardLinks()
        let approval = UUID(), stray = UUID()
        links.setOpen(login.id); links.noteDraft(approval)
        links.setOpen(alarm.id)
        links.made(approval, card: "darvis.t-login-copy"); links.made(stray, card: "darvis.t-none")
        let taken = links.take()
        try require(taken.count == 1 && taken[0].board == login.id && taken[0].card == "darvis.t-login-copy" && links.take().isEmpty,
                    "the made card returns to the board open at draft time, once")
        print("PASS: canvas-board a made card's id returns to the board its draft came from")

        let gone = UUID()
        var shown = login
        shown.taskIDs.append(gone)
        let picture = try require1x1()
        let content = CallCanvasBoardContent(board: shown, tasks: [loginJob, alarmJob, chat], since: start.addingTimeInterval(100),
                                             pictures: [gone: picture])
        try require(content.jobs.map(\.id) == [loginJob.id] && content.since == .distantPast, "the canvas reads the board's jobs from any call")
        try require(content.orphans.map(\.id) == [gone], "a job gone from the store shows its saved picture (작업 기록 없음)")
        try require(content.shots([:])[gone]?.image != nil, "a saved picture stands in until a live snapshot comes")
        let callOnly = CallCanvasBoardContent(board: nil, tasks: [loginJob], since: start, pictures: [:])
        try require(callOnly.jobs.count == 1 && callOnly.since == start, "no board: the call's own work, as before")
        print("PASS: canvas-board the canvas reads the open board's jobs and saved pictures")
    }

    private static func require1x1() throws -> CGImage {
        guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else { throw CheckError.failed("canvas-board: no test picture") }
        return image
    }
}
