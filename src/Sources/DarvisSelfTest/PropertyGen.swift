import Foundation
import DarvisCore

struct PropertyGen {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        return TimingFaults.mix(state)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + Int(next() % span)
    }

    mutating func bool(_ chance: Double = 0.5) -> Bool { Double(next() % 1_000_000) / 1_000_000 < chance }

    mutating func pick<T>(_ items: [T]) -> T { items[int(0...items.count - 1)] }

    mutating func list<T>(_ count: ClosedRange<Int>, _ make: (inout PropertyGen) -> T) -> [T] {
        (0..<int(count)).map { _ in make(&self) }
    }

    static let pieces: [String] = ["a", "Z", "k", "7", "0", "_", "-", ".", "/", ":", "=", "\"", "'", "\\", "|", "*", "`",
                                   "#", "@", "?", "!", "%", "가", "한", "글", "요", "。", "！", "é", "e\u{301}", "👍🏽",
                                   "👨‍👩‍👧", "🇰🇷", "\u{200B}", " ", " ", " ", "\t", "\n", "\r\n", "\r"]

    mutating func text(_ length: ClosedRange<Int> = 0...40, from alphabet: [String] = pieces) -> String {
        list(length) { $0.pick(alphabet) }.joined()
    }

    mutating func word(_ length: ClosedRange<Int> = 1...10) -> String {
        let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String(list(length) { $0.pick(letters) })
    }

    mutating func prose(_ words: ClosedRange<Int> = 0...12) -> String {
        let vocabulary = ["오늘", "날씨", "알려줘", "회의", "정리해", "줘", "the", "build", "passed", "today", "and", "파일",
                          "열어", "읽어", "보내기", "확인", "done", "ok", "3시", "내일", "answer", "next"]
        let marks = ["", "", "", ".", ",", "?", "!", "요."]
        return list(words) { generator in generator.pick(vocabulary) + generator.pick(marks) }.joined(separator: " ")
    }
}

func forAll(_ property: String, runs: Int = 300, _ failures: inout [String], _ body: (inout PropertyGen) -> String?) {
    var failed = 0
    for seed in 1...UInt64(runs) {
        var generator = PropertyGen(seed: seed &* 0x2545_F491_4F6C_DD1D)
        guard let counterexample = body(&generator) else { continue }
        failed += 1
        if failed <= 3 { failures.append("\(property) — seed \(seed): \(counterexample.debugDescription.prefix(400))") }
    }
    print("\(failed == 0 ? "PASS" : "FAIL"): \(property) (\(runs) cases\(failed == 0 ? "" : ", \(failed) failed"))")
    fflush(stdout)
}
