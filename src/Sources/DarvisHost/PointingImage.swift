import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import DarvisCore

public enum PointingImage {
    static let ink = CGColor(srgbRed: 0.55, green: 0.78, blue: 1.0, alpha: 1)
    static let halo = CGColor(srgbRed: 0.027, green: 0.031, blue: 0.059, alpha: 0.6)

    public static func render(screen: CGImage, display: CGRect, crop: CGRect, stroke: [CGPoint], number: Int,
                              cursor: CGPoint? = nil) throws -> Data {
        let scaleX = CGFloat(screen.width) / display.width, scaleY = CGFloat(screen.height) / display.height
        let pixels = CGRect(x: (crop.minX - display.minX) * scaleX, y: (crop.minY - display.minY) * scaleY,
                            width: crop.width * scaleX, height: crop.height * scaleY).integral
        guard let cropped = screen.cropping(to: pixels) else { throw DarvisError.transport("가리킨 곳 잘라 내기 실패") }
        let size = PointingGeometry.outputSize(points: crop.size, scale: scaleX)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw DarvisError.transport("가리킨 곳 그림 만들기 실패")
        }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(origin: .zero, size: size))
        let perPoint = size.width / crop.width
        func local(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - crop.minX) * perPoint, y: size.height - (point.y - crop.minY) * perPoint)
        }
        let width = max(3, 4 * perPoint)
        context.setLineCap(.round); context.setLineJoin(.round)
        if stroke.count > 1 {
            let path = CGMutablePath()
            path.addLines(between: stroke.map(local))
            for (color, lineWidth) in [(halo, width + 4 * perPoint), (ink, width)] {
                context.addPath(path); context.setStrokeColor(color); context.setLineWidth(lineWidth); context.strokePath()
            }
        }
        if let cursor {
            let ring = CGRect(origin: local(cursor), size: .zero).insetBy(dx: -18 * perPoint, dy: -18 * perPoint)
            for (color, lineWidth) in [(halo, width + 4 * perPoint), (ink, width)] {
                context.setStrokeColor(color); context.setLineWidth(lineWidth); context.strokeEllipse(in: ring)
            }
        }
        if let end = stroke.last, stroke.count > 1 { badge(number, at: local(end), radius: 11 * perPoint, in: context) }
        guard let image = context.makeImage() else { throw DarvisError.transport("가리킨 곳 그림 만들기 실패") }
        return try png(image)
    }

    static func badge(_ number: Int, at point: CGPoint, radius: CGFloat, in context: CGContext) {
        let center = CGPoint(x: point.x + radius * 0.9, y: point.y + radius * 0.9)
        let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.setFillColor(halo); context.fillEllipse(in: circle.insetBy(dx: -2, dy: -2))
        context.setFillColor(ink); context.fillEllipse(in: circle)
        draw("\(number)", centeredAt: center, size: radius * 1.3, color: halo.copy(alpha: 1)!, in: context)
    }

    static func draw(_ text: String, centeredAt center: CGPoint, size: CGFloat, color: CGColor, in context: CGContext) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color])
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.textPosition = CGPoint(x: center.x - bounds.midX, y: center.y - bounds.midY)
        CTLineDraw(line, context)
    }

    public static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw DarvisError.transport("그림 저장 실패")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw DarvisError.transport("그림 저장 실패") }
        return data as Data
    }

    package static func syntheticScreen(digit: Int, seed: UInt64 = 7) -> (image: CGImage, digitCenter: CGPoint) {
        let width = 1600, height = 1000
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var state = seed
        func random() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(state >> 33) / CGFloat(UInt32.max >> 1)
        }
        context.setFillColor(CGColor(srgbRed: 0.97, green: 0.96, blue: 0.93, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for _ in 0..<140 {
            context.setFillColor(CGColor(srgbRed: random(), green: random(), blue: random(), alpha: 0.55))
            context.fill(CGRect(x: random() * 1600, y: random() * 1000, width: 20 + random() * 160, height: 10 + random() * 60))
        }
        for _ in 0..<60 {
            let other = [1, 3, 4, 8, 9][Int(random() * 4.99)]
            draw("\(other)", centeredAt: CGPoint(x: random() * 1600, y: random() * 1000), size: 14 + random() * 10,
                 color: CGColor(srgbRed: 0.2, green: 0.2, blue: 0.25, alpha: 1), in: context)
        }
        let center = CGPoint(x: 800, y: 500)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: center.x - 50, y: center.y - 60, width: 100, height: 120))
        draw("\(digit)", centeredAt: center, size: 96, color: CGColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1), in: context)
        return (context.makeImage()!, CGPoint(x: center.x, y: CGFloat(height) - center.y))
    }

    package static func circleStroke(around center: CGPoint, radius: CGFloat) -> [CGPoint] {
        (0...40).map { step in
            let angle = Double(step) / 40 * 2.1 * .pi
            let wobble = 1 + 0.08 * sin(Double(step) * 1.7)
            return CGPoint(x: center.x + radius * CGFloat(cos(angle) * wobble), y: center.y + radius * CGFloat(sin(angle) * wobble) * 0.85)
        }
    }
}
