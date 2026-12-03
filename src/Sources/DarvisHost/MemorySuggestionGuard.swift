import Foundation
import DarvisCore

public enum MemorySuggestionGuard {
    public static let sensitiveWords = [
        "건강", "병원", "질병", "투병", "병명", "지병", "진단", "약을", "약물", "복용", "처방", "혈압약",
        "당뇨", "고혈압", "우울", "불안장애", "공황", "adhd", "알레르기", "수술", "임신", "장애",
        "계좌", "카드", "대출", "연봉", "월급", "주식", "투자", "코인", "비트코인", "자산", "재산", "부채", "빚", "수입", "소득", "세금",
        "주소", "집 주소", "번지", "우편",
        "전화", "번호", "이메일",
        "비밀번호", "암호", "계정", "아이디",
        "health", "diagnos", "medic", "account", "password", "address", "phone", "email", "salary"
    ]

    static let sensitivePatterns: [NSRegularExpression] = [
        #"(?<![예절계요공조규])약\s*(?:을|를)?\s*(?:먹|복용|챙겨)"#,
        #"암(?:$|\s|이|을|은|에|으로|환자|센터)"#,
        #"\d[\d,.]*\s*(?:억|만\s*원|원)"#,
        #"\b(?:diabet|cancer|depress|anxiety|surger|pregnan|stock|invest|crypto|debt|loan|income|tax(?:es)?\b)"#
    ].map { try! NSRegularExpression(pattern: $0) }

    static let trailingSentencePunctuation: Set<Character> = [".", ",", "!", "?", "。", "~"]

    public static func normalized(_ text: String) -> String {
        var value = text.lowercased().precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let last = value.last, trailingSentencePunctuation.contains(last) || last == " " { value.removeLast() }
        return value
    }

    static func isHangul(_ word: String) -> Bool {
        word.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) || (0x1100...0x11FF).contains($0.value) || (0x3130...0x318F).contains($0.value) }
    }

    static func scanText(_ text: String) -> String {
        String(text.lowercased().precomposedStringWithCanonicalMapping.map { $0.isLetter || $0.isNumber ? $0 : " " })
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func isSensitive(_ text: String) -> Bool {
        let value = scanText(text)
        let range = NSRange(value.startIndex..., in: value)
        return sensitiveWords.contains { value.contains($0) } || sensitivePatterns.contains { $0.firstMatch(in: value, range: range) != nil }
    }

    public static func carriesCredential(_ text: String) -> Bool {
        SecretText.isSecret(text)
    }
}
