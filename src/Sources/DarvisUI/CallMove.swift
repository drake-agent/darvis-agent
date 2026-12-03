#if os(macOS)
import Foundation
import DarvisCore

package enum CallOpenRequest: Sendable, Equatable {
    case notch, saved
}

extension CallLayout {
    package static func opening(request: CallOpenRequest, style: CallMode.Style, desktop: Bool) -> CallLayout {
        opening(style: request == .notch ? .lite : style, desktop: desktop)
    }
}

extension CallWindowState {
    @discardableResult
    package func move(to style: CallMode.Style, desktop: Bool, defaults: UserDefaults = .standard) -> Bool {
        defaults.set(style.rawValue, forKey: CallMode.styleKey)
        let toLite = style == .lite
        guard toLite != lite else { return false }
        lite = toLite
        liteCard = .none
        self.desktop = toLite ? false : desktop
        layout = CallLayout.opening(style: style, desktop: self.desktop)
        morph = 1
        return true
    }
}
#endif
