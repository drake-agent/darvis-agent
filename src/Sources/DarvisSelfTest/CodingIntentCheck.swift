import DarvisCore

extension SelfTest {
    static func codingIntentCheck() throws {
        let conversation = ["파일 어디서 찾아?", "파일 어디서 찾아", "코드 리뷰가 뭐야", "이 버그 왜 생겨?", "프로젝트 파일 몇 개야",
                            "Where do I find the config file?", "번역해 줘: fix the bug", "테스트가 언제 끝나", "버그 리포트는 누가 써?",
                            "이 코드 어떻게 동작하는지 알아?", "Is the repo public?"]
        for text in conversation {
            try require(!CodingCommand.matches(text), "question stays in conversation: \(text)")
        }
        let coding = ["login.swift 조사해 줘", "프로젝트 코드를 수정해 줘", "이 버그 고쳐 줘", "Codex: 구현해 줘", "코덱스에게 이 버그 왜 나는지 물어봐",
                      "fix the login bug in auth.swift", "이 버그 고쳐 줄래?", "login.swift 조사해 줄 수 있어?", "Can you fix the login bug in auth.swift?",
                      "테스트 파일 추가해 주세요", "코드 리팩터 해 줘."]
        for text in coding {
            try require(CodingCommand.matches(text), "coding request reaches Codex: \(text)")
        }
        for text in ["파일 어디서 찾아?", "파일 어디서 찾아", "왜 안 돼", "What is this?", "몇 개야", "이게 되나요"] {
            try require(CodingCommand.isQuestion(text), "question form: \(text)")
        }
        for text in ["이 버그 고쳐 줄래?", "고쳐 줘", "Can you fix it?", "파일 만들어 주세요", "코드 수정해"] {
            try require(!CodingCommand.isQuestion(text), "request form is not a question: \(text)")
        }
        print("CODING_INTENT_OK")
    }
}
