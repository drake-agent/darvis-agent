import Foundation

public enum ReplyLanguage {
    public static func isEnglish(_ text: String) -> Bool {
        var hangul = 0, latin = 0
        let words = text.split(whereSeparator: \.isWhitespace)
            .filter { word in !word.contains(where: { "/\\:@_=".contains($0) }) }
        for scalar in words.joined(separator: " ").unicodeScalars {
            if (0xAC00...0xD7A3).contains(scalar.value) || (0x3131...0x318E).contains(scalar.value) { hangul += 1 }
            else if scalar.isASCII, CharacterSet.letters.contains(scalar) { latin += 1 }
        }
        return latin > hangul * 3
    }
}
