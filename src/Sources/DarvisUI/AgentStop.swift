import DarvisCore

package enum AgentStop {
    package static let stoppingText = "멈추는 중…"
    package static func isStopping(requested: Bool, status: TaskStatus) -> Bool {
        !status.isTerminal && (requested || status == .cancelling)
    }
}
