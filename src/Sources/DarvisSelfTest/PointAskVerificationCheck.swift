import Foundation
import CoreGraphics
import ImageIO
import DarvisCore

extension SelfTest {
    static func pointAskFixtureCheck(_ png: URL) throws {
        let layout = try JSONDecoder().decode(PointAskFixture.self, from: Data(contentsOf: png.deletingPathExtension().appendingPathExtension("json")))
        guard let source = CGImageSourceCreateWithURL(png as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CheckError.failed("fixture PNG unreadable")
        }
        let width = image.width, height = image.height, row = width * 4
        var pixels = [UInt8](repeating: 0, count: row * height)
        pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let bounds = PointAskFixture.markerBounds(rgba: pixels, width: width, height: height, bytesPerRow: row)
        try require(bounds == CGRect(x: 0, y: 0, width: width, height: height) && Double(width) == layout.width,
                    "the fixture's corner markers span the whole image (\(String(describing: bounds)))")
        let target = layout.target(in: bounds!)
        var dark = 0
        for y in Int(target.center.y - target.radius)..<Int(target.center.y + target.radius) {
            for x in Int(target.center.x - target.radius)..<Int(target.center.x + target.radius) {
                let at = y * row + x * 4
                if pixels[at] < 40, pixels[at + 1] < 40, pixels[at + 2] < 50 { dark += 1 }
            }
        }
        try require(dark > 3_000, "the target area holds the big dark digit (\(dark) dark pixels)")
        print("DARVIS_POINT_ASK_FIXTURE_OK")
    }
}

extension SelfTest {
    static func pointAskVerificationCheck() throws {
        let json = #"{"width": 1200, "height": 800, "targetX": 780, "targetY": 360, "targetRadius": 120, "marker": 24, "digit": "7"}"#
        let layout = try JSONDecoder().decode(PointAskFixture.self, from: Data(json.utf8))
        let shown = layout.target(in: CGRect(x: 100, y: 200, width: 600, height: 400))
        try require(shown.center == CGPoint(x: 490, y: 380) && shown.radius == 60, "the 7 scales with the displayed image (\(shown))")
        let retina = layout.target(in: CGRect(x: 0, y: 0, width: 1200, height: 800))
        try require(retina.center == CGPoint(x: 780, y: 360) && retina.radius == 120, "at 100% the layout is unchanged")

        let width = 300, height = 200, row = width * 4
        func bitmap(skipping corner: Int? = nil) -> [UInt8] {
            var pixels = [UInt8](repeating: 230, count: row * height)
            let corners = [(40, 30), (234, 30), (40, 164), (234, 164)]
            for (index, origin) in corners.enumerated() where index != corner {
                for y in origin.1..<(origin.1 + 6) { for x in origin.0..<(origin.0 + 6) {
                    let at = y * row + x * 4
                    pixels[at] = 255; pixels[at + 1] = 0; pixels[at + 2] = 255; pixels[at + 3] = 255
                } }
            }
            return pixels
        }
        try require(PointAskFixture.markerBounds(rgba: bitmap(), width: width, height: height, bytesPerRow: row) == CGRect(x: 40, y: 30, width: 200, height: 140),
                    "the corner markers give the displayed image rectangle")
        try require(PointAskFixture.markerBounds(rgba: bitmap(skipping: 3), width: width, height: height, bytesPerRow: row) == nil,
                    "a hidden corner (image cropped or covered) is refused")
        try require(PointAskFixture.markerBounds(rgba: [UInt8](repeating: 230, count: row * height), width: width, height: height, bytesPerRow: row) == nil,
                    "no markers, no image")

        let path = PointAskFixture.circle(center: CGPoint(x: 500, y: 400), radius: 100)
        let radii = path.map { hypot($0.x - 500, $0.y - 400) }
        let first = path.first!, last = path.last!
        try require(path.count == 61 && radii.allSatisfy { abs($0 - 100) < 0.001 } && abs(first.y - 300) < 0.001
                    && hypot(last.x - first.x, last.y - first.y) < 60,
                    "the circle is 1 s at 60 Hz, on the radius, starting at the top and closing a little past it")
        var detector = StrokeDetector()
        var ended: StrokeDetector.Event?
        for (step, point) in path.enumerated() { if let event = detector.add(point, at: Double(step) / 60) { ended = event } }
        for step in 0..<30 { if let event = detector.add(last, at: 1 + Double(step) / 60) { ended = event } }
        guard case .stroke(let stroke)? = ended else { throw CheckError.failed("the verification circle ends as one stroke by dwell") }
        try require(stroke.bounds.width > 190 && stroke.bounds.height > 190, "the stroke's box covers the circle")

        try require(PointAskFixture.covered(CGRect(x: 0, y: 0, width: 10, height: 10), byWindowsInFront: [CGRect(x: 5, y: 5, width: 50, height: 50)])
                    && !PointAskFixture.covered(CGRect(x: 0, y: 0, width: 10, height: 10), byWindowsInFront: [CGRect(x: 20, y: 0, width: 50, height: 50)]),
                    "a window in front over the circled area means covered")
    }
}
