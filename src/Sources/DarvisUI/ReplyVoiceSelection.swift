import Foundation

package enum ReplyVoiceSelection: Equatable, Sendable {
    case cloud
    case qwen
    case system
    case none

    package static func resolve(picked: String, cloudAvailable: Bool, cortexEnabled: Bool, guest: Bool) -> ReplyVoiceSelection {
        switch picked {
        case CloudVoice.voiceID where cloudAvailable: .cloud
        case QwenSpeechOutput.voiceID where !guest: .qwen
        case ReplyVoices.system: .system
        case "": cortexEnabled && !guest ? .qwen : .none
        default: .none
        }
    }
}
