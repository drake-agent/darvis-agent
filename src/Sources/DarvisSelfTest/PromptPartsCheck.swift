import Foundation
import DarvisCore

extension SelfTest {
    static func promptPartsCheck() throws {
        let original = "calc 테스트가 실패하는데 원인 찾아서 고쳐 줘.\n0으로 나누는 경우도 처리해 줘."
        let reference = "- pytest로 실패를 먼저 재현하세요.\n\n[원래 요청]\n- 이 줄도 참고 정리예요."
        let joined = CodexPromptParts.joined(original: original, reference: reference)
        let split = CodexPromptParts.split(joined, original: original)
        try require(split?.original == original && split?.reference == reference, "a prepared prompt splits back into its two parts")
        try require(joined.hasPrefix("원래 요청을 기준으로 작업하세요.") && joined.contains("\n\n[원래 요청]\n" + original + "\n\n[로컬 모델의 참고 정리]\n"),
                    "the joined text keeps the host's format")
        try require(CodexPromptParts.split(original, original: original) == nil, "a plain request stays one part")
        try require(CodexPromptParts.split(joined, original: "다른 요청") == nil, "a text whose original changed stays one part")
        try require(CodexPromptParts.split(joined.replacingOccurrences(of: "원래 요청을 기준으로", with: "참고를 기준으로"), original: original) == nil,
                    "a rewritten lead stays one part")
    }
}
