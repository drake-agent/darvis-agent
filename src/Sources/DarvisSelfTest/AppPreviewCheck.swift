import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor
func appPreviewCheck() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-app-preview-\(UUID())", isDirectory: true)
    let folder = root.appendingPathComponent("task", isDirectory: true)
    let outside = root.appendingPathComponent("out", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    try fm.createDirectory(at: folder.appendingPathComponent("site"), withIntermediateDirectories: true)
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    try Data("<h1>가계부</h1>".utf8).write(to: folder.appendingPathComponent("site/index.html"))
    try Data("notes".utf8).write(to: folder.appendingPathComponent("notes.txt"))
    try Data("<h1>밖</h1>".utf8).write(to: outside.appendingPathComponent("x.html"))
    try fm.createSymbolicLink(at: folder.appendingPathComponent("out.html"), withDestinationURL: outside.appendingPathComponent("x.html"))
    try Data("<h1>밖</h1>".utf8).write(to: root.appendingPathComponent("x.html"))
    let path = folder.path
    func read(_ target: String) -> URL? { AppPreview.read("만들었어요.\nDARVIS-PREVIEW: \(target)\n", folder: path) }

    let site = read("site/index.html")
    try require(site?.isFileURL == true && site?.path == folder.appendingPathComponent("site/index.html").resolvingSymlinksInPath().path,
                "a relative .html path inside the task folder is the preview")
    for target in ["../x.html", "/etc/x.html", "out.html", "notes.txt", "site/../../x.html"] {
        try require(read(target) == nil, "\(target) is refused")
    }
    try require(read("http://localhost:5180")?.absoluteString == "http://localhost:5180", "localhost with a port is the preview")
    try require(read("http://127.0.0.1:3000/x")?.absoluteString == "http://127.0.0.1:3000/x", "127.0.0.1 with a port and path")
    try require(read("http://[::1]:8080")?.absoluteString == "http://[::1]:8080", "[::1] with a port")
    for target in ["https://example.com", "http://192.168.0.2:80", "http://localhost", "file:///tmp/a", "http://me@localhost:5180",
                   "https://localhost:5180", "javascript:alert(1)"] {
        try require(read(target) == nil, "\(target) is refused")
    }
    try require(AppPreview.read("DARVIS-PREVIEW: http://localhost:3000\nDARVIS-PREVIEW: http://localhost:5180", folder: nil)?.port == 5180,
                "two lines: the last")
    try require(AppPreview.read("DARVIS-PREVIEW: http://localhost:3000\nDARVIS-PREVIEW: https://example.com", folder: nil) == nil,
                "two lines, the last one refused: no preview (not the earlier one)")
    try require(AppPreview.read("`DARVIS-PREVIEW: http://localhost:5180`", folder: nil)?.port == 5180, "a line in backticks still counts")

    let since = Date(timeIntervalSince1970: 1_791_440_000)
    var built = TaskRecord(kind: .codex, title: "가계부", prompt: "가계부 만들어줘", target: "Codex", status: .completed,
                           result: "DARVIS-PREVIEW: site/index.html\n작동해요.", createdAt: since.addingTimeInterval(5))
    built.projectPath = path
    let plain = TaskRecord(kind: .claude, title: "README", prompt: "README 고쳐줘", target: "Claude Code", status: .running,
                           createdAt: since.addingTimeInterval(8))
    var older = TaskRecord(kind: .codex, title: "옛 앱", prompt: "x", target: "Codex", status: .completed,
                           result: "DARVIS-PREVIEW: http://localhost:4000", createdAt: since.addingTimeInterval(-60))
    older.projectPath = path
    var running = TaskRecord(kind: .claude, title: "대시보드", prompt: "대시보드 만들어줘", target: "Claude Code", status: .running,
                             createdAt: since.addingTimeInterval(12))
    running.narration = "DARVIS-PREVIEW: http://localhost:5180"
    let tasks = [older, built, plain, running]
    #if os(macOS)
    let frames = CallCanvasAppFrame.frames(in: tasks, since: since)
    try require(frames.map(\.id) == [built.id, running.id], "one frame per job of the call that named a preview, oldest first")
    let agents = CallCanvasAgent.agents(in: tasks, since: since)
    let tops = CanvasLayout.agentRows(agents, top: 32).tops
    let places = CallCanvasAppFrame.places(frames, tops: tops, column: 600, pagesShown: false)
    for frame in frames {
        guard let top = tops[frame.id], let place = places[frame.id] else { throw PanelCheckFailure("no place") }
        try require(place.x >= 600 + 300 && place.y >= top, "the frame stands right of its agent node, from its row down")
    }
    if let first = places[built.id], let second = places[running.id] {
        try require(second.y >= first.y + 420, "two frames do not overlap")
    }
    var moved = running
    moved.narration = "이제 합계를 확인할게요."
    let remembered = CallCanvasAppFrame.frames(in: [built, moved], since: since, seen: [running.id: URL(string: "http://localhost:5180")!])
    try require(remembered.map(\.id) == [built.id, running.id], "a preview seen earlier in the call keeps its frame")
    try require(CallCanvasAppFrame.frames(in: [built, moved], since: since).map(\.id) == [built.id], "nothing seen: no frame")
    let withPages = CallCanvasAppFrame.places(frames, tops: tops, column: 600, pagesShown: true)
    try require((withPages[built.id]?.x ?? 0) > (places[built.id]?.x ?? 0), "with pages beside the agents, frames stand right of them")
    #endif

    var noted = built
    noted.narration = "작동해요. 합계가 맞아요"
    try require(AppPreview.note(noted) == "작동해요. 합계가 맞아요", "the narration's first line is the note")
    noted.narration = ""
    try require(AppPreview.note(noted) == "작동해요.", "empty narration: the reply's first line, the preview line skipped")
    noted.narration = String(repeating: "가", count: 300)
    try require(AppPreview.note(noted)?.count == AppPreview.noteLimit, "a 300-character line is cut to 120")

    #if os(macOS)
    try require(CallCanvasAppFrame.frames(in: [built], since: since).first?.review == nil, "no review: no review line")
    var reviewed = built
    reviewed.crossReview = CrossReviewState(state: .clean)
    let clean = CallCanvasAppFrame.frames(in: [reviewed], since: since).first
    try require(clean?.review != nil && clean?.reviewFindings == false, "a clean review: its line, not in the attention colour")
    reviewed.crossReview = CrossReviewState(state: .findings)
    let found = CallCanvasAppFrame.frames(in: [reviewed], since: since).first
    try require(found?.review == CrossReview.shownLine(reviewed) && found?.reviewFindings == true, "findings: the line in the attention colour")
    #endif

    var phone = built
    phone.narration = "DARVIS-PREVIEW: site/index.html"
    phone.messages = [ConversationMessage(role: .assistant, text: "DARVIS-PREVIEW: http://localhost:5180\n작동해요.")]
    let copy = PhoneTaskFilter.record(phone)
    let shown = [copy.result, copy.narration] + copy.messages.map { Optional($0.text) }
    try require(!shown.contains { $0?.contains("DARVIS-PREVIEW") == true }, "the phone copy has no preview line")
    try require(copy.result?.contains("작동해요.") == true, "the rest of the reply still reaches the phone")

    try require(CrossReview.verdict("본 것 요약\nREVIEW: findings\nDARVIS-PREVIEW: http://localhost:5180") == .findings,
                "a preview line after the verdict does not hide it")
    try require(AgentOutcome.instruction.contains("DARVIS-PREVIEW:"), "the agents are told how to name a preview")
    print("app-preview ok")
}

struct PanelCheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
