import Foundation

public enum CallSubmitRetry {
    public static let delays: [TimeInterval] = [0.5, 1.5, 4]

    public enum Next: Equatable, Sendable {
        case retry(after: TimeInterval)
        case park
        case fail
    }

    public static func next(afterAttempt attempt: Int, connected: Bool) -> Next {
        if attempt >= 1, attempt <= delays.count { return .retry(after: delays[attempt - 1]) }
        return connected ? .fail : .park
    }
}
