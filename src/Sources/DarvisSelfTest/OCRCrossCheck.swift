import AppKit
import DarvisCore
import DarvisHost

@MainActor func ocrCrossCheck(imagePath: String) async throws {
    let image = NSImage(contentsOfFile: imagePath)!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    let raw = try await NativeWindowReader.extract(image, title: "independent OCR trial", step: 1, requireConfident: false)
    var evidence = try await NativeReadingFocus.readBody(raw, image: image, body: CGRect(x: 0, y: 286, width: image.width, height: image.height - 286), step: 1)
    let alterations = ["17": "1", "2026-10-15": "202610-15", "C-011: 라벨 확인 후 출고": "C011: 라벨 확인 후 출고"]
    for (correct, misread) in alterations {
        guard let index = evidence.regions.firstIndex(where: { $0.text == correct }) else { throw CheckError.failed("fixture lacks " + correct) }
        evidence.regions[index].text = misread
    }
    let recovered = try await NativeRegionReader.read(evidence, image: image)
    for (correct, misread) in alterations {
        guard let region = recovered.regions.first(where: { $0.originalText == misread }) else { throw CheckError.failed("no independent recovery for " + misread) }
        try require(region.text == correct && region.isReadable && region.independentConfidence ?? 0 >= 0.85, "real pixels recover seeded recognition error using both engines: " + misread)
        let initial = evidence.regions.first { $0.id == region.id }!
        try require(region.confidence == initial.confidence && region.x == initial.x && region.y == initial.y, "recovery retains first confidence and geometry")
    }
    try require(!RegionReadingPolicy.permits("C011: 라벨 확인 후 출고", candidate: "C-011: 라벨 확인 전 출고", visionConfidence: 1, other: .init(text: "C-011", confidence: 1)), "code recovery cannot rewrite Korean prose")
    try require(!RegionReadingPolicy.permits("17", candidate: "71", visionConfidence: 1, other: .init(text: "17", confidence: 1)), "independent disagreement blocks swapped quantity")
    try require(["₩12,050", "−8,500", "1, 250,000", "LOT-04-009"].allSatisfy { RegionValue.parse($0) != nil }, "currency, minus, spaced amount and multi-hyphen code cannot bypass independent checking")
    try require(!RegionReadingPolicy.permits("−8,500", candidate: "−8,500", visionConfidence: 1, other: .init(text: "8,500", confidence: 1)), "a missing minus sign blocks acceptance")
    try require(!RegionReadingPolicy.permits("₩12,050", candidate: "₩12,050", visionConfidence: 1, other: .init(text: "¥12,050", confidence: 1)), "different currency symbols are never treated as agreement")
    try require(!RegionReadingPolicy.permits("-8,500", candidate: "-8,500", visionConfidence: 1, other: .init(text: "-8,500", confidence: 0.84)), "matching but weak independent reading stays blocked")
    try require(RegionValue.parse("2026-10-15")?.kind == .date && RegionValue.parse("0.08%")?.kind == .number && RegionValue.parse("C011: 라벨 확인 후 출고")?.suffix == ": 라벨 확인 후 출고", "date number and mixed-language code have separate boundaries")
    try require(NativeOCRCrossCheck.parse(Data("invalid".utf8)) == nil, "invalid independent output never passes")
    let cancelled = Task { try await NativeRegionReader.read(evidence, image: image) }
    cancelled.cancel()
    do { _ = try await cancelled.value; throw CheckError.failed("cancelled OCR returned evidence") }
    catch is CancellationError { print("PASS: cancellation stops rereading") }
    let data = try JSONEncoder().encode(recovered)
    try require(try JSONDecoder().decode(ScreenEvidence.self, from: data) == recovered, "independent OCR metadata round trips")
    print("DARVIS_OCR_CROSS_CHECK_OK")
}
