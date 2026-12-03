import AppKit
import DarvisCore
import DarvisHost

@MainActor func ocrVariationCheck(directory: URL) async throws {
    _ = NSApplication.shared
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let rows = [["AB-007", "0", "-12,050", "0.05%", "2026-12-01"],
                ["ZX-110", "3", "1,250,000", "12.5%", "2027-01-09"],
                ["Q-001", "101", "80,010", "0.5%", "2027-02-28"]]
    let extra = ["₩12,050", "−8,500", "LOT-04-009"]
    var reports = [[String: Any]]()
    for dark in [false, true] { for size in [10.0, 12.0] {
        let name = "\(dark ? "dark" : "light")-\(Int(size))pt"
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1800, pixelsHigh: 1080, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        (dark ? NSColor(calibratedWhite: 0.08, alpha: 1) : NSColor.white).setFill()
        NSRect(x: 0, y: 0, width: 1800, height: 1080).fill()
        let foreground = dark ? NSColor.white : NSColor.black
        func draw(_ text: String, x: CGFloat, top: CGFloat, font: CGFloat) {
            (text as NSString).draw(at: NSPoint(x: x, y: 1080 - top - font * 1.5), withAttributes: [.font: NSFont(name: "Arial", size: font)!, .foregroundColor: foreground])
        }
        draw("Darvis synthetic variation", x: 35, top: 25, font: 36)
        let columns: [CGFloat] = [40, 330, 560, 970, 1280]
        for (index, heading) in ["품목", "수량", "금액", "할인", "납기"].enumerated() { draw(heading, x: columns[index], top: 130, font: 28) }
        for (row, values) in rows.enumerated() {
            for (column, value) in values.enumerated() { draw(value, x: columns[column], top: CGFloat(210 + row * 95), font: size * 2) }
        }
        for (index, text) in extra.enumerated() { draw(text, x: 40 + CGFloat(index) * 480, top: 600, font: size * 2) }
        draw("AB-007: 포장 확인 후 출고", x: 40, top: 720, font: size * 2)
        NSGraphicsContext.restoreGraphicsState()
        let image = bitmap.cgImage!
        try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name + ".png"))
        let started = Date()
        let raw = try await NativeWindowReader.extract(image, title: name, step: 1, requireConfident: false)
        let read = try await NativeRegionReader.read(raw, image: image)
        try JSONEncoder().encode(read).write(to: directory.appendingPathComponent(name + ".json"))
        var expected: [(String, Double, Double)] = []
        for (row, values) in rows.enumerated() {
            for (column, value) in values.enumerated() { expected.append((value, Double(columns[column]), Double(210 + row * 95))) }
        }
        for (index, value) in extra.enumerated() { expected.append((value, Double(40 + index * 480), 600)) }
        expected.append(("AB-007: 포장 확인 후 출고", 40, 720))
        var missing = [String](), blocked = [String](), unchecked = [String](), wrong = [String]()
        var verified = 0
        for (text, x, y) in expected {
            guard let region = read.regions.first(where: { abs($0.x - x) < 25 && abs($0.y - y) < 25 }) else { missing.append(text); continue }
            if !region.isReadable { blocked.append(text); continue }
            if !NativeReadingFocus.agrees(text, region.text) { wrong.append(text + " → " + region.text) }
            else { verified += 1 }
            if region.independentText == nil || (region.independentConfidence ?? 0) < 0.85 { unchecked.append(text) }
        }
        let report: [String: Any] = ["case": name, "expected": expected.count, "verified": verified, "missing": missing, "blocked": blocked, "unchecked": unchecked, "wrongAccepted": wrong, "seconds": Date().timeIntervalSince(started), "regions": read.regions.map { ["text": $0.text, "readable": $0.isReadable] }]
        reports.append(report)
        print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), as: UTF8.self))
        try require(missing.isEmpty && unchecked.isEmpty && wrong.isEmpty, name + ": every fixture cell is either correct with independent evidence or blocked")
        try require(verified >= (size == 10 ? 16 : 17), name + ": measured coverage remains at least 16/19 (10pt) or 17/19 (12pt)")
        try require(read.regions.allSatisfy { region in
            let before = raw.regions.first { $0.id == region.id }!
            return region.confidence == before.confidence && region.x == before.x && region.y == before.y
        }, "original confidence and coordinates preserved")
        let refused = WorkArtifacts(directory: directory.appendingPathComponent(name + "-must-not-save"))
        do {
            _ = try await NativeWindowReader.approveAndSave(image, evidence: read, step: 1, artifacts: refused) { true }
            throw CheckError.failed("independently disputed cells were saved")
        } catch is DarvisError {}
        try require(!FileManager.default.fileExists(atPath: refused.directory.path), "even approval cannot persist disputed numeric cells")
    }}
    try JSONSerialization.data(withJSONObject: reports, options: [.prettyPrinted, .sortedKeys]).write(to: directory.appendingPathComponent("report.json"))
    print("DARVIS_OCR_VARIATIONS_OK_WITH_RECORDED_BLOCKED_CELLS")
}
