import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func credentialFilterCheck() throws {
        for text in ["password=synthetic-test-only", "비밀번호: Abc12345!x", "sk-abcdefghijklmnopqrst",
                     "인증키는 Xy9zq8w7v6", "Bearer abcdefghijklmnop",
                     "aws_secret_access_key=wJalrXUtnFEMIK7MDENGbPxRfiCYEXAMPLEKEY.txt", "AKIAIOSFODNN7EXAMPLE",
                     "AWS_ACCESS_KEY_ID: AKIAZZZZZZZZZZZZZZZZ", "STRIPE_SECRET=whsec_abc123def", "github-token=abcdef123456",
                     "db.password: hunter22x", "export MY_API_TOKEN='zz9900aa'",
                     #"{"aws_secret_access_key":"wJalrXUtnFEMIK7MDENG"}"#, #"{"api_key": "abcd1234efgh"}"#,
                     #""password":"hunter22x""#, #"'token': 'zz9900aaBB'"#, #"{"client_secret" : "s3cr3tvalue"}"#] {
            try require(ConversationPrompting.containsCredentials(text), "blocks credential fixture")
        }
        for text in ["비밀번호는 어디서 바꿔?", "와이파이 비밀번호는 몇 자리야", "인증키는 어떻게 발급받아",
                     "시크릿은 뭐야", "부산 여행 준비물 세 가지", "What is the API key limit?",
                     "keyboard: 한영 전환이 안 돼", "token: 다음 단계 알려줘", "checkout.js 결제 함수에 세금 10% 계산 추가해",
                     "monkey business 고쳐", #"{"keyboard": "dvorak"}"#, #""token": "다음""#] {
            try require(!ConversationPrompting.containsCredentials(text), "allows ordinary question")
        }
        let realistic = String(repeating: "결제 페이지 checkout.js 고쳐 줘. keyboard: 한영 전환, token: 다음 단계, api limit? STRIPE_SECRET=whsec_abc123def ", count: 600)
        for (label, text) in [("key.", String(repeating: "key.", count: 25_000)), ("key=", String(repeating: "key=", count: 25_000)),
                              ("mixed", String(realistic.prefix(50_000))),
                              ("\"key\":\"", String(repeating: #""key":""#, count: 14_000)),
                              ("key\"", String(repeating: #"key""#, count: 25_000))] {
            let started = ContinuousClock.now
            _ = ConversationPrompting.containsCredentials(text)
            let checked = ContinuousClock.now - started
            let cutStart = ContinuousClock.now
            _ = SecretText.redact(text)
            let cut = ContinuousClock.now - cutStart
            FileHandle.standardError.write(Data("credential filter \(label) \(text.count) chars: check \(checked), redact \(cut)\n".utf8))
            try require(checked < .milliseconds(50) && cut < .milliseconds(50), "filter stays under 50 ms on \(label)")
        }
        print("CREDENTIAL_FILTER_OK")
    }
}
