import Foundation

public enum BargeInDuck {
    public static let level: Float = 0.2
    public static let cutVoiced: Double = 0.6

    public enum Action: Equatable, Sendable {
        case duck
        case cut
        case resume
    }

    public static func decide(voiced: Double, ended: Bool, words: Bool) -> Action {
        if words || voiced >= cutVoiced { return .cut }
        return ended ? .resume : .duck
    }
}
