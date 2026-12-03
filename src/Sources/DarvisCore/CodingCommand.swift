import Foundation

public enum CodingCommand {
    public static func requiresProject(_ prompt: String) -> Bool {
        matches(#"(?:프로젝트|코드|코딩|소스|파일|저장소|버그|테스트|폴더|디렉터리|커밋|리팩터|디버깅|\b(?:project|code|coding|source|file|repository|repo|bug|test|folder|directory|commit|refactor|debug)\b|[\w/-]+\.(?:swift|py|js|ts|tsx|jsx|json|html|css|md|go|rs|java|kt|sh))"#, prompt)
            || matches(#"(?:구현해|구현 ?해|수정해|고쳐|고치|빌드해|배포해|\b(?:implement|fix|edit|build|deploy)\b)"#, prompt)
    }
    public static func isTextOnlyRequest(_ prompt: String) -> Bool {
        matches(#"번역해(?:\s*(?:줘|주세요))?\s*(?:[:：]|[.!?]?$)|(?:무슨 뜻이야|무슨 뜻인가요)[.!?]?$|^translate\b"#, prompt)
    }

    public static func matches(_ prompt: String) -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if matches(#"^(?:codex\s*:|(?:codex|코덱스)(?:에서|에게|한테|로|으로)\s+|(?:ask|tell)\s+codex\b)"#, text) { return true }
        return CodingIntent.isCoding(text, isQuestion: isQuestion(text))
    }

    public static func isQuestion(_ prompt: String) -> Bool {
        CodingIntent.isQuestion(prompt)
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
