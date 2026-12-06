import Foundation

public enum ApprovalDecide {
    public enum Claim: Equatable {
        case replay
        case replayLapsed
        case conflict
        case closed
        case open(CodexApprovalRequest)
    }

    public static func claim(_ record: TaskRecord, generation: Int, submission: CodexApprovalSubmission, now: Date) -> Claim {
        if let previous = record.approvalHistory?.first(where: { $0.submission.requestID == submission.requestID }) {
            guard previous.submission == submission else { return .conflict }
            return previous.lapsed == true ? .replayLapsed : .replay
        }
        guard record.generation == generation, record.status == .awaitingApproval,
              let approval = record.pendingApproval, approval.id == submission.approvalID, approval.expiresAt > now else { return .closed }
        return .open(approval)
    }

    public enum Sent: Equatable {
        case delivered
        case lapsed
        case notSentStop
        case unknownStop
    }

    public static let pastWaitRefusal = "실행 확인 끝남 · 자동으로 다시 안 보냄"

    public static func sent(error: Error?) -> Sent {
        guard let error else { return .delivered }
        switch error {
        case DarvisError.approvalLapsed: return .lapsed
        case DarvisError.staleGeneration: return .notSentStop
        case DarvisError.unsupported(let message) where message == pastWaitRefusal: return .notSentStop
        default: return .unknownStop
        }
    }

    public static let rulesFullRefusal = "자동 허용 규칙 최대 200개 · 설정 › 권한에서 정리 후 다시"
    public static func refusedBeforeClaim(_ error: Error) -> Bool {
        error.localizedDescription == rulesFullRefusal
    }

    public static let claimGrace: TimeInterval = 30
    public static func sessionWait(expiresAt: Date, now: Date) -> Int {
        max(1, Int((expiresAt.timeIntervalSince(now) + claimGrace).rounded(.up)))
    }
}
