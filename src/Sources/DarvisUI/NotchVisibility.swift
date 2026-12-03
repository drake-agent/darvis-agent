import Foundation
import DarvisCore

package enum NotchVisibility {
    package static let hideInFullscreenKey = "darvis.notch.hideInFullscreen"
    package static let externalKey = "darvis.notch.external"
    package static let hideInFullscreenSetting = Setting(hideInFullscreenKey, default: true)
    package static let externalSetting = Setting(externalKey, default: External.always.rawValue)

    package enum External: String, CaseIterable, Sendable {
        case never
        case active
        case always

        package var title: String {
            switch self {
            case .never: return "말할 때만"
            case .active: return "쓸 때만"
            case .always: return "항상"
            }
        }
    }

    package static var hidesInFullscreen: Bool {
        hideInFullscreenSetting.value()
    }
    package static var external: External {
        External(rawValue: externalSetting.value()) ?? .always
    }

    package struct Use: Equatable, Sendable {
        package var listening = false
        package var speaking = false
        package var agentLive = false
        package var decision = false
        package var strip = false
        package var bar = false
        package var expanded = false

        package init(listening: Bool = false, speaking: Bool = false, agentLive: Bool = false, decision: Bool = false,
                     strip: Bool = false, bar: Bool = false, expanded: Bool = false) {
            self.listening = listening; self.speaking = speaking; self.agentLive = agentLive; self.decision = decision
            self.strip = strip; self.bar = bar; self.expanded = expanded
        }

        package static let all: [Use] = [
            Use(listening: true), Use(speaking: true), Use(agentLive: true), Use(decision: true), Use(strip: true),
            Use(bar: true), Use(expanded: true)
        ]

        package var any: Bool { listening || speaking || agentLive || decision || strip || bar || expanded }
        package var talking: Bool { listening || speaking || expanded }
    }

    package static func shows(fullscreen: Bool, external: Bool, hideInFullscreen: Bool, mode: External, use: Use) -> Bool {
        if use.expanded { return true }
        if external {
            switch mode {
            case .never: return use.talking
            case .active: return use.any
            case .always: break
            }
        }
        if fullscreen && hideInFullscreen { return use.any }
        return true
    }
}
