import Foundation
import CoreGraphics

public struct PointAskFixture: Codable, Sendable, Equatable {
    public var width: Double
    public var height: Double
    public var targetX: Double
    public var targetY: Double
    public var targetRadius: Double
    public var marker: Double
    public var digit: String

    public init(width: Double, height: Double, targetX: Double, targetY: Double, targetRadius: Double, marker: Double, digit: String) {
        self.width = width; self.height = height; self.targetX = targetX; self.targetY = targetY
        self.targetRadius = targetRadius; self.marker = marker; self.digit = digit
    }

    public func target(in displayed: CGRect) -> (center: CGPoint, radius: CGFloat) {
        let scaleX = displayed.width / width, scaleY = displayed.height / height
        return (CGPoint(x: displayed.minX + targetX * scaleX, y: displayed.minY + targetY * scaleY), targetRadius * min(scaleX, scaleY))
    }

    public static func markerBounds(rgba: [UInt8], width: Int, height: Int, bytesPerRow: Int) -> CGRect? {
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        var hits: [(Int, Int)] = []
        for y in 0..<height {
            let row = y * bytesPerRow
            for x in 0..<width {
                let index = row + x * 4
                guard index + 2 < rgba.count else { continue }
                let red = rgba[index], green = rgba[index + 1], blue = rgba[index + 2]
                guard red > 220, green < 50, blue > 220 else { continue }
                minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y)
                hits.append((x, y))
            }
        }
        guard !hits.isEmpty, maxX > minX + 20, maxY > minY + 20 else { return nil }
        let reachX = max(2, (maxX - minX) / 20), reachY = max(2, (maxY - minY) / 20)
        let corners = [(minX, minY), (maxX, minY), (minX, maxY), (maxX, maxY)]
        let allCorners = corners.allSatisfy { corner in
            hits.contains { abs($0.0 - corner.0) <= reachX && abs($0.1 - corner.1) <= reachY }
        }
        guard allCorners else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    public static func circle(center: CGPoint, radius: CGFloat, seconds: Double = 1.0, rate: Double = 60) -> [CGPoint] {
        let count = max(8, Int(seconds * rate))
        return (0...count).map { step in
            let angle = Double(step) / Double(count) * 2.15 * .pi - .pi / 2
            return CGPoint(x: center.x + radius * CGFloat(cos(angle)), y: center.y + radius * CGFloat(sin(angle)))
        }
    }

    public static func covered(_ area: CGRect, byWindowsInFront windows: [CGRect]) -> Bool {
        windows.contains { $0.intersects(area) }
    }
}
