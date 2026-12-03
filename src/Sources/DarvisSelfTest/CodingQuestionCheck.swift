import DarvisCore

extension SelfTest {
    static func codingQuestionCheck() throws {
        let phrases = ["파일 어디서 찾아?", "파일 어디서 찾아", "코드 리뷰가 뭐야", "이 버그 왜 생겨?", "프로젝트 파일 몇 개야",
                       "Where do I find the config file?", "번역해 줘: fix the bug", "테스트가 언제 끝나", "버그 리포트는 누가 써?",
                       "이 코드 어떻게 동작하는지 알아?", "Is the repo public?",
                       "login.swift 조사해 줘", "프로젝트 코드를 수정해 줘", "이 버그 고쳐 줘", "fix the login bug in auth.swift",
                       "이 버그 고쳐 줄래?", "login.swift 조사해 줄 수 있어?", "Can you fix the login bug in auth.swift?",
                       "테스트 파일 추가해 주세요", "코드 리팩터 해 줘.",
                       "로그인 버튼 문구 수정해", "번역 기능 추가해", "이메일 다듬어 줘", "이 문장 수정해 줘: 로그인이 안 돼요", "번역해 줘"]
        for text in phrases {
            let typed = CodingCommand.matches(text)
            let call = AgentWorkIntent.isCodingWork(text, isQuestion: CodingCommand.isQuestion(text))
            try require(typed == call, "typed and call agree on coding (typed \(typed), call \(call)): \(text)")
        }
        for text in ["로그인 버튼 문구 수정해", "번역 기능 추가해"] {
            try require(CodingCommand.matches(text), "coding when typed: \(text)")
            try require(AgentWorkIntent.isCodingWork(text, isQuestion: CodingCommand.isQuestion(text)), "coding in a call: \(text)")
        }
        for text in ["이메일 다듬어 줘", "이 문장 수정해 줘: 로그인이 안 돼요", "번역해 줘"] {
            try require(!CodingCommand.matches(text), "prose work is not coding when typed: \(text)")
            try require(!AgentWorkIntent.isCodingWork(text, isQuestion: CodingCommand.isQuestion(text)), "prose work is not coding in a call: \(text)")
        }
        for text in ["Create a test file", "Update auth.swift"] {
            try require(CodingCommand.matches(text), "coding when typed: \(text)")
            try require(AgentWorkIntent.isCodingWork(text, isQuestion: CodingCommand.isQuestion(text)), "coding in a call: \(text)")
        }
        for text in ["T5 files already there at create → 0 runs", "an ordinary update still matches the file rule",
                     "review R3 a file path reaches the routine unchanged (two spaces kept, long name not cut)"] {
            try require(!CodingCommand.matches(text), "a label is not coding when typed: \(text)")
            try require(!AgentWorkIntent.isCodingWork(text, isQuestion: CodingCommand.isQuestion(text)), "a label is not coding in a call: \(text)")
        }
        let newItemTable: [(String, coding: Bool, fast: FastIntent?)] = [
            ("크롬 새 탭 만들어 줘", false, .newItem(.chrome, .tab)),
            ("크롬 새 탭 만들어줘", false, .newItem(.chrome, .tab)),
            ("크롬 새 탭 만들어 주세요", false, .newItem(.chrome, .tab)),
            ("크롬 새 탭 하나 만들어 줘", false, .newItem(.chrome, .tab)),
            ("사파리 새 탭 만들어 줘", false, .newItem(.safari, .tab)),
            ("크롬 새 창 만들어 줘", false, .newItem(.chrome, .window)),
            ("크롬 새 탭 열어줘", false, .newItem(.chrome, .tab)),
            ("설정 탭 버튼 고쳐 줘", true, nil),
            ("탭 컴포넌트 만들어 줘", true, nil),
            ("새 탭 화면 만들어 줘", true, nil),
            ("탭 메뉴 추가해", true, nil),
            ("크롬 새 탭 버튼 만들어 줘", true, nil),
            ("크롬 새 탭 만들어서 버그 고쳐 줘", true, nil),
            ("클로드 코드 열고 새 창 만들어", true, nil),
        ]
        var wrongRows: [String] = []
        for (text, coding, fast) in newItemTable {
            let typed = CodingCommand.matches(text)
            let call = AgentWorkIntent.isCodingWork(text, isQuestion: CodingCommand.isQuestion(text))
            let decision = FastIntent.decide(text)
            let fastOK = fast.map { decision == .match($0) } ?? (FastIntent.match(text) == nil)
            if typed != coding || call != coding || !fastOK {
                wrongRows.append("\(text) (want coding \(coding), fast \(fast?.logName ?? "none"); got typed \(typed), call \(call), fast \(decision))")
            }
        }
        try require(wrongRows.isEmpty, "new-item vs 탭 coding table: " + wrongRows.joined(separator: "; "))
        try require(CodingCommand.matches("\"auth.swift\" 고쳐 줘") && CallJobPool.lane("\"auth.swift\" 고쳐 줘") == .coding, "a quoted file name is kept")
        for text in ["크롬 새 탭 열어?", "보낼까요", "이게 되나요", "왜 안 돼"] {
            try require(CodingCommand.isQuestion(text), "question: \(text)")
        }
        for text in ["이 버그 고쳐 줄래?", "열어 줄래?", "Can you fix it?"] {
            try require(!CodingCommand.isQuestion(text), "polite request is not a question: \(text)")
        }
        try require(FastIntent.decide("크롬 새 탭 열어?") == .abstain("question"), "FastIntent abstains on a question")
        try require(FastIntent.decide("열어 줄래?") != .abstain("question"), "FastIntent does not call a polite request a question")
        for text in ["보내 줄래?", "삭제해?", "보낼까요", "응 해줄래?"] {
            for actionClass in [nil, SpokenApprovalGate.ActionClass.send, .delete] as [SpokenApprovalGate.ActionClass?] {
                for typed in [true, false] {
                    if case .answer(let answer) = SpokenApprovalAnswer.hear(text, actionClass: actionClass, typed: typed) {
                        try require(answer.choice != 1, "a question is never a yes (\(String(describing: actionClass)), typed \(typed)): \(text)")
                    }
                }
            }
        }
        print("CODING_QUESTION_OK")
    }
}
