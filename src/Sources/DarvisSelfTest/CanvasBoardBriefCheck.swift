import Foundation
import DarvisCore

extension SelfTest {
    static func canvasBoardBriefCheck() throws {
        var brief = CanvasBoardBrief()
        for line in ["합계 위에 둬", "색은 파랗게", "B로", "아이콘 더 크게", "글꼴 바꿔"] { brief.note(line, target: nil) }
        brief.note("이거 왜 느려?", target: "agent-2")
        try require(brief.instructions == ["색은 파랗게", "B로", "아이콘 더 크게", "글꼴 바꿔", "이거 왜 느려?"], "six instructions → the last five, newest last")
        try require(brief.decisions.map(\.text) == ["B로"], "\"B로\" → a decision")
        try require(brief.questions.map(\.text) == ["이거 왜 느려?"] && brief.questions.first?.target == "agent-2", "a question line → an open question at its node")
        for line in ["이걸로", "정했어", "2번으로 하자", "A안으로"] { try require(CanvasBoardBrief.settles(line), "settles: \(line)") }
        for line in ["이거 고쳐줘", "B로 바꿔서 다시 만들어 줄 수 있어"] { try require(!CanvasBoardBrief.settles(line), "does not settle: \(line)") }
        brief.answered("agent-1")
        try require(brief.questions.count == 1, "another node's result answers nothing")
        brief.answered("agent-2")
        try require(brief.questions.isEmpty, "the job result on the same node answers the open question")
        brief.note("왜 이렇게 했어?", target: "agent-3")
        brief.note("빨간색으로 바꿔", target: "agent-3")
        try require(brief.questions.isEmpty, "a later line at the same node answers it too")
        print("PASS: canvas-brief lines in: five instructions, decisions, open questions answered by their node")

        var heavy = CanvasBoardBrief()
        heavy.note("B로", target: nil)
        heavy.note("배포 토큰은 ghp_" + String(repeating: "a", count: 36) + " 써", target: nil)
        for index in 0..<5 { heavy.note("긴 지시 \(index) " + String(repeating: "가", count: 130), target: nil) }
        guard let block = heavy.block else { throw CheckError.failed("no block") }
        try require(block.hasPrefix(CanvasBoardBrief.heading) && block.utf8.count <= CanvasBoardBrief.blockLimit, "the block starts with 보드 브리프 and is at most 1,500 bytes (\(block.utf8.count))")
        try require(block.contains("정한 것:\n- B로"), "the decision is in the block")
        try require(!block.contains("ghp_" + String(repeating: "a", count: 36)), "a planted token never reaches the block")
        let job = heavy.leading("버튼 더 크게"), card = heavy.leading("## Context\n…")
        try require(job.hasPrefix(block + "\n\n") && card.hasPrefix(block + "\n\n"), "a job prompt and a card body start with the same block")
        var asked = CanvasBoardBrief()
        asked.note("B로", target: nil)
        asked.note("이거 왜 느려?", target: "agent-2")
        let prompt = asked.leading("새 화면 만들어 줘")
        try require(prompt.hasPrefix("보드 브리프\n정한 것:\n- B로\n남은 질문:\n- 이거 왜 느려?\n최근 지시:\n- B로\n- 이거 왜 느려?\n\n새 화면 만들어 줘"),
                    "the next job's prompt starts with the brief block (decision, question, last instructions)")
        let long = String(repeating: "초안 줄\n", count: 300)
        let fitted = heavy.leading(card: long)
        try require(fitted.utf16.count <= 3_000 && fitted.hasPrefix(CanvasBoardBrief.heading) && fitted.hasSuffix(long),
                    "over the card cap the block shrinks first (\(fitted.utf16.count))")
        let full = String(repeating: "가", count: 3_000)
        try require(heavy.leading(card: full) == full, "a body over the cap by itself stays as it is (the board refuses it, drafts stay)")
        try require(CanvasBoardBrief.withoutBlock(heavy.leading("버튼 더 크게")) == "버튼 더 크게" && CanvasBoardBrief.withoutBlock("버튼") == "버튼",
                    "what is read back is the job's words without the block")
        let trace = CodeTrace.prompt(words: "이거 어디서 나와?", url: URL(string: "http://localhost:5180")!, picture: "[이미지 1]", brief: block)
        try require(trace.hasPrefix(block + "\n\n") && trace.contains("이거 어디서 나와?"), "a code trace's prompt starts with the brief block")
        print("PASS: canvas-brief one capped, scrubbed block starts every job and card body")

        try require(CanvasBoardBrief.asksClear("브리프 비워") && CanvasBoardBrief.asksClear("브리프를 지워 줘") && !CanvasBoardBrief.asksClear("브리프 보여줘"), "브리프 비워 is the clear line")
        try require(!CanvasBoardBrief.asksClear("브리프 지워지지 않게 해 줘"), "asking to keep the brief does not clear it")
        var secret = CanvasBoardBrief()
        secret.note("DB_PASSWORD=4821 로 접속해", target: nil)
        secret.note("비밀번호 0000 넣어", target: nil)
        secret.note("비밀번호는 숫자 4821이야", target: nil)
        secret.note("디자인 토큰 colorBackground를 colorSurface로 이관해", target: nil)
        try require(secret.instructions.last == "디자인 토큰 colorBackground를 colorSurface로 이관해", "a design token's name is kept")
        try require(!secret.instructions.joined().contains("4821") && !secret.instructions.joined().contains("0000"), "a named secret's value never enters the brief")
        asked.clear()
        try require(asked.isEmpty && asked.block == nil && asked.leading("x") == "x", "a cleared brief adds nothing and shows nothing")
        var board = CanvasBoard(name: "가계부", folder: "/p")
        board.brief = heavy
        let decoded = try JSONDecoder().decode(CanvasBoard.self, from: JSONEncoder().encode(board))
        try require(decoded.brief == heavy, "the brief is saved with the board")
        print("PASS: canvas-brief 브리프 비워 clears it; it is saved with the board")
    }
}
