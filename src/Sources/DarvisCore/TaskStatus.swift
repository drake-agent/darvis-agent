import Foundation

public enum StatusWord {
    public static let waiting = "기다리는 중"
    public static let working = "일하는 중"
    public static let awaitingAnswer = "답 기다리는 중"
    public static let awaitingApproval = "허용 기다리는 중"
    public static let stopping = "멈추는 중"
    public static let done = "완료"
    public static let stopped = "멈춤"
    public static let failed = "실패"
    public static let idle = "쉬는 중"
}

public enum TaskStatus: String, Codable, Sendable, CaseIterable {
    case queued, running, awaitingInput, awaitingApproval, cancelling, cancelled, completed, failed, unknown
    public var title: String {
        switch self {
        case .queued: return StatusWord.waiting
        case .running: return StatusWord.working
        case .awaitingInput: return StatusWord.awaitingAnswer
        case .awaitingApproval: return StatusWord.awaitingApproval
        case .cancelling: return StatusWord.stopping
        case .cancelled: return StatusWord.stopped
        case .completed: return StatusWord.done
        case .failed: return StatusWord.failed
        case .unknown: return "상태 확인 필요"
        }
    }
    public var isTerminal: Bool { [.cancelled, .completed, .failed, .unknown].contains(self) }
}
