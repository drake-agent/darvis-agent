import DarvisCore

package enum StandingApproval {
    package static let ruleNote = "항상 허용 규칙으로 자동 허용했어요"
    package static let grantNote = "이 작업 동안 허용으로 자동 허용했어요"

    package enum Answer: Equatable, Sendable {
        case ask
        case rule
        case taskGrant

        package var recorded: (basis: AutomaticBasis, note: String)? {
            switch self {
            case .ask: nil
            case .rule: (.rule, StandingApproval.ruleNote)
            case .taskGrant: (.taskGrant, StandingApproval.grantNote)
            }
        }
    }

    package static func answer(for approval: CodexApprovalRequest, ruleMatches: Bool, standingRulesOff: Bool,
                               taskGrant: Bool) -> Answer {
        if !standingRulesOff && ruleMatches { return .rule }
        if taskGrant && approval.standingCoversFileChange { return .taskGrant }
        return .ask
    }
}
