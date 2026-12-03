import Foundation
import DarvisCore

public enum LearnedCategory: String, Sendable, CaseIterable {
    case role, language, stack, answers, corrections, style, records
    public var title: String {
        switch self {
        case .role: "하는 일"
        case .language: "언어"
        case .stack: "도구·기술"
        case .answers: "답을 받는 방식"
        case .corrections: "자주 바로잡는 것"
        case .style: "일하는 방식"
        case .records: "작업 기록에서"
        }
    }
}

public struct LearnedFact: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let text: String
    public let category: LearnedCategory
    public let confidence: Double
    public init(id: UUID = UUID(), text: String, category: LearnedCategory, confidence: Double) {
        self.id = id; self.text = text; self.category = category; self.confidence = confidence
    }
}

public struct LearnedProfile: Sendable, Equatable {
    public var facts: [LearnedFact]
    public var style: String?
    public var partsUsed: Int
    public var partsSkipped: Int
    public var guarded: Int
    public init(facts: [LearnedFact], style: String?, partsUsed: Int = 0, partsSkipped: Int = 0, guarded: Int = 0) {
        self.facts = facts; self.style = style; self.partsUsed = partsUsed; self.partsSkipped = partsSkipped; self.guarded = guarded
    }
}

public enum SecretLabelRule {
    static let expression = try! NSRegularExpression(pattern: SecretText.labelValuePattern)

    static let bareLabel = try! NSRegularExpression(pattern: SecretText.bareLabelPattern)

    static func plain(_ line: String) -> String {
        String(String.UnicodeScalarView(line.unicodeScalars.filter { !["*", "_", "`", "~", "\"", "'"].contains($0) }))
    }

    public static func violates(_ text: String) -> Bool {
        let lines = text.components(separatedBy: .newlines)
        for (index, line) in lines.enumerated() {
            let forms = [line, plain(line)]
            if forms.contains(where: { WorkHistoryCollector.matches(expression, $0) }) { return true }
            if forms.contains(where: { WorkHistoryCollector.matches(bareLabel, $0) }),
               lines[(index + 1)...].contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) { return true }
        }
        return false
    }

    public static func keyBody(_ text: String) -> Bool {
        var run = 0, total = 0
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let isBase64 = trimmed.count >= 30 && trimmed.unicodeScalars.allSatisfy {
                ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "+" || $0 == "/" || $0 == "=" || $0 == "-" || $0 == "_"
            }
            if isBase64 { run += 1; total += trimmed.count } else { run = 0; total = 0 }
            if run >= 2 && total >= 100 { return true }
        }
        return false
    }

    public static func refuses(_ text: String) -> Bool {
        EstateProfile.refusal(text) != nil || SecretText.isSecret(text) || violates(text) || keyBody(text)
    }
}

public enum LearnedFactGuard {
    public static let maxLength = 160
    @TaskLocal public static var ownName: String?

    static let honorific = try! NSRegularExpression(pattern: #"[가-힣]{1,4}\s?(?:님|씨)"#)
    static let notHonorific = ["날씨", "글씨", "솜씨", "말씨", "맵씨", "마음씨", "씨앗"]
    static let handle = try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9._%+-])@[A-Za-z0-9_]{2,}"#)
    static let englishPerson = try! NSRegularExpression(
        pattern: #"(?i)\b(?:mr|mrs|ms|dr)\.?\s+[a-z]|\bmy\s+(?:wife|husband|girlfriend|boyfriend|partner|mom|mother|dad|father|son|daughter|brother|sister|boss)\b|\b(?:colleagues?|co-?workers?|friends?|boss(?:es)?|clients?|wife|wives|husbands?|moms?|dads?)\b"#)
    static let relations = ["아내", "남편", "와이프", "여자친구", "남자친구", "여친", "남친", "엄마", "아빠", "어머니", "아버지", "부모님",
                            "아들", "동생", "누나", "언니", "오빠", "할머니", "할아버지", "장모", "장인", "시어머니",
                            "동료", "친구", "팀장", "상사", "부하", "고객"]
    static let shortRelations = ["형", "딸"]
    static let particles: Set<String> = ["은", "는", "이", "가", "의", "을", "를", "과", "와", "도", "에게", "한테", "랑", "이랑", "께서", "님"]
    static let nameParticles: Set<Character> = ["은", "는", "이", "가", "의"]
    static let surnames: Set<Character> = Set("김이박최정강조윤장임한오서신권황안송류전홍고문양손배백허유남심노하곽성차주우구민진지엄채원천방공현함변염여추도소석선설마길연위표명기반라왕금옥육인맹제모탁국어은편용")
    static let commonNouns: Set<String> = [
        "기능", "설명", "문서", "정리", "주제", "결과", "결론", "답변", "코드", "커밋", "메시지", "테스트", "빌드", "버전", "화면", "디자인",
        "프로젝트", "작업", "계획", "변경", "리뷰", "질문", "요약", "형식", "말투", "언어", "이름", "한국어", "영어", "시간", "오늘", "하루",
        "아침", "저녁", "문제", "이유", "방법", "순서", "목록", "파일", "폴더", "서버", "모델", "에이전트", "사용자", "기본", "처음",
        "마지막", "전체", "일부", "확인", "검증", "증거", "수정", "오류", "버그", "로그", "데이터", "도구", "명령", "설정", "연결", "노치",
        "대화", "제안", "선택", "결정", "속도", "품질", "스타일", "구조", "이번", "다음", "주로", "모두", "우리", "자기", "자신"]

    static let verbFinals: Set<Character> = Set("하되르쓰드리기보오내키치히우있없좋싶같많않던만들")

    static func isHangulSyllable(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0xAC00...0xD7A3).contains($0.value) }
    }

    static func isNameSubject(_ word: String) -> Bool {
        guard let last = word.last, nameParticles.contains(last), word.allSatisfy(isHangulSyllable) else { return false }
        let stem = String(word.dropLast())
        guard (2...4).contains(stem.count), !commonNouns.contains(stem) else { return false }
        if (last == "는" || last == "은"), let final = stem.last, verbFinals.contains(final) { return false }
        if let own = ownName?.trimmingCharacters(in: .whitespaces), !own.isEmpty, stem == own || own.hasPrefix(stem) || stem.hasPrefix(own) { return false }
        return stem.count == 2 || surnames.contains(stem.first!)
    }

    public static func mentionsOtherPerson(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        if [handle, englishPerson].contains(where: { $0.firstMatch(in: text, range: range) != nil }) { return true }
        let ns = text as NSString
        if honorific.matches(in: text, range: range).contains(where: { match in
            let word = ns.substring(with: match.range)
            return word.count >= 3 && !notHonorific.contains { word.hasSuffix($0) }
        }) { return true }
        let words = text.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        return words.contains { word in
            relations.contains { word.hasPrefix($0) }
                || shortRelations.contains { word == $0 || (word.hasPrefix($0) && particles.contains(String(word.dropFirst($0.count)))) }
                || isNameSubject(word)
        }
    }

    public static func reject(_ text: String, otherPerson: Bool = false) -> String? {
        if text.isEmpty { return "empty" }
        if text.count > maxLength || text.rangeOfCharacter(from: .controlCharacters) != nil { return "length" }
        if MemorySuggestionGuard.carriesCredential(text) || SecretLabelRule.refuses(text) { return "credential" }
        if MemorySuggestionGuard.isSensitive(text) { return "sensitive" }
        if otherPerson || mentionsOtherPerson(text) { return "person" }
        return nil
    }
}
