import Foundation

extension SecretText {
    public enum Strict {
        static let containedMarkers = ["password", "passwd", "passphrase", "credential", "secret", "privatekey", "apikey", "accesskey",
                                       "authorization", "비밀번호", "암호", "토큰", "인증키", "시크릿"]
        static let wordMarkers: Set<String> = ["token", "bearer", "pwd"]
        static let pairMarkers: [(String, String)] = [("api", "key"), ("private", "key"), ("access", "key"), ("secret", "key"), ("aws", "secret"),
                                                      ("session", "key"), ("signing", "key")]

        public static func trips(_ text: String) -> Bool {
            guard !text.isEmpty else { return false }
            if SecretText.isSecret(text) { return true }
            var prevWord = ""
            var current = ""
            var seenBegin = false
            var seenPrivate = false
            var previousChar: Character?

            func flush() -> Bool {
                guard !current.isEmpty else { return false }
                let word = current.lowercased()
                current.removeAll(keepingCapacity: true)
                if wordMarkers.contains(word) { return true }
                if word.count >= 6 {
                    if word.hasSuffix("token") { return true }
                    for marker in containedMarkers where word.contains(marker) { return true }
                } else if word.count >= 2 {
                    for marker in containedMarkers where marker.count <= word.count && word.contains(marker) { return true }
                }
                if !prevWord.isEmpty, word == "key" || word == "secret" {
                    if pairMarkers.contains(where: { $0.0 == prevWord && $0.1 == word }) { return true }
                }
                if word == "begin" { seenBegin = true; if seenPrivate { return true } }
                else if word == "private" { seenPrivate = true; if seenBegin { return true } }
                prevWord = word
                return false
            }

            for character in text {
                if character.isLetter || character.isNumber {
                    if let previousChar, previousChar.isLowercase, character.isUppercase {
                        if flush() { return true }
                    }
                    current.append(character)
                } else if !current.isEmpty {
                    if flush() { return true }
                }
                previousChar = character
            }
            return flush()
        }

        static func words(_ text: String) -> [String] {
            var out = ""
            var previous: Character?
            for character in text {
                if character.isLetter || character.isNumber {
                    if let previous, previous.isLowercase, character.isUppercase { out.append(" ") }
                    out.append(character)
                } else {
                    out.append(" ")
                }
                previous = character
            }
            return out.lowercased().split(separator: " ").map(String.init)
        }

        public static let hiddenLine = "민감한 정보가 보여 폰에는 글자를 숨겼어요 · Mac에서 확인해 주세요"
    }
}
