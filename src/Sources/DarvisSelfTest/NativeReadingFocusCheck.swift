import Foundation
import DarvisCore
import DarvisHost

@MainActor func nativeReadingFocusRulesCheck() async throws {
    let window = CGRect(x: 0, y: 0, width: 1200, height: 900)
    let body = CGRect(x: 0, y: 60, width: 1200, height: 840)
    try require(NativeReadingFocus.choose([body], in: window) == body, "single document body is selected")
    let half = window.width / 2
    try require(NativeReadingFocus.choose([CGRect(x: 0, y: 60, width: half, height: 840), CGRect(x: half, y: 60, width: half, height: 840)], in: window) == nil,
                "ambiguous side-by-side panes keep full-window reading")

    let title = ScreenRegion(id: "r1", text: "window-trial.rtf", method: "vision", viewport: 1, x: 400, y: 10, width: 300, height: 24, confidence: 1)
    var heading = ScreenRegion(id: "r2", text: "창 읽기 시험", method: "vision", viewport: 1, x: 40, y: 100, width: 300, height: 40, confidence: 0.5)
    heading.rereadAttempts = 2; heading.rereadMatches = 2
    let line = ScreenRegion(id: "r3", text: "본문 첫 줄", method: "vision", viewport: 1, x: 40, y: 180, width: 500, height: 30, confidence: 0.9)
    var evidence = ScreenEvidence(url: "app://TextEdit", title: "synthetic TextEdit window", regions: [title, heading, line], viewports: 1, complete: true)
    evidence.scope = "windowViewport"

    try require(NativeReadingFocus.select(evidence, body: nil) == evidence, "missing body geometry removes nothing")
    let focused = NativeReadingFocus.select(evidence, body: body)
    try require(!focused.regions.contains { $0.id == title.id } && focused.regions.contains(heading)
                && focused.automaticallyExcludedRegionIDs == [title.id] && focused.readingArea != nil,
                "title chrome removed while real heading stays")
    let empty = CGRect(x: 0, y: 600, width: 1200, height: 300)
    try require(NativeReadingFocus.select(evidence, body: empty) == evidence, "a body holding no region leaves the evidence unchanged")

    try require(!NativeReadingFocus.agrees("125,000원", "125,900원") && !NativeReadingFocus.agrees("Darvis 제목", "Darvis")
                && NativeReadingFocus.agrees("125, 000원", "125,000원"), "digit changes and missing words never count as agreement")
    try require(NativeReadingFocus.agrees("7", "7") && !NativeReadingFocus.agrees("+", "+"), "one-digit quantities agree while single icons do not")
    try require(!RegionReadingPolicy.permits("0.8%", candidate: "08%", visionConfidence: 1, other: .init(text: "0.8%", confidence: 0.99))
                && !RegionReadingPolicy.permits("125,000", candidate: "125,900", visionConfidence: 1, other: .init(text: "125,900", confidence: 0.4)),
                "disagreement or weak independent evidence blocks decimal and digit changes")

    var conflict = title
    conflict.rereadConflict = true
    try require(!conflict.isReadable, "disagreement blocks even an initially confident region")
    try require(heading.isReadable, "an uncertain line with two matching enlarged reads is readable")
    var oneMatch = heading
    oneMatch.rereadMatches = 1
    try require(!oneMatch.isReadable, "one agreeing retry does not release an uncertain line")

    let text = focused.modelText
    try require(text.contains("본문 밖") && text.contains("최초 OCR 신뢰도 50% 유지") && text.contains("정확성 보장은 아님"),
                "model receives selection and retry limitations")
    let encoded = try JSONEncoder().encode(focused)
    try require(try JSONDecoder().decode(ScreenEvidence.self, from: encoded) == focused, "optional metadata round trips")
    print("DARVIS_READING_FOCUS_RULES_OK")
}
