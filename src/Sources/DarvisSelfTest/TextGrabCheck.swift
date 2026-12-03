import AppKit
import DarvisCore
import DarvisHost

func textGrabCheck() throws {
    try require(TextGrabText.merge(primary: "오후 3시에 다시 봐요. 배송지", reference: "오후 3시에 다시 봬요. 배송지") == "오후 3시에 다시 봬요. 배송지",
                "a rare syllable the model normalised comes back from Vision")
    try require(TextGrabText.merge(primary: "바닐라 클렌징방 27", reference: "바닐라 클렌징밤 27") == "바닐라 클렌징밤 27", "final consonant fixed too")
    try require(TextGrabText.merge(primary: "const res = await fetch", reference: "const res = await fetch\") ;") == "const res = await fetch",
                "Vision's extra characters never enter")
    try require(TextGrabText.merge(primary: "Settings → Privacy", reference: "Settings- Privacy") == "Settings → Privacy", "non-Hangul differences keep the model")
    try require(TextGrabText.merge(primary: "봐요", reference: "봬요") == "봐요", "too little context: keep the model")
    try require(TextGrabText.merge(primary: "다시 봐요 내일", reference: "다시 꽤욥 내일") == "다시 봐요 내일", "two differing syllables are not one substitution")
    try require(TextGrabText.merge(primary: "주문 2026", reference: "") == "주문 2026", "empty reference keeps the model")
    try require(TextGrabText.clean("a  \r\n\r\n\r\nb\n\n") == "a\n\nb", "line ends unified, blank runs collapsed, trailing spaces gone")
    try require(TextGrabText.kind(of: "https://staging.northwind.dev/admin?flag=new-billing") == .link, "plain URL is a link")
    try require(TextGrabText.kind(of: "https://staging.northwind.dev/admin?fl\nag=new-billing") == .link, "wrapped URL is a link")
    try require(TextGrabText.link(in: "developer.apple.com/documentation/vision")?.absoluteString == "https://developer.apple.com/documentation/vision", "bare domain gets https")
    try require(TextGrabText.kind(of: "문서 링크: https://docs.darvis.app") == .text, "a sentence containing a URL stays text")
    try require(TextGrabText.preview(String(repeating: "가", count: 80)).count == 60, "preview is cut to 60")
    var history = TextGrabHistory()
    history.add(TextGrabRecord(text: "Hotel Sternenfeld", kind: .text, engine: "paddleocr-vl", app: "Safari"))
    history.add(TextGrabRecord(text: "https://example.com/qr", kind: .link, engine: "paddleocr-vl", app: "Photos"))
    history.add(TextGrabRecord(text: "Hotel Sternenfeld", kind: .text, engine: "vision", app: "Zoom"))
    try require(history.records.count == 2 && history.records[0].app == "Zoom", "same text moves to the top, no duplicate")
    try require(history.filtered("hotel", kind: nil).count == 1 && history.filtered("", kind: .link).count == 1 && history.filtered("zoom", kind: nil).count == 1,
                "search by text or app, filter by kind")
    for index in 0..<400 { history.add(TextGrabRecord(text: "\(index)", kind: .text, engine: "vision", app: nil)) }
    try require(history.records.count == TextGrabHistory.limit, "history is capped")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("text-grab-check-\(UUID()).json")
    try history.save(to: url)
    try require(TextGrabHistory.load(from: url).records == history.records, "history round-trips")
    try? FileManager.default.removeItem(at: url)
    let lines = TextGrabReader.lines([(CGRect(x: 0.5, y: 0.8, width: 0.3, height: 0.1), "B"), (CGRect(x: 0.1, y: 0.81, width: 0.3, height: 0.1), "A"),
                                    (CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.1), "C")])
    try require(lines == "A B\nC", "Vision boxes become lines top to bottom, left to right")
    print("TEXT_GRAB_CHECK_OK")
}

@MainActor func textGrabLiveCheck(folder: String, truthPath: String) async throws {
    let truth = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: truthPath))) as? [String: String] ?? [:]
    var errors = 0, total = 0, exact = 0, times: [Int] = [], engines: [String: Int] = [:]
    for name in truth.keys.sorted() {
        guard let image = NSImage(contentsOfFile: folder + "/" + name)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
        let reading = await TextGrabReader.read(image)
        let expected = Array(truth[name]!.filter { !$0.isWhitespace }), got = Array((reading?.text ?? "").filter { !$0.isWhitespace })
        let distance = levenshtein(expected, got)
        errors += distance; total += expected.count; exact += distance == 0 ? 1 : 0
        times.append(reading?.milliseconds ?? 0); engines[reading?.engine ?? "none", default: 0] += 1
        if distance > 0 { print("MISS \(name): \(reading?.text.replacingOccurrences(of: "\n", with: " | ") ?? "-")") }
    }
    times.sort()
    print(String(format: "TEXT_GRAB_LIVE CER %.2f%% exact %d/%d median %dms engines %@", 100 * Double(errors) / Double(max(total, 1)), exact, truth.count,
                 times.isEmpty ? 0 : times[times.count / 2], engines.description))
}

func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
    var previous = Array(0...b.count)
    for (i, x) in a.enumerated() {
        var current = [i + 1]
        for (j, y) in b.enumerated() { current.append(min(previous[j + 1] + 1, current[j] + 1, previous[j] + (x == y ? 0 : 1))) }
        previous = current
    }
    return previous[b.count]
}

func screenOCRCheck() throws {
    try require(TextGrabText.refineLines(["다시 봬요 내일", "Hotel Stemenfeld"], with: "다시 봐요 내일\nHotel Sternenfeld") == ["다시 봬요 내일", "Hotel Sternenfeld"],
                "model fixes English, Vision keeps the rare syllable")
    try require(TextGrabText.refineLines(["주문번호 2026-1005 • 결제", "Settings- Privacy"], with: "주문번호 2026-1005 · 결제 Settings → Privacy") == ["주문번호 2026-1005 · 결제", "Settings → Privacy"],
                "model text merged onto one line is split back along Vision's lines")
    try require(TextGrabText.refineLines(["첫째 줄", "둘째 줄", "셋째 줄"], with: "완전히 다른 내용입니다") == ["첫째 줄", "둘째 줄", "셋째 줄"],
                "unrelated model text changes nothing")
    try require(TextGrabText.refineLines(["Revenue grew 18%", "missing line here", "churn held flat"], with: "Revenue grew 18%\nchurn held flat") == ["Revenue grew 18%", "missing line here", "churn held flat"],
                "a line the model skipped keeps Vision's text")
    try require(TextGrabText.refineLines([], with: "x") == [] && TextGrabText.refineLines(["a"], with: "") == ["a"], "empty inputs are safe")
    let lines = [ScreenTextLine(text: "a", rect: CGRect(x: 10, y: 10, width: 100, height: 14)),
                 ScreenTextLine(text: "b", rect: CGRect(x: 10, y: 28, width: 100, height: 14)),
                 ScreenTextLine(text: "c", rect: CGRect(x: 10, y: 120, width: 100, height: 14)),
                 ScreenTextLine(text: "d", rect: CGRect(x: 600, y: 10, width: 100, height: 14))]
    try require(ScreenTextRefiner.blocks(lines) == [[0, 1], [2], [3]], "blocks split on paragraph gaps and columns")
    print("SCREEN_OCR_CHECK_OK")
}

@MainActor func screenOCRLiveCheck(imagePath: String, truthPath: String) async throws {
    guard let image = NSImage(contentsOfFile: imagePath)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw CheckError.failed("no image") }
    let truth = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: truthPath))) as? [String] ?? []
    let bounds = CGRect(x: 0, y: 0, width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
    _ = OpenOCRServer.isInstalled ? await OpenOCRServer.shared.read(image, wait: 15, timeout: 1) : nil
    for (label, refiner) in [("vision", ScreenTextRefiner(ready: { false })), ("vision+paddle", ScreenTextRefiner(budget: 60))] {
        let started = Date()
        let lines = await SystemComputerDriver.recognize(image, bounds: bounds, refiner: refiner)
        let seconds = Date().timeIntervalSince(started)
        let outputs = lines.map { Array($0.text.filter { !$0.isWhitespace }) }
        var errors = 0, total = 0
        for line in truth {
            let expected = Array(line.filter { !$0.isWhitespace })
            total += expected.count
            errors += outputs.map { levenshtein(expected, $0) }.min() ?? expected.count
        }
        print(String(format: "SCREEN_OCR_LIVE %@ CER %.2f%% lines %d time %.1fs", label, 100 * Double(errors) / Double(max(total, 1)), lines.count, seconds))
    }
    let all = await SystemComputerDriver.recognize(image, bounds: bounds, refiner: ScreenTextRefiner(ready: { false }))
    let chosen = Array(all.prefix(12))
    let started = Date()
    let refined = await ScreenTextRefiner(budget: 8).refine(chosen, image: image, bounds: bounds)
    let changed = zip(chosen, refined).filter { $0.text != $1.text }
    print(String(format: "SCREEN_OCR_LIVE read_lines 12 lines re-read in %.1fs, %d changed", Date().timeIntervalSince(started), changed.count))
    for (before, after) in changed { print("  \(before.text)  →  \(after.text)") }
}
