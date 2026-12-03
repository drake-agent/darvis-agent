import Foundation
import DarvisCore

package enum GuestDefaults {
    package static var values: [String: Any] {
        [ModelPreferences.speechKey: ModelPreferences.Speech.mac.rawValue,
         ReplyVoices.key("ko-KR"): ReplyVoices.system,
         ReplyVoices.key("en-US"): ReplyVoices.system]
    }

    package static func register(_ defaults: UserDefaults = .standard) {
        defaults.register(defaults: values)
    }
}
