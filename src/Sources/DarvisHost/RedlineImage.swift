import Foundation
import CoreGraphics
import DarvisCore

public enum RedlineImage {
    static let ink = CGColor(srgbRed: 0.89, green: 0.16, blue: 0.16, alpha: 1)
    static let edge = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85)

    public static func render(screen: CGImage, display: CGRect, crop: CGRect, mark: [CGPoint], number: Int) throws -> Data {
        guard !mark.isEmpty, crop.width >= 1, crop.height >= 1 else { throw DarvisError.transport("리드라인 사진 만들기 실패") }
        let scaleX = CGFloat(screen.width) / display.width, scaleY = CGFloat(screen.height) / display.height
        let pixels = CGRect(x: (crop.minX - display.minX) * scaleX, y: (crop.minY - display.minY) * scaleY,
                            width: crop.width * scaleX, height: crop.height * scaleY).integral
        guard let cropped = screen.cropping(to: pixels) else { throw DarvisError.transport("리드라인 사진 잘라 내기 실패") }
        let size = RedlineFrame.outputSize(points: crop.size, scale: scaleX)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw DarvisError.transport("리드라인 사진 만들기 실패")
        }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(origin: .zero, size: size))
        let perPoint = size.width / crop.width
        func local(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - crop.minX) * perPoint, y: size.height - (point.y - crop.minY) * perPoint)
        }
        let width = max(2, 3 * perPoint)
        context.setLineCap(.round); context.setLineJoin(.round)
        let end: CGPoint
        if Redline.isDot(mark) {
            let center = local(mark[0])
            let ring = CGRect(origin: center, size: .zero).insetBy(dx: -14 * perPoint, dy: -14 * perPoint)
            for (color, lineWidth) in [(edge, width + 2 * perPoint), (ink, width)] {
                context.setStrokeColor(color); context.setLineWidth(lineWidth); context.strokeEllipse(in: ring)
            }
            end = CGPoint(x: ring.maxX - 4 * perPoint, y: ring.minY + 4 * perPoint)
        } else {
            let path = CGMutablePath()
            path.addLines(between: mark.map(local))
            for (color, lineWidth) in [(edge, width + 2 * perPoint), (ink, width)] {
                context.addPath(path); context.setStrokeColor(color); context.setLineWidth(lineWidth); context.strokePath()
            }
            end = local(mark[mark.count - 1])
        }
        badge(number, at: end, radius: 11 * perPoint, size: size, in: context)
        guard let image = context.makeImage() else { throw DarvisError.transport("리드라인 사진 만들기 실패") }
        return try PointingImage.png(image)
    }

    public static func composite(live: CGImage, display: CGRect, frozen: CGImage, frame: CGRect) throws -> CGImage {
        let scaleX = CGFloat(live.width) / display.width, scaleY = CGFloat(live.height) / display.height
        guard let context = CGContext(data: nil, width: live.width, height: live.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw DarvisError.transport("리드라인 사진 만들기 실패")
        }
        context.interpolationQuality = .high
        context.draw(live, in: CGRect(x: 0, y: 0, width: live.width, height: live.height))
        let held = CGRect(x: (frame.minX - display.minX) * scaleX, y: CGFloat(live.height) - (frame.maxY - display.minY) * scaleY,
                          width: frame.width * scaleX, height: frame.height * scaleY)
        context.draw(frozen, in: held)
        guard let image = context.makeImage() else { throw DarvisError.transport("리드라인 사진 만들기 실패") }
        return image
    }

    public static func stitch(_ tiles: [(image: CGImage, display: CGRect)], area: CGRect) throws -> CGImage {
        let scale = tiles.map { CGFloat($0.image.width) / max(1, $0.display.width) }.max() ?? 1
        guard !tiles.isEmpty, area.width >= 1, area.height >= 1,
              let context = CGContext(data: nil, width: Int((area.width * scale).rounded()), height: Int((area.height * scale).rounded()),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw DarvisError.transport("리드라인 사진 만들기 실패")
        }
        context.interpolationQuality = .high
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        for tile in tiles {
            context.draw(tile.image, in: CGRect(x: (tile.display.minX - area.minX) * scale, y: (area.maxY - tile.display.maxY) * scale,
                                                width: tile.display.width * scale, height: tile.display.height * scale))
        }
        guard let image = context.makeImage() else { throw DarvisError.transport("리드라인 사진 만들기 실패") }
        return image
    }

    static func badge(_ number: Int, at point: CGPoint, radius: CGFloat, size: CGSize, in context: CGContext) {
        let margin = radius + 3
        let center = CGPoint(x: min(max(point.x + radius * 0.9, margin), size.width - margin),
                             y: min(max(point.y - radius * 0.9, margin), size.height - margin))
        let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.setFillColor(edge); context.fillEllipse(in: circle.insetBy(dx: -2, dy: -2))
        context.setFillColor(ink); context.fillEllipse(in: circle)
        PointingImage.draw("\(number)", centeredAt: center, size: radius * (number >= 10 ? 1.0 : 1.3),
                           color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), in: context)
    }
}
