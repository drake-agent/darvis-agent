import Foundation

public enum CallMorphEasing: Sendable {
    public static let duration = 0.42
    public static let x1 = 0.23
    public static let y1 = 1.0
    public static let x2 = 0.32
    public static let y2 = 1.0

    public static func progress(_ linear: Double) -> Double {
        let x = min(1, max(0, linear))
        if x == 0 || x == 1 { return x }
        var t = x
        for _ in 0..<8 {
            let slope = derivativeX(t)
            if abs(slope) < 1e-6 { break }
            t = min(1, max(0, t - (sampleX(t) - x) / slope))
        }
        if abs(sampleX(t) - x) > 1e-4 { t = solveX(x) }
        return min(1, max(0, sampleY(t)))
    }

    private static func sampleX(_ t: Double) -> Double { bezier(t, p1: x1, p2: x2) }
    private static func sampleY(_ t: Double) -> Double { bezier(t, p1: y1, p2: y2) }

    private static func bezier(_ t: Double, p1: Double, p2: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t
    }

    private static func derivativeX(_ t: Double) -> Double {
        let u = 1 - t
        return 3 * u * u * x1 + 6 * u * t * (x2 - x1) + 3 * t * t * (1 - x2)
    }

    private static func solveX(_ x: Double) -> Double {
        var lo = 0.0
        var hi = 1.0
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if sampleX(mid) < x { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }
}
