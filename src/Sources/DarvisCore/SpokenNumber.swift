import Foundation

enum SpokenNumber {
    static let english: [String: Int] = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
                                         "nine": 9, "ten": 10]
    static let koreanCounted: [String: Int] = ["한": 1, "두": 2, "세": 3, "네": 4, "다섯": 5, "여섯": 6, "일곱": 7, "여덟": 8,
                                               "아홉": 9, "열": 10]
    static let koreanOrdinals: [(String, Int)] = [
        ("열두번째", 12), ("열한번째", 11), ("열번째", 10), ("아홉번째", 9), ("여덟번째", 8), ("일곱번째", 7), ("여섯번째", 6),
        ("다섯번째", 5), ("네번째", 4), ("세번째", 3), ("두번째", 2), ("첫번째", 1), ("첫째", 1)]

    static func words(upTo maximum: Int) -> [String: Int] {
        english.merging(koreanCounted) { first, _ in first }.filter { $0.value <= maximum }
    }
}
