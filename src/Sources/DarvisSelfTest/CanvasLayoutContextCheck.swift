import Foundation
import CoreGraphics
import DarvisCore
import DarvisUI

extension SelfTest {
    static func canvasLayoutContextCheck() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func node(_ id: String, _ kind: CanvasNodeKind, _ title: String, line: String? = nil, x: CGFloat, y: CGFloat,
                  changed: TimeInterval? = nil) -> CanvasLayoutContext.Node {
            CanvasLayoutContext.Node(id: id, kind: kind, title: title, line: line, frame: CGRect(x: x, y: y, width: 240, height: 140),
                                     changedAt: changed.map { now.addingTimeInterval(-$0) })
        }
        let draft = node("page-landing", .page, "랜딩 초안 v2", line: "히어로 · 기능 3개 · 다운로드 버튼", x: 90, y: 360)
        let logo = node("page-logo", .page, "로고 안 B", line: "DARVIS 워드마크", x: 90, y: 180, changed: 12 * 60)
        let memo = node("turn-memo", .turn, "색은 검정 + 주황 하나만", x: 360, y: 180)
        let job = node("agent-hero", .agent, "히어로 카피", line: "카피 3안 정리 완료", x: 700, y: 360, changed: 5 * 60)
        let oldA = node("page-old-a", .page, "옛 시안 A", line: "보라색 그라디언트", x: 1_900, y: 1_200, changed: 2 * 60)
        let rival = node("page-rival", .page, "경쟁사 캡처", x: 1_900, y: 900)
        let panel = CanvasLayoutContext.Node(id: "work", kind: .work, title: "작업판", frame: CGRect(x: 360, y: 360, width: 200, height: 100))
        let board = [draft, logo, memo, job, oldA, rival, panel]

        guard let context = CanvasLayoutContext.pick(marked: ["page-landing"], nodes: board, now: now) else {
            throw CheckError.failed("a mark on a node on the canvas gives a context")
        }
        try require(context.marked.map(\.node.id) == ["page-landing"], "찍은 것: the marked page")
        try require(context.near.map(\.node.id) == ["page-logo", "turn-memo"],
                    "근처: the logo page and the memo beside it, nearest first (\(context.near.map(\.node.id)))")
        try require(context.recent.map(\.node.id) == ["agent-hero"], "최근 바뀜: the job 5 minutes ago in the wider ring (\(context.recent.map(\.node.id)))")
        try require(!context.sent.contains { $0.node.id == "work" } && !context.left.contains { $0.node.id == "work" }, "the work panel is never content")
        try require(context.left.map(\.node.id) == ["page-rival", "page-old-a"], "뺀 것: the two at the board's edge, nearest first")
        print("PASS: canvas-layout near the mark, recent in the wider ring, the board's edge left out")

        guard let block = context.block(now: now) else { throw CheckError.failed("no block") }
        try require(block.hasPrefix(CanvasLayoutContext.heading), "the block starts with 캔버스 배치")
        try require(block.contains("찍은 것:\n- 페이지 · 랜딩 초안 v2 — 히어로 · 기능 3개 · 다운로드 버튼"), "the marked node: kind, title, one line")
        try require(block.contains("근처:\n- 페이지 · 로고 안 B — DARVIS 워드마크 (40pt)\n- 말 · 색은 검정 + 주황 하나만 (50pt)"), "near nodes with their distance:\n\(block)")
        try require(block.contains("최근 바뀜:\n- 작업 · 히어로 카피 — 카피 3안 정리 완료 (5분 전)"), "the recent job with its age")
        try require(!block.contains("옛 시안") && !block.contains("경쟁사"), "nothing from the edge reaches the job")
        let prompt = CanvasLayoutContext.trailing("이걸로 페이지 만들어\n\n캔버스 표시: page 랜딩 초안 v2", block: block)
        try require(prompt.hasPrefix("이걸로 페이지 만들어\n\n캔버스 표시: page 랜딩 초안 v2\n\n" + CanvasLayoutContext.heading),
                    "the words and the mark line stay first; the block follows")
        let shown = context.panel(now: now)
        try require(shown.rows.map(\.label) == ["찍은 것", "근처", "최근 바뀜", "뺀 것"], "panel rows: 찍은 것 / 근처 / 최근 바뀜 / 뺀 것")
        try require(shown.rows[3].items == "경쟁사 캡처 · 옛 시안 A" && shown.rows[3].leftOut, "뺀 것 lists the edge nodes")
        try require(shown.count == "노드 6개 중 4개 보냄", "the count line (\(shown.count))")
        print("PASS: canvas-layout block: kind + title + one line, the words first, the panel shows what went")

        var crowd = [draft]
        for index in 0..<6 { crowd.append(node("page-n\(index)", .page, "근처 \(index)", x: 90 + CGFloat(index) * 10, y: 520 + CGFloat(index) * 10)) }
        for index in 0..<4 { crowd.append(node("agent-r\(index)", .agent, "최근 \(index)", x: 700 + CGFloat(index) * 20, y: 600, changed: Double(index + 1) * 60)) }
        guard let crowded = CanvasLayoutContext.pick(marked: ["page-landing"], nodes: crowd, now: now) else { throw CheckError.failed("no crowd context") }
        try require(crowded.near.count == CanvasLayoutContext.nearCap && crowded.recent.count == CanvasLayoutContext.recentCap,
                    "at most 3 near and 2 recent (\(crowded.near.count), \(crowded.recent.count))")
        try require(crowded.recent.map(\.node.id) == ["agent-r0", "agent-r1"], "recent: the newest first")
        try require(crowded.left.count == 3 + 2, "the rest are left out and listed")
        let stale = [draft, node("agent-old", .agent, "어제 작업", x: 700, y: 360, changed: 26 * 3600),
                     node("agent-skew", .agent, "시계 어긋남", x: 700, y: 520, changed: -3600)]
        try require(CanvasLayoutContext.pick(marked: ["page-landing"], nodes: stale, now: now)?.recent.isEmpty == true, "old or future changes are not recent")
        guard let two = CanvasLayoutContext.pick(marked: ["page-landing", "page-old-a", "page-landing"], nodes: board, now: now) else {
            throw CheckError.failed("no two-mark context")
        }
        try require(two.marked.map(\.node.id) == ["page-landing", "page-old-a"], "two marks, each once, in drawing order")
        try require(two.near.map(\.node.id).contains("page-rival"), "a node beside the second mark is near too")
        print("PASS: canvas-layout caps: 3 near, 2 recent, newest first, a stale change not counted")

        let long = String(repeating: "가", count: 400)
        let heavy = [node("page-landing", .page, "랜딩 초안 v2", line: long, x: 90, y: 360),
                     node("page-a", .page, "A", line: long, x: 90, y: 180), node("page-b", .page, "B", line: long, x: 360, y: 180),
                     node("page-c", .page, "C", line: long, x: 90, y: 540), node("agent-d", .agent, "D", line: long, x: 700, y: 360, changed: 60)]
        guard let big = CanvasLayoutContext.pick(marked: ["page-landing"], nodes: heavy, now: now), let full = big.block(now: now) else {
            throw CheckError.failed("no heavy block")
        }
        try require(full.utf8.count <= CanvasLayoutContext.blockLimit && full.utf8.count <= CanvasBoardBrief.blockLimit,
                    "the block is at most the brief's 1,500 bytes (\(full.utf8.count))")
        guard let small = big.block(now: now, fitting: CanvasDraft.contextLimit) else { throw CheckError.failed("no draft block") }
        try require(small.utf8.count <= CanvasDraft.contextLimit && small.contains("찍은 것:") && !small.contains("최근 바뀜:"),
                    "a draft's 600-byte block keeps the marked node and drops recent first (\(small.utf8.count))")
        guard let fit = big.fitted(now: now, fitting: CanvasDraft.contextLimit) else { throw CheckError.failed("no fit") }
        try require(fit.block == small && fit.context.sent.count == 1 && fit.context.left.count == 4
                    && fit.context.panel(now: now).count == "노드 5개 중 1개 보냄", "the draft's panel counts only what fit (\(fit.context.panel(now: now).count))")
        try require(big.block(now: now, fitting: 40) == nil, "nothing fits: no block (the line goes as it is)")
        let draftLine = CanvasDraft(words: "이것도 나중에 해야 돼", marks: ["캔버스 표시: page 랜딩 초안 v2"], context: small)
        try require(draftLine.lines.contains("  찍은 것:"), "a draft's card lines carry its layout block, indented")
        print("PASS: canvas-layout byte caps: 1,500 for a job, 600 for a draft, the marked node kept")

        let token = "ghp_" + String(repeating: "a", count: 36)
        let secret = [draft, node("page-env", .page, "배포 메모", line: "토큰 \(token) 써", x: 90, y: 180),
                      node("turn-pw", .turn, "DB 비밀번호: 4821 로 바꿔", x: 360, y: 180)]
        guard let leaky = CanvasLayoutContext.pick(marked: ["page-landing"], nodes: secret, now: now), let scrubbed = leaky.block(now: now) else {
            throw CheckError.failed("no secret block")
        }
        try require(!scrubbed.contains(token) && !scrubbed.contains("4821"), "a planted token and a password never reach the block:\n\(scrubbed)")
        try require(!leaky.panel(now: now).rows.contains { $0.items.contains("4821") }, "nor the panel")
        let body = "MC4CAQAwBQYDK2VwBCIEIGx9Qm3vTn5Rk2Lp8Wq4Zt7Yc1Hd6Fj0Bs3Ne5Ua9Kr"
        let armour = String(repeating: "-", count: 5), label = ["PRIVATE", "KEY"].joined(separator: " ")
        let pem = "\(armour)BEGIN \(label)\(armour)\n\(body)\n\(armour)END \(label)\(armour)"
        let keyPage = LivePage(title: "서버 메모", kind: .note, blocks: [LiveBlock(key: "k", content: .markdown(pem))], created: now, updated: now)
        let keyLine = keyPage.canvasPreview(scrub: SecretText.scrub)
        try require(!keyLine.contains(body), "a pasted private key never reaches the page's line (\(keyLine))")
        guard let keyBlock = CanvasLayoutContext.pick(marked: ["page-landing"], nodes: [draft, node("page-key", .page, "서버 메모", line: keyLine, x: 90, y: 180)],
                                                      now: now)?.block(now: now) else { throw CheckError.failed("no key block") }
        try require(!keyBlock.contains(body), "nor the block")
        print("PASS: canvas-layout secrets scrubbed the way the board brief scrubs")

        let fake = ["sk", "live", "Qz7Rw2", "Mn8Kp4Tx"].joined(separator: "")
        let deployPage = LivePage(title: "배포 메모", kind: .note, blocks: [LiveBlock(key: "d", content: .markdown("kubectl --token \(fake) get pods"))],
                                  created: now, updated: now)
        let deployLine = deployPage.canvasPreview(scrub: CanvasLayoutContext.scrub)
        let password = ["Demo", "Pass", "47", "xy"].joined(separator: "")
        let flagged = [draft, node("page-deploy", .page, "배포 메모", line: deployLine, x: 90, y: 180),
                       node("agent-db", .agent, "DB 접속", line: "psql 연결함 --password=\(password)", x: 360, y: 180),
                       node("box-cli", .box, "docker login '--password' \(password)", x: 90, y: 540)]
        guard let flagContext = CanvasLayoutContext.pick(marked: ["page-landing"], nodes: flagged, now: now),
              let flagBlock = flagContext.block(now: now) else {
            throw CheckError.failed("a credential flag beside the mark: the block is still sent")
        }
        try require(!flagBlock.contains(fake) && !flagBlock.contains(password), "no value after a credential flag reaches the block:\n\(flagBlock)")
        try require(flagBlock.contains("--token " + SecretText.mark), "the page's 근처 line keeps the flag, the value is the mark:\n\(flagBlock)")
        try require(flagBlock.contains("--password=" + SecretText.mark), "the job's result line keeps the flag, the value is the mark:\n\(flagBlock)")
        try require(flagBlock.contains("근처:\n") && flagBlock.contains("- 페이지 · 배포 메모 — kubectl --token \(SecretText.mark) (40pt)"),
                    "the rest of the layout still rides the line:\n\(flagBlock)")
        let flagPanel = flagContext.panel(now: now)
        try require(!flagPanel.rows.contains { $0.items.contains(password) || $0.items.contains(fake) }, "nor the panel rows (\(flagPanel.rows))")
        guard let titleBlock = CanvasLayoutContext.pick(marked: ["box-cli"], nodes: flagged, now: now)?.block(now: now) else {
            throw CheckError.failed("a flagged title on the marked node: the block is still sent")
        }
        try require(!titleBlock.contains(password) && titleBlock.contains("찍은 것:\n- 구조도 칸 · docker login"), "a marked title's value is cut:\n\(titleBlock)")
        let codePage = LivePage(title: "배포 메모", kind: .note, blocks: [LiveBlock(key: "c", content: .markdown("kubectl `--token` `\(fake)` get pods"))],
                                created: now, updated: now)
        let codeLine = codePage.canvasPreview(scrub: CanvasLayoutContext.scrub)
        try require(!codeLine.contains(fake) && codeLine.contains("--token " + SecretText.mark), "a flag in inline code is cut too (\(codeLine))")
        print("PASS: canvas-layout a value after a credential flag (--token, --password=, quoted flag) never reaches the block or the panel")

        let spanPage = LivePage(title: "배포 메모", kind: .note,
                                blocks: [LiveBlock(key: "s", content: .markdown("`kubectl --token` `\(fake)` get pods"))], created: now, updated: now)
        let spanLine = spanPage.canvasPreview(scrub: CanvasLayoutContext.scrub)
        let spanned = [draft, node("page-span", .page, "배포 메모", line: spanLine, x: 90, y: 180),
                       node("box-span", .box, "`--password` `\(password)`", line: "`docker login --password` `\(password)` ok", x: 360, y: 180)]
        guard let spanContext = CanvasLayoutContext.pick(marked: ["page-landing"], nodes: spanned, now: now),
              let spanBlock = spanContext.block(now: now) else {
            throw CheckError.failed("a flag in an inline code span beside the mark: the block is still sent")
        }
        try require(spanContext.near.map(\.node.id) == ["page-span", "box-span"], "both planted nodes ride 근처 (\(spanContext.near.map(\.node.id)))")
        try require(!spanBlock.contains(fake) && !spanBlock.contains(password), "no value split from its flag by backticks reaches the block:\n\(spanBlock)")
        try require(spanBlock.contains("--token " + SecretText.mark) && spanBlock.contains("--password " + SecretText.mark),
                    "the flags stay, each value is the mark:\n\(spanBlock)")
        let spanPanel = spanContext.panel(now: now)
        try require(spanPanel.rows.contains { $0.items.contains("--password") }, "the panel lists the flagged title (\(spanPanel.rows))")
        try require(!spanPanel.rows.contains { $0.items.contains(password) || $0.items.contains(fake) }, "nor the panel rows (\(spanPanel.rows))")
        for flag in ["--token", "--password", "--PASSWORD"] {
            for value in [fake, password] {
                let shapes = ["`kubectl \(flag)` `\(value)`", "`\(flag)` `\(value)`", "\(flag) `\(value)`", "``kubectl \(flag)`` ``\(value)``",
                              "`kubectl \(flag)`\t `\(value)` get pods", "`kubectl \(flag)``\(value)`",
                              "`kubectl \(flag)`\u{00A0}`\(value)` get pods", "`kubectl \(flag)`\u{2003}\u{00A0}`\(value)`", "\(flag)\u{00A0}\(value)"]
                for (index, shape) in shapes.enumerated() {
                    let cut = CanvasLayoutContext.scrub(shape)
                    try require(!cut.contains(value) && cut.contains(flag + " " + SecretText.mark), "\(flag) inline-code shape \(index + 1) is cut")
                }
            }
        }
        try require(CanvasLayoutContext.scrub("`kubectl --verbose` `pods`") == "`kubectl --verbose` `pods`", "a plain flag in inline code is left as it is")
        try require(CanvasLayoutContext.scrub("`kubectl --token`") == "`kubectl --token`", "a flag with no value after it is left as it is")
        try require(CanvasLayoutContext.scrub("`kubectl --token-file` `a.txt`") == "`kubectl --token-file` `a.txt`", "a longer flag name is not a credential flag")
        print("PASS: canvas-layout a value split from its flag by inline-code backticks never reaches the block or the panel")

        try require(CanvasLayoutContext.pick(marked: [], nodes: board, now: now) == nil, "no mark: no context")
        try require(CanvasLayoutContext.pick(marked: ["page-gone"], nodes: board, now: now) == nil, "a mark on no node here: no context")
        try require(CanvasLayoutContext.trailing("버튼 더 크게", block: nil) == "버튼 더 크게", "no block: the text as it is")
        try require(CanvasLineRoute.decide("버튼 더 크게", marks: [], liveNodes: Set(board.map(\.id)), liveJobs: [:]) == .unchanged("버튼 더 크게"),
                    "an unmarked line keeps today's route")
        try require(CanvasDraft(words: "나중에 해").lines == ["- 나중에 해"], "an unmarked draft's lines are as before")
        print("PASS: canvas-layout a line with no pen mark is unchanged")
    }
}
