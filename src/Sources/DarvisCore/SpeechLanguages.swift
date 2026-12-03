import Foundation

public enum SpeechLanguages {
    public static let key = "darvis.speech.languages"
    public static let defaults = ["ko", "en"]
    public static let options: [(code: String, title: String, locale: String)] = [
        ("ko", "한국어", "ko-KR"), ("en", "English", "en-US"), ("ja", "日本語", "ja-JP"), ("zh", "中文", "zh-CN"),
        ("es", "Español", "es-ES"), ("fr", "Français", "fr-FR"), ("de", "Deutsch", "de-DE")
    ]

    public static func current(_ store: UserDefaults = .standard) -> [String] {
        parse(store.string(forKey: key))
    }

    public static func parse(_ value: String?) -> [String] {
        let chosen = Set((value ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        let known = options.map(\.code).filter(chosen.contains)
        return known.isEmpty ? defaults : known
    }

    public static func save(_ codes: [String], to store: UserDefaults = .standard) {
        store.set(parse(codes.joined(separator: ",")).joined(separator: ","), forKey: key)
    }

    public static func locale(_ store: UserDefaults = .standard) -> String {
        let first = current(store)[0]
        return options.first { $0.code == first }?.locale ?? "ko-KR"
    }
}
