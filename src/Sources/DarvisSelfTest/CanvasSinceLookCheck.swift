import Foundation
import DarvisCore

extension SelfTest {
    static func canvasSinceLookCheck() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-canvas-since-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CanvasBoardStore(directory: root)
        let oldID = UUID()
        let oldJSON = """
        {"version":1,"id":"\(oldID.uuidString)","name":"halo 로그인","folder":"/Users/alex/Projects/halo",
         "createdAt":"2027-01-15T08:00:00Z","changedAt":"2027-01-15T08:10:00Z","taskIDs":[],"cardIDs":[],"moves":{},
         "pageIDs":[],"pictures":[]}
        """ // copy:fixture
        let folder = root.appendingPathComponent(oldID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(oldJSON.utf8).write(to: folder.appendingPathComponent("board.json"))
        guard var old = store.load(oldID) else { throw CheckError.failed("a board saved before seenAt no longer reads") }
        try require(old.seenAt == nil && old.seenBoxes == nil, "an old board reads with no last look")
        try require(CanvasSinceLook.make(board: old, jobs: [], pages: [], pictures: [:]) == nil,
                    "an old board shows nothing on its first look")
        let changedAt = old.changedAt
        old.markSeen(at(100))
        try require(old.changedAt == changedAt, "a look is not a change: the strip's order stays")
        try store.save(old)
        try require(store.load(oldID)?.seenAt == at(100), "the last look saves and reads back")
        print("PASS: canvas-since-look a board saved before seenAt reads, shows nothing first, and keeps its look")

        func job(_ kind: TaskKind, _ title: String, _ status: TaskStatus, created: Double, updated: Double) -> TaskRecord {
            TaskRecord(kind: kind, title: title, prompt: title, target: kind == .claude ? "Claude Code" : "Codex", status: status,
                       createdAt: at(created), updatedAt: at(updated))
        }
        let finished = job(.codex, "로그인 다시 짜기", .completed, created: 10, updated: 400)
        let asking = job(.claude, "키체인 이전", .awaitingInput, created: 20, updated: 500)
        let added = job(.codex, "세션 만료 처리", .running, created: 600, updated: 650)
        let oldDone = job(.codex, "온보딩 문구", .completed, created: 5, updated: 50)
        let stillRunning = job(.claude, "설정 정리", .running, created: 30, updated: 700)
        let newPage = LivePage(title: "출시 메모", kind: .note, created: at(300), updated: at(300)) // copy:fixture
        let oldPage = LivePage(title: "옛 메모", kind: .note, created: at(40), updated: at(40)) // copy:fixture
        var board = CanvasBoard(name: "로그인 개편", folder: "/Users/alex/Projects/halo", createdAt: start,
                                taskIDs: [finished.id, asking.id, added.id, oldDone.id, stillRunning.id],
                                pageIDs: [newPage.id, oldPage.id],
                                pictures: [finished.id: "http://localhost:5180", oldDone.id: "http://localhost:5181"])
        board.diagram = CanvasDiagram(boxes: [.init(id: "login", label: "로그인")]) // copy:fixture
        board.markSeen(at(100))
        try require(board.seenBoxes == ["login"], "a look keeps the boxes it saw")
        board.diagram = CanvasDiagram(boxes: [.init(id: "login", label: "로그인"), .init(id: "expiry", label: "세션 만료")]) // copy:fixture
        let other = job(.codex, "다른 보드 일", .completed, created: 200, updated: 300)
        let pictures = [finished.id: at(450), oldDone.id: at(60)]
        guard var since = CanvasSinceLook.make(board: board, jobs: [finished, asking, added, oldDone, stillRunning, other],
                                               pages: [newPage, oldPage], pictures: pictures) else {
            throw CheckError.failed("changes while away show nothing")
        }
        let byNode = Dictionary(since.changes.map { ($0.nodeID, $0.kind) }, uniquingKeysWith: { first, _ in first })
        try require(byNode["agent-\(finished.id)"] == .done, "a job finished while away is 완료")
        try require(byNode["agent-\(asking.id)"] == .answer, "a job that asked while away waits on an answer")
        try require(byNode["agent-\(added.id)"] == .added, "a job started while away is a new node")
        try require(byNode["page-\(newPage.id)"] == .added, "a page made while away is a new node")
        try require(byNode["box-expiry"] == .added && byNode["box-login"] == nil, "only the box drawn while away is new")
        try require(byNode["app-\(finished.id)"] == .picture && byNode["app-\(oldDone.id)"] == nil,
                    "only the app picture saved while away is new")
        try require(byNode["agent-\(oldDone.id)"] == nil && byNode["agent-\(stillRunning.id)"] == nil && byNode["page-\(oldPage.id)"] == nil,
                    "work finished before the look, or still at work since before it, stays as it was")
        try require(byNode["agent-\(other.id)"] == nil, "another board's job is not this board's change")
        try require(since.changes.count == 6, "six changes (\(since.changes.map(\.nodeID)))")
        print("PASS: canvas-since-look the changed-since rule marks only what changed while away")

        try require(since.headline == "자리 비운 사이 6개 바뀜", "headline: \(since.headline)")
        try require(since.counts.map { "\($0.word) \($0.count)" } == ["답 기다리는 중 1", "완료 1", "새 칸 3", "새 그림 1"],
                    "counts: \(since.counts.map { "\($0.word) \($0.count)" })")
        let order = since.changes.map(\.nodeID)
        try require(order == ["agent-\(asking.id)", "box-expiry", "page-\(newPage.id)", "agent-\(finished.id)", "app-\(finished.id)",
                              "agent-\(added.id)"], "tour order: \(order)")
        try require(since.next() == "agent-\(asking.id)", "다음 › goes to the asking job first")
        try require(!since.dots.contains("agent-\(asking.id)") && since.headline == "자리 비운 사이 5개 바뀜",
                    "the node gone to loses its dot and the count drops")
        try require(since.next(placed: { $0 != "box-expiry" }) == "page-\(newPage.id)", "a node not on the canvas is passed over")
        while since.next() != nil {}
        try require(since.isDone && since.dots.isEmpty && since.counts.isEmpty, "every change gone to: chip and dots clear")
        print("PASS: canvas-since-look chip counts and 다음 › order")

        board.markSeen(at(1000))
        try require(CanvasSinceLook.make(board: board, jobs: [finished, asking, added, oldDone, stillRunning], pages: [newPage, oldPage],
                                         pictures: pictures) == nil, "after the look advances nothing shows")
        let fresh = CanvasBoard(name: "새 보드", folder: "", createdAt: start, taskIDs: [finished.id])
        try require(CanvasSinceLook.make(board: fresh, jobs: [finished], pages: [], pictures: [:]) == nil, "a new board's first look shows nothing")
        print("PASS: canvas-since-look nothing shows on a new board or after the look advances")

        let second = Date(timeIntervalSince1970: 1_800_001_000)
        let seenJob = job(.codex, "본 작업", .completed, created: 900, updated: 900)
        var saved = CanvasBoard(name: "같은 초", folder: "", createdAt: start, taskIDs: [seenJob.id])
        var sameSecond = seenJob
        sameSecond.updatedAt = second.addingTimeInterval(0.2)
        saved.markSeen(second.addingTimeInterval(0.8))
        try store.save(saved)
        guard let reread = store.load(saved.id) else { throw CheckError.failed("the board with a look does not read back") }
        try require(CanvasSinceLook.make(board: reread, jobs: [sameSecond], pages: [], pictures: [:]) == nil,
                    "work seen earlier in the same second is not changed after the board is read back")
        print("PASS: canvas-since-look a look saved and read back keeps work seen in the same second as seen")

        let group = UUID(), turn = UUID()
        var entries: [TaskRecord] = []
        for (slot, kind) in [TaskKind.codex, .claude].enumerated() {
            var entry = job(kind, "비교 \(slot)", .completed, created: 900, updated: 1500)
            entry.dispatchedBy = turn
            entry.compare = CompareMark(group: group, slot: slot, size: 2, question: "어느 쪽이 빨라?") // copy:fixture
            entries.append(entry)
        }
        let compareChanges = CanvasSinceLook.changes(since: at(1000), jobs: entries, pages: [], boxes: [], seenBoxes: [], pictures: [:])
        try require(Set(compareChanges.map(\.nodeID)) == Set(entries.map { "answer-\($0.id)" }),
                    "compare entries change on their answer nodes (\(compareChanges.map(\.nodeID)))")
        print("PASS: canvas-since-look compare answers carry their own dots")
    }
}
