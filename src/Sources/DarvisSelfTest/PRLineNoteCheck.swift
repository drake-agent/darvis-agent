import Foundation
import DarvisCore
import DarvisHost
import DarvisUI

@MainActor func prLineNoteCheck() async throws {
    try prLineParseCheck()
    try prLineResolveCheck()
    try prLineRouteCheck()
    try await prLineLocateCheck()
    try await prLineCommentCheck()
    try await prLineViewModelCheck()
    print("PR_LINE_NOTE_OK")
}

private let lineRepo = TaskPRFollow.Target(repo: "example-org/darvis", number: 513)
private let filesURL = "https://github.com/example-org/darvis/pull/513/files"
private let pathA = "src/Sources/DarvisCore/SteerNote.swift"
private let pathB = "chrome-extension/prline.js"
private func anchorOf(_ path: String, _ side: String, _ line: Int) -> String { "diff-\(PRLineNote.pathHash(path))\(side)\(line)" }

private func prLineParseCheck() throws {
    let page = PRLineNote.diffPage(filesURL + "#" + anchorOf(pathA, "R", 34))
    try require(page?.target == lineRepo && page?.fragment == anchorOf(pathA, "R", 34), "PR files URL: repo lowercased, number, fragment")
    try require(PRLineNote.diffPage("https://github.com/o/r/pull/7/changes")?.target == .init(repo: "o/r", number: 7), "the new /changes view counts")
    for other in ["https://github.com/o/r/pull/7", "https://github.com/o/r/pull/7/commits", "https://github.com/o/r/pull/7/files/abc123",
                  "http://github.com/o/r/pull/7/files", "https://gitlab.com/o/r/pull/7/files", "https://github.com/o/r/issues/7/files",
                  "https://user@github.com/o/r/pull/7/files", "https://github.com/o/r/pull/0/files", "not a url"] {
        try require(PRLineNote.diffPage(other) == nil, "not a PR diff page: \(other)")
    }
    try require(PRLineNote.pathHash("a") == "ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb", "SHA-256 of the path")
    try require(PRLineNote.anchor(anchorOf(pathA, "R", 34)) == .one(hash: PRLineNote.pathHash(pathA), side: .new, line: 34), "R anchor: new side")
    try require(PRLineNote.anchor("#" + anchorOf(pathA, "L", 9)) == .one(hash: PRLineNote.pathHash(pathA), side: .old, line: 9), "L anchor: old side")
    try require(PRLineNote.anchor(anchorOf(pathA, "R", 3) + "-R7") == .range, "a range is a range")
    for bad in ["diff-abc R3", "diff-\(PRLineNote.pathHash(pathA))X3", "diff-\(PRLineNote.pathHash(pathA))R0", "issuecomment-12", ""] {
        try require(PRLineNote.anchor(bad) == nil, "not an anchor: \(bad)")
    }
}

private func prLineResolveCheck() throws {
    let line = PRLineNote.Line(target: lineRepo, path: pathA, line: 34, side: .new)
    func read(row: [String] = [], pointer: String? = nil, paths: [String] = [pathA, pathB], fragment: String? = nil) -> PRLineNote.PageRead {
        .init(url: filesURL + (fragment.map { "#" + $0 } ?? ""), row: row, pointer: pointer, paths: paths)
    }
    try require(PRLineNote.resolve(read(row: [anchorOf(pathA, "L", 30), anchorOf(pathA, "R", 34)], pointer: anchorOf(pathA, "R", 34))) == .line(line),
                "the cell under the pointer decides")
    try require(PRLineNote.resolve(read(row: [anchorOf(pathA, "L", 30), anchorOf(pathA, "R", 34)])) == .line(line),
                "an unchanged line's old and new pair is the new line")
    try require(PRLineNote.resolve(read(row: [anchorOf(pathA, "L", 30)])) == .line(.init(target: lineRepo, path: pathA, line: 30, side: .old)),
                "a deleted line is the old side")
    try require(PRLineNote.resolve(read(fragment: anchorOf(pathB, "R", 5))) == .line(.init(target: lineRepo, path: pathB, line: 5, side: .new)),
                "no row under the pointer: the clicked line in the address")
    try require(PRLineNote.resolve(read()) == .unresolved(lineRepo, PRLineNote.noLine), "nothing pointed and nothing clicked: refused")
    try require(PRLineNote.resolve(read(row: [anchorOf(pathA, "R", 34), anchorOf(pathB, "R", 2)])) == .unresolved(lineRepo, PRLineNote.noLine),
                "two files in one row: refused")
    try require(PRLineNote.resolve(read(row: [anchorOf(pathA, "R", 34), anchorOf(pathA, "R", 35)])) == .unresolved(lineRepo, PRLineNote.noLine),
                "two new lines in one row: refused")
    try require(PRLineNote.resolve(read(fragment: anchorOf(pathA, "R", 3) + "-R7")) == .unresolved(lineRepo, PRLineNote.rangeRefused),
                "a selected range: refused")
    try require(PRLineNote.resolve(read(row: [anchorOf("other/file.swift", "R", 3)])) == .unresolved(lineRepo, PRLineNote.unknownFile),
                "an anchor whose file the page did not name: refused")
    try require(PRLineNote.needsPaths(.unresolved(lineRepo, PRLineNote.unknownFile)) && !PRLineNote.needsPaths(.unresolved(lineRepo, PRLineNote.noLine)),
                "only an unknown file is worth gh's file list")
    try require(PRLineNote.resolve(read(row: [anchorOf("other/file.swift", "R", 3)]), extraPaths: ["other/file.swift"])
                == .line(.init(target: lineRepo, path: "other/file.swift", line: 3, side: .new)), "gh's file list resolves it")
    let tick = "a`b.swift"
    try require(PRLineNote.resolve(read(row: [anchorOf(tick, "R", 1)], paths: [tick])) == .unresolved(lineRepo, PRLineNote.badPath),
                "a path that would break the note: refused")
    try require(PRLineNote.resolve(.init(url: "https://github.com/o/r/pull/7", row: [anchorOf(pathA, "R", 1)], paths: [pathA])) == nil,
                "the conversation tab is not a diff: the point-ask goes on")
    try require(PRLineNote.resolve(.init(url: nil)) == nil, "no address: not a diff")
    try require(PRLineNote.resolve(.init(url: filesURL, row: [anchorOf(pathA, "L", 7)], pointed: true, paths: [pathA]))
                == .unresolved(lineRepo, PRLineNote.noLine), "pointed at a side with no line: refused")
    try require(PRLineNote.diffPage("https://github.com/example-org/.github/pull/1/files")?.target == .init(repo: "example-org/.github", number: 1),
                "a .github repo's PR counts")
    try require(PRLineNote.diffPage("https://github.com/o/../pull/1/files") == nil && PRLineNote.diffPage("https://github.com/-o/r/pull/1/files") == nil,
                "bad names refused")
    try require(PRLineNote.note(line, words: "이 이름 바꿔 줘") == "`\(pathA):34` (new) — 이 이름 바꿔 줘 · example-org/darvis PR #513",
                "note: `path:line` (side) — words · PR")
    try require(PRLineNote.words("이거 [이미지 1] 지워 줘\n") == "이거 지워 줘" && PRLineNote.words("[이미지 1]") == nil, "words: markers out, one line")
    let long = PRLineNote.note(line, words: String(repeating: "가", count: 2_000))
    try require(long.utf8.count <= SteerNote.maxBytes && long.hasSuffix(" · example-org/darvis PR #513") && (try? SteerNote.cleaned(long)) != nil,
                "a long note fits a 한마디 and keeps its PR")
}

private func workerTask(_ title: String, prompt: String, status: TaskStatus, thread: String, pendingInput: Bool = false) -> TaskRecord {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var task = TaskRecord(kind: .codex, title: title, prompt: prompt, target: "codex", projectPath: "/w/darvis", status: status,
                          createdAt: start, updatedAt: start, threadID: thread)
    if pendingInput { task.status = .awaitingInput }
    return task
}

@MainActor private func prLineRouteCheck() throws {
    let prompt = "PR https://github.com/example-org/darvis/pull/513 리뷰 고쳐"
    let running = workerTask("고치기", prompt: prompt, status: .running, thread: "t-1")
    var follows = TaskPRFollow.follows(tasks: [running])
    try require(PRLineNote.route(lineRepo, follows: follows, tasks: [running]) == .worker(running.id, afterDone: false),
                "the worker that follows the PR gets a 한마디")
    let waiting = workerTask("고치기", prompt: prompt, status: .running, thread: "t-1", pendingInput: true)
    follows = TaskPRFollow.follows(tasks: [waiting])
    try require(PRLineNote.route(lineRepo, follows: follows, tasks: [waiting]) == .worker(waiting.id, afterDone: true),
                "a worker waiting on a question gets it as 끝나고 하기")
    let other = workerTask("다른 일", prompt: "https://github.com/o/r/pull/1", status: .running, thread: "t-2")
    follows = TaskPRFollow.follows(tasks: [other])
    try require(PRLineNote.route(lineRepo, follows: follows, tasks: [other]) == .none, "nobody follows this PR: no worker")
    let second = workerTask("또 고치기", prompt: prompt, status: .running, thread: "t-3")
    follows = TaskPRFollow.follows(tasks: [running, second])
    try require(PRLineNote.route(lineRepo, follows: follows, tasks: [running, second]) == .shared, "two workers on one PR: neither")
    let done = workerTask("고치기", prompt: prompt, status: .completed, thread: "t-1")
    try require(PRLineNote.route(lineRepo, follows: TaskPRFollow.follows(tasks: [done]), tasks: [done]) == .none, "a finished worker gets nothing")
    let watch = TaskPRFollowWatch(run: { _, _ in (1, "") })
    watch.tasks = { [running] }
    try require(watch.route(lineRepo) == .worker(running.id, afterDone: false), "the watch's route needs no poll")
}

private final class LineFakeGH: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [[String]] = []
    var status: Int32 = 0
    var calls: [[String]] { lock.withLock { _calls } }
    var run: ChildProcess.Run {
        { [self] command, _ in
            lock.withLock {
                _calls.append(command.arguments)
                if command.arguments.first == "pr" {
                    return (0, #"{"headRefOid":"0123456789abcdef0123456789abcdef01234567","files":[{"path":"other/file.swift"},{"path":"\#(pathA)"}]}"#)
                }
                return (status, "{}")
            }
        }
    }
}

@MainActor private func prLineLocateCheck() async throws {
    let gh = LineFakeGH()
    let bridge = PRLineNote.PageRead(url: filesURL, row: [anchorOf(pathA, "R", 34)], paths: [pathA], head: pointedHead)
    let ax = PRLineNote.PageRead(url: filesURL, row: [anchorOf(pathA, "R", 40)], paths: [pathA])
    var asked = 0
    let files: (TaskPRFollow.Target) async -> [String]? = { target in asked += 1; return await PRLineLocate.view(target, gh: "/fake/gh", run: gh.run)?.paths }
    var result = await PRLineLocate.locate(bridge: bridge, ax: .init(url: filesURL, row: [anchorOf(pathA, "R", 34)]), files: files)
    try require(result == .line(.init(target: lineRepo, path: pathA, line: 34, side: .new, head: pointedHead)) && asked == 0,
                "both reads agree: the line, with the commit the page showed; no gh read needed")
    result = await PRLineLocate.locate(bridge: bridge, ax: ax, files: files)
    try require(result == .unresolved(lineRepo, PRLineNote.pageChanged), "two rows on different lines: refused")
    result = await PRLineLocate.locate(bridge: .init(url: filesURL + "#" + anchorOf(pathA, "R", 34), paths: [pathA]),
                                       ax: .init(url: filesURL + "#" + anchorOf(pathA, "R", 40)), files: files)
    try require(result == .unresolved(lineRepo, PRLineNote.pageChanged), "two addresses on different lines: refused")
    result = await PRLineLocate.locate(bridge: .init(url: filesURL, changed: true), ax: nil, files: files)
    try require(result == .unresolved(lineRepo, PRLineNote.pageChanged), "a page that changed under the read: said, never a plain ask")
    result = await PRLineLocate.locate(bridge: .init(url: ""), ax: ax, files: files)
    try require(result == .line(.init(target: lineRepo, path: pathA, line: 40, side: .new)), "no bridge page: Accessibility's read, no commit")
    result = await PRLineLocate.locate(bridge: nil, ax: .init(url: filesURL + "#" + anchorOf("other/file.swift", "L", 8)), files: files)
    try require(result == .line(.init(target: lineRepo, path: "other/file.swift", line: 8, side: .old)) && asked == 1,
                "a file only gh lists: one read of the PR's files")
    try require(gh.calls.last == ["pr", "view", "--repo", "example-org/darvis", "--json", "headRefOid,files", "--", "513"], "gh pr view by number")
    result = await PRLineLocate.locate(bridge: nil, ax: nil, files: files)
    try require(result == nil, "nothing read: not a diff")
    result = await PRLineLocate.locate(bridge: .init(url: "https://github.com/o/b/pull/8/files", row: [anchorOf(pathA, "R", 99)], paths: [pathA]),
                                       ax: ax, files: files)
    try require(result == .unresolved(.init(repo: "o/b", number: 8), PRLineNote.pageChanged), "two pages: refused")
    result = await PRLineLocate.locate(bridge: .init(url: filesURL, pointer: anchorOf(pathA, "R", 3), paths: [pathA]),
                                       ax: .init(url: filesURL, pointer: anchorOf(pathA, "R", 4)), files: files)
    try require(result == .unresolved(lineRepo, PRLineNote.pageChanged), "two lines: refused")
    result = await PRLineLocate.locate(bridge: .init(url: "https://github.com/o/r/pull/7"), ax: nil, files: files)
    try require(result == nil, "a PR's other tab: not a diff")
    let callsBefore = gh.calls.count
    result = await PRLineLocate.locate(bridge: .init(url: filesURL, paths: [pathB]),
                                       ax: .init(url: filesURL, row: [anchorOf(pathB, "L", 6)]), files: files)
    try require(result == .line(.init(target: lineRepo, path: pathB, line: 6, side: .old)) && gh.calls.count == callsBefore,
                "the read that saw a row wins, with the other read's file paths")
}

private let pointedHead = "0123456789abcdef0123456789abcdef01234567"

private func prLineCommentCheck() async throws {
    let gh = LineFakeGH()
    let line = PRLineNote.Line(target: lineRepo, path: pathA, line: 34, side: .new, head: pointedHead)
    var failure = await PRLineLocate.postComment(line, words: "이름 바꿔", gh: "/fake/gh", run: gh.run)
    try require(failure == nil, "the comment posts")
    try require(gh.calls.last == ["api", "--method", "POST", "repos/example-org/darvis/pulls/513/comments", "-f", "body=이름 바꿔",
                                  "-f", "commit_id=\(pointedHead)", "-f", "path=\(pathA)",
                                  "-F", "line=34", "-f", "side=RIGHT"], "one inline comment at the pointed head, raw fields")
    let before = gh.calls.count
    failure = await PRLineLocate.postComment(line, words: "token ghp_" + String(repeating: "a", count: 36), gh: "/fake/gh", run: gh.run)
    try require(failure == PRLineNote.secretRefused && gh.calls.count == before, "secret-looking words never leave")
    failure = await PRLineLocate.postComment(line, words: "x", gh: nil, run: gh.run)
    try require(failure == PRLineLocate.ghMissing, "no gh: said")
    var older = line
    older.head = "fedcba9876543210fedcba9876543210fedcba98"
    failure = await PRLineLocate.postComment(older, words: "x", gh: "/fake/gh", run: gh.run)
    try require(failure == nil && gh.calls.last?.contains("commit_id=fedcba9876543210fedcba9876543210fedcba98") == true
                && !gh.calls.contains { $0.first == "pr" }, "the page's commit, never a head read later")
    var unknown = line
    unknown.head = nil
    let beforeUnknown = gh.calls.count
    failure = await PRLineLocate.postComment(unknown, words: "x", gh: "/fake/gh", run: gh.run)
    try require(failure == PRLineLocate.headUnknown && gh.calls.count == beforeUnknown, "the page did not say its commit: no comment")
    gh.status = 1
    failure = await PRLineLocate.postComment(line, words: "x", gh: "/fake/gh", run: gh.run)
    try require(failure == PRLineNote.postUnknown, "a failed POST is unknown, not refused")
    try await prLineSendLogCheck()
}

private func prLineSendLogCheck() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-pr-comments-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent(PRCommentSendLog.fileName)
    let gh = LineFakeGH()
    let line = PRLineNote.Line(target: lineRepo, path: pathA, line: 34, side: .new, head: pointedHead)
    let log = PRCommentSendLog(directory: folder)
    var failure = await PRLineLocate.postComment(line, words: "이름 바꿔 주세요", gh: "/fake/gh", run: gh.run, log: log)
    let text = String(data: try Data(contentsOf: file), encoding: .utf8) ?? ""
    try require(failure == nil && log.all.map(\.state) == [.posted] && log.all.first?.digest == PRCommentSendLog.digest("이름 바꿔 주세요")
                && !text.contains("이름 바꿔") && log.all.first?.head == pointedHead && log.all.first?.line == 34,
                "CL1 a posted comment leaves a posted record (PR, line, commit, digest) without its words")
    gh.status = 1
    failure = await PRLineLocate.postComment(line, words: "테스트 추가", gh: "/fake/gh", run: gh.run, log: log)
    try require(failure == PRLineNote.postUnknown && log.all.last?.state == .unknown, "CL2 a failed POST is stored as unknown")
    gh.status = 0
    let reopened = PRCommentSendLog(directory: folder)
    let calls = gh.calls.count
    failure = await PRLineLocate.postComment(line, words: "테스트 추가", gh: "/fake/gh", run: gh.run, log: reopened)
    try require(failure == PRLineNote.postUnknown && gh.calls.count == calls, "CL3 after a relaunch an unknown comment is never posted again")
    failure = await PRLineLocate.postComment(line, words: "다른 말", gh: "/fake/gh", run: gh.run, log: reopened)
    try require(failure == nil && gh.calls.count == calls + 1, "CL4 other words on the line still post")
    _ = try reopened.begin(line, head: pointedHead, words: "중간에 꺼짐")
    try require(PRCommentSendLog(directory: folder).all.last?.state == .unknown, "CL5 a POST cut off by a stop reads as unknown")
    let locked = folder.appendingPathComponent("locked")
    let blocked = PRCommentSendLog(directory: locked)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
    let before = gh.calls.count
    failure = await PRLineLocate.postComment(line, words: "기록 없이", gh: "/fake/gh", run: gh.run, log: blocked)
    try require(failure == PRLineLocate.recordFailed && gh.calls.count == before, "CL6 a send record that cannot be written stops the POST")
}

@MainActor private func prLineViewModelCheck() async throws {
    let model = DarvisViewModel(client: nil)
    let line = PRLineNote.Line(target: lineRepo, path: pathA, line: 34, side: .new)
    var posted: [(PRLineNote.Line, String)] = []
    model.prLineRoute = { _ in .none }
    model.postPRLineComment = { line, words in posted.append((line, words)); return nil }
    var opened = 0
    model.onPRLineOffer = { opened += 1 }
    let refused = model.offerPRLine(PointingOutcome(text: "이거 고쳐", attachments: [], prLine: .unresolved(lineRepo, PRLineNote.noLine)), words: "이거 고쳐")
    try require(refused && model.prLineOffer == nil && model.errorMessage?.hasPrefix(PRLineNote.noLine) == true && model.draft.contains("이거 고쳐"),
                "unresolved: said, words stay in the composer, nothing sent")
    model.draft = ""; model.errorMessage = nil
    try require(!model.offerPRLine(PointingOutcome(text: "뭐야", attachments: []), words: "뭐야"), "not a PR diff: a normal point-ask")
    try require(model.offerPRLine(PointingOutcome(text: "이름 바꿔", attachments: [], prLine: .line(line)), words: "이름 바꿔"),
                "a line: a card instead of an ask")
    try require(model.prLineOffer?.note == "`\(pathA):34` (new) — 이름 바꿔 · example-org/darvis PR #513" && opened == 1 && posted.isEmpty,
                "the card holds the note; nothing posted on its own")
    try require(model.prLineDestination(model.prLineOffer!) == .none, "no owner: the comment is offered")
    let first = model.prLineOffer!.id
    _ = model.offerPRLine(PointingOutcome(text: "이름 바꿔", attachments: [], prLine: .line(line)), words: "이름 바꿔")
    model.commentPRLine(first)
    try require(posted.isEmpty && model.prLineOffer?.working == false, "a stale card's tap posts nothing")
    model.commentPRLine(model.prLineOffer!.id)
    for _ in 0..<50 where model.prLineOffer != nil { try await Task.sleep(for: .milliseconds(10)) }
    try require(posted.count == 1 && posted[0].1 == "이름 바꿔" && posted[0].0 == line && model.prLineOffer == nil, "the tap posts once")
    _ = model.offerPRLine(PointingOutcome(text: "x", attachments: [], prLine: .line(line)), words: "ghp_" + String(repeating: "b", count: 36))
    model.commentPRLine(model.prLineOffer!.id)
    try require(posted.count == 1 && model.prLineOffer?.problem == PRLineNote.secretRefused, "secret-looking words are refused on the card")
    model.dismissPRLine(model.prLineOffer!.id)
    try require(model.prLineOffer == nil && posted.count == 1, "취소 sends nothing")
    let worker = workerTask("고치기", prompt: "https://github.com/example-org/darvis/pull/513", status: .running, thread: "t-9")
    model.prLineRoute = { _ in .worker(worker.id, afterDone: false) }
    _ = model.offerPRLine(PointingOutcome(text: "이름 바꿔", attachments: [], prLine: .line(line)), words: "이름 바꿔")
    model.sendPRLine(model.prLineOffer!.id)
    try require(model.prLineOffer != nil && posted.count == 1, "a worker route never posts a comment")
    model.dismissPRLine(model.prLineOffer!.id)
    model.prLineRoute = { _ in .none }
    var release: CheckedContinuation<Void, Never>?
    model.postPRLineComment = { _, _ in await withCheckedContinuation { release = $0 }; return PRLineNote.postUnknown }
    _ = model.offerPRLine(PointingOutcome(text: "x", attachments: [], prLine: .line(line)), words: "이름 바꿔")
    let locked = model.prLineOffer!.id
    model.commentPRLine(locked)
    for _ in 0..<50 where release == nil { try await Task.sleep(for: .milliseconds(10)) }
    release?.resume()
    for _ in 0..<50 where model.prLineOffer?.working == true { try await Task.sleep(for: .milliseconds(10)) }
    try require(model.prLineOffer?.commentLocked == true && model.prLineOffer?.problem == PRLineNote.postUnknown, "unknown: never offered again")
    var tries = 0
    model.postPRLineComment = { _, _ in tries += 1; return nil }
    model.commentPRLine(locked)
    try require(tries == 0, "a locked card does not post again")
    model.postPRLineComment = { _, _ in try? await Task.sleep(for: .seconds(30)); return nil }
    _ = model.offerPRLine(PointingOutcome(text: "x", attachments: [], prLine: .line(line)), words: "이름 바꿔")
    model.commentPRLine(model.prLineOffer!.id)
    try require(model.prLineOffer?.working == true, "fixture: a send under way")
    model.dismissPRLine(model.prLineOffer!.id)
    try require(model.prLineOffer == nil, "취소 works while a send is under way")
}
