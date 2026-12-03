import Foundation

public enum CodingIntent {
    static let codeWord = #"프로젝트|코드|코딩|소스|파일|저장소|버그|테스트|\b(?:project|code|coding|source|file|repository|repo|bug|test)s?\b|레포|컴포넌트|페이지|화면|버튼|기능|입력창|모달|메뉴|탭|빌드|브랜치|에러|오류|크래시|함수|클래스|모듈|커밋|엔드포인트|서버|DB|데이터베이스|스키마|마이그레이션|로그인|결제|체크아웃|웹훅|\b(?:component|screen|button|feature|modal|menu|crash|branch|server|class|function|module|commit|deploy|endpoint|database|schema|migration|checkout|webhook|lint|ci|ui)\b"#
    static let pathWord = #"\b[\w.-]+\."# + sourceExtension
    static let sourceExtension = #"(?:swift|m|mm|h|c|cc|cpp|ts|tsx|js|jsx|mjs|py|go|rs|java|kt|kts|rb|php|cs|css|scss|html|vue|svelte|json|ya?ml|toml|sql|sh|gradle|xml|plist|md)(?![A-Za-z0-9])"#
    static let quotedFile = #"["“'‘]([\w./-]+\."# + sourceExtension + #")["”'’]"#
    static let changeWord = #"수정해|고쳐|고치|구현|만들어(?!서)|추가|삭제해|분석해|조사해|살펴봐|찾아|디버깅|리팩터|검토해|테스트해|바꿔(?!서)|바꾸|빼|지워|올려|돌려(?!\s?볼게|\s?보라고)|정리해|개선|\b(?:fix|implement|edit|investigate|debug|refactor|inspect|build|migrate)\b"#
    static let leadVerb = #"^(?:@?darvis\b[,:]?\s*)?(?:(?:please|pls|kindly|can you|could you|would you|will you)\s+(?:please\s+)?)?(?:create|update)(?=\s)"#
    static let quotedSpan = #"["“'‘][^"”'’]{2,}["”'’]"#
    static let logFragment = #"\b[1-5]\d\d\b|expected .+ got|\b(?:error|exception|traceback|failed|failure|panic|undefined|null|nil|stack)\b|\bat [\w.$]+\(|line \d+|에러|오류|실패|예외"#
    static let proseMarker = #"문장|맞춤법|문법|다듬|교정|\b(?:sentence|grammar|proofread\w*|rephrase|reword|wording|spelling)\b"#

    private static let codeWordRegex = try! NSRegularExpression(pattern: codeWord, options: .caseInsensitive)
    private static let pathWordRegex = try! NSRegularExpression(pattern: pathWord, options: .caseInsensitive)
    private static let quotedFileRegex = try! NSRegularExpression(pattern: quotedFile)
    private static let changeWordRegex = try! NSRegularExpression(pattern: changeWord, options: .caseInsensitive)
    private static let leadVerbRegex = try! NSRegularExpression(pattern: leadVerb, options: .caseInsensitive)
    private static let quotedSpanRegex = try! NSRegularExpression(pattern: quotedSpan)
    private static let logFragmentRegex = try! NSRegularExpression(pattern: logFragment, options: .caseInsensitive)
    private static let proseMarkerRegex = try! NSRegularExpression(pattern: proseMarker, options: .caseInsensitive)
    private static let otherAgentRegex = try! NSRegularExpression(pattern: #"^@(?!darvis\b)[\w-]+\s"#, options: .caseInsensitive)
    private static let politeKoreanRegex = try! NSRegularExpression(pattern: #"(?:줄래요?|줄 ?수 ?있(?:어|나요|을까)요?|해 ?줄래|해 ?줘|주세요|줘|주겠어요?|줄게요?)\s*[?？.!]*$"#, options: .caseInsensitive)
    private static let politeEnglishRegex = try! NSRegularExpression(pattern: #"^(?:can|could|would|will) you\b"#, options: .caseInsensitive)
    private static let questionEnglishRegex = try! NSRegularExpression(pattern: #"^(?:what|where|how|why|when|who|which|can|could|do|does|is|are|should)\b"#, options: .caseInsensitive)
    private static let questionKoreanRegex = try! NSRegularExpression(pattern: #"어디|어떻게|어떡해|어떤|무엇|무슨|뭐|뭘|왜|언제|누가|누구|몇|얼마|인가요|나요|ㄴ지\s*알아"#, options: .caseInsensitive)

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    public static func isCoding(_ text: String, isQuestion: Bool) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isQuestion, !CodingCommand.isTextOnlyRequest(text), !matches(otherAgentRegex, text) else { return false }
        let request = requestPart(text)
        let subject = FastIntent.withoutNewItemWords(request, recipe: text)
        guard matches(codeWordRegex, subject) || matches(pathWordRegex, subject) else { return false }
        return matches(changeWordRegex, request) || matches(leadVerbRegex, request.trimmingCharacters(in: .whitespaces))
    }

    private static let darvisAddressRegex = try! NSRegularExpression(pattern: #"^@?darvis\b\s*:"#, options: .caseInsensitive)

    static func requestPart(_ text: String) -> String {
        var request = text
        if request.contains("\"") || request.contains("'") || request.contains("“") || request.contains("‘") {
            request = quotedFileRegex.stringByReplacingMatches(in: request, range: NSRange(location: 0, length: (request as NSString).length), withTemplate: "$1")
            request = quotedSpanRegex.stringByReplacingMatches(in: request, range: NSRange(location: 0, length: (request as NSString).length), withTemplate: " ")
        }
        if let hit = proseMarkerRegex.firstMatch(in: request, range: NSRange(location: 0, length: (request as NSString).length)),
           let range = Range(hit.range, in: request) {
            request = String(request[..<range.lowerBound]) + String(request[range])
        }
        var searchStart = request.startIndex
        if let hit = darvisAddressRegex.firstMatch(in: request, range: NSRange(location: 0, length: (request as NSString).length)),
           let range = Range(hit.range, in: request) {
            searchStart = range.upperBound
        }
        if let colon = request[searchStart...].firstIndex(of: ":") {
            let after = String(request[request.index(after: colon)...])
            if !matches(logFragmentRegex, after) { request = String(request[..<colon]) }
        }
        return request
    }

    public static func isQuestion(_ text: String) -> Bool {
        let text = text.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        if matches(politeKoreanRegex, text) { return false }
        if matches(politeEnglishRegex, text) { return false }
        if text.hasSuffix("?") || text.hasSuffix("？") { return true }
        if matches(questionEnglishRegex, text) { return true }
        if matches(questionKoreanRegex, text) { return true }
        let flat = SpokenApprovalAnswer.normalized(text)
        return questionEndings.contains { flat.hasSuffix($0) }
    }

    static let questionEndings = ["까", "까요", "냐", "나요", "할래", "할래요", "을래", "는지"]

    static func has(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
