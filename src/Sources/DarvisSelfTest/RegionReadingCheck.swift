import AppKit
import DarvisCore
import DarvisHost

@MainActor func regionReadingCheck(imagePath: String, directory: URL) async throws {
    try require(RegionValue.parse("1, 250,000")?.difference(from: "1250000") == nil, "grouping whitespace does not change a numeric value")
    try require(RegionValue.parse("−8,500")?.difference(from: "-8500") == nil, "Unicode minus is the same negative sign")
    try require(RegionValue.parse("₩12,050")?.difference(from: "¥#12,050") == .currency, "currency conflict is distinguished from numeric conflict")
    try require(RegionValue.parse("-8,500")?.difference(from: "8500") == .sign, "a missing negative sign is never normalized away")
    try require(RegionValue.parse("0.50%")?.difference(from: "0.5%") == .precision, "displayed decimal precision is preserved")
    try require(RegionValue.parse("0.5%")?.difference(from: "0.5") == .kind, "percent units are preserved")
    try require(RegionValue.parse("9007199254740993")?.difference(from: "9007199254740992") == .value, "large numeric values are compared without floating-point rounding")
    try require(RegionValue.parse("LOT-04-009")?.difference(from: "LOT-04-090") == .value, "code digits are never inferred")
    try require(RegionReadingPolicy.crossCheckIssue("-8,500", candidate: "8,500", visionConfidence: 1, other: .init(text: "8500", confidence: 1)) == .sign, "matching rereads cannot erase the originally observed minus")
    try require(RegionReadingPolicy.crossCheckIssue("₩12,050", candidate: "¥12,050", visionConfidence: 1, other: .init(text: "¥12,050", confidence: 1)) == .currency, "matching rereads cannot switch the originally observed currency")
    let original = RegionReading(original: .init(text: "-8,500", confidence: 1), needsCheck: true)
    let matching = OCRReading(text: "-8,500", confidence: 1)
    let weak = RegionReadingPolicy.assess(original, attempt: .init(scales: [2, 3], vision: [matching, matching], independent: .init(text: "-8500", confidence: 0.84)))
    try require(!weak.isAccepted && weak.issue == .weakEvidence, "matching semantics with low engine confidence stays blocked")
    let omitted = RegionReadingPolicy.assess(original, attempt: .init(scales: [2, 3], vision: [matching], independent: matching))
    try require(!omitted.isAccepted && omitted.issue == .incomplete, "one enlarged observation does not release the cell")
    let disagreement = RegionReadingPolicy.assess(original, attempt: .init(scales: [2, 3], vision: [matching, .init(text: "8,500", confidence: 1)], independent: matching))
    try require(!disagreement.isAccepted && disagreement.issue == .visionConflict, "independent agreement cannot vote away a conflicting Vision observation")

    let image = NSImage(contentsOfFile: imagePath)!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    let legacyURL = URL(fileURLWithPath: imagePath).deletingPathExtension().appendingPathExtension("json")
    let legacy = try JSONDecoder().decode(ScreenEvidence.self, from: Data(contentsOf: legacyURL))
    try require(legacy.regions.allSatisfy { $0.reading == nil } && legacy.regions.contains { !$0.isReadable }, "old evidence decodes with its original blocking decisions")
    let raw = try await NativeWindowReader.extract(image, title: "bounded region retry", step: 1, requireConfident: false)
    let first = try await NativeRegionReader.read(raw, image: image)
    let accepted = first.regions.filter(\.isReadable)
    let pending = first.regions.filter { !$0.isReadable }
    try require(!pending.isEmpty && !accepted.isEmpty, "real fixture has both confirmed and disputed regions")
    let second = try await NativeRegionReader.retry(first, image: image)
    try require(accepted.allSatisfy { second.regions.contains($0) }, "confirmed regions retain text, geometry and all observation bytes during retry")
    try require(pending.allSatisfy { old in second.regions.first { $0.id == old.id }!.reading!.attempts.count == old.reading!.attempts.count + 1 }, "only disputed regions gain one observation round")
    try require(second.readingFrameHash == first.readingFrameHash && second.readingRetryCount == 1, "retry retains the captured frame identity")
    let third = try await NativeRegionReader.retry(second, image: image)
    try require(accepted.allSatisfy { third.regions.contains($0) }, "second retry still preserves confirmed regions")
    let rows = [["AB-007", "0", "-12,050", "0.05%", "2026-12-01"],
                ["ZX-110", "3", "1,250,000", "12.5%", "2027-01-09"],
                ["Q-001", "101", "80,010", "0.5%", "2027-02-28"]]
    let columns = [40.0, 330, 560, 970, 1280]
    var expected: [(String, Double, Double)] = []
    for (row, values) in rows.enumerated() {
        for (column, value) in values.enumerated() {
            expected.append((value, columns[column], Double(210 + row * 95)))
        }
    }
    expected += [("₩12,050", 40, 600), ("−8,500", 520, 600), ("LOT-04-009", 1000, 600),
                 ("AB-007: 포장 확인 후 출고", 40, 720)]
    for (text, x, y) in expected {
        guard let region = third.regions.first(where: { abs($0.x - x) < 25 && abs($0.y - y) < 25 }) else {
            throw CheckError.failed("fixture value missing at \(x),\(y): \(text)")
        }
        if region.isReadable {
            try require(NativeReadingFocus.agrees(text, region.text),
                        "accepted fixture value matches at \(x),\(y): expected \(text), received \(region.text)")
        }
    }
    do {
        _ = try await NativeRegionReader.retry(third, image: image)
        throw CheckError.failed("retry budget was bypassed")
    } catch is DarvisError {}
    let different = image.cropping(to: CGRect(x: 0, y: 0, width: image.width - 1, height: image.height))!
    do {
        _ = try await NativeRegionReader.retry(first, image: different)
        throw CheckError.failed("coordinates reused across frames")
    } catch is DarvisError {}
    let cancelled = Task { try await NativeRegionReader.retry(first, image: image) }
    cancelled.cancel()
    do { _ = try await cancelled.value; throw CheckError.failed("cancelled retry returned a reading") }
    catch is CancellationError {}
    let encoded = try JSONEncoder().encode(third)
    try require(try JSONDecoder().decode(ScreenEvidence.self, from: encoded) == third, "structured observations and retry state round trip")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try JSONEncoder().encode(first).write(to: directory.appendingPathComponent("initial.json"))
    try encoded.write(to: directory.appendingPathComponent("retried.json"))
    print("REGION_RETRY", "initial disputed", pending.map(\.text), "remaining", third.regions.filter { !$0.isReadable }.map(\.text))
    print("DARVIS_REGION_READING_OK")
}
