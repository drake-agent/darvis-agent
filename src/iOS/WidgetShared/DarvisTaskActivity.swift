import Foundation
#if canImport(ActivityKit)
import ActivityKit

struct DarvisTaskActivityAttributes: ActivityAttributes {
    enum Light: String, Codable, Hashable { case working, needsYou, done, failed }

    struct ContentState: Codable, Hashable {
        var label: String
        var word: String
        var done: Int?
        var total: Int?
        var light: Light

        var count: String? {
            guard let done, let total else { return nil }
            return "\(done)/\(total)"
        }
    }
}
#endif
