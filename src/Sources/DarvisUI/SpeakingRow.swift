import Foundation

package enum SpeakingRow {
    package static let leaveDelay: Duration = .milliseconds(600)

    package enum Action: CaseIterable, Equatable, Sendable {
        case mute, stop, replay

        package func symbol(muted: Bool) -> String {
            switch self {
            case .mute: return muted ? "speaker.wave.2.fill" : "speaker.slash.fill"
            case .stop: return "stop.fill"
            case .replay: return "arrow.counterclockwise"
            }
        }

        package func label(muted: Bool) -> String {
            switch self {
            case .mute: return muted ? "음소거 해제" : "음소거"
            case .stop: return "그만 읽기"
            case .replay: return "처음부터 다시 읽기"
            }
        }
    }

    package static func actions(canMute: Bool) -> [Action] {
        canMute ? Action.allCases : Action.allCases.filter { $0 != .mute }
    }

    package enum Line: Equatable, Sendable {
        case none, breath, bar, speaking, strip, live
    }

    package static func line(breathing: Bool, bar: Bool, speaking: Bool, hovered: Bool, strip: Bool, live: Bool) -> Line {
        if breathing { return .breath }
        if bar { return .bar }
        if speaking && hovered { return .speaking }
        if strip { return .strip }
        if live { return .live }
        return .none
    }

    package static func hoverShowsRow(speaking: Bool, folded: Bool, bar: Bool) -> Bool {
        speaking && folded && !bar
    }
}
