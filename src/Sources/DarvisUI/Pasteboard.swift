#if os(macOS)
import AppKit
#else
import UIKit
#endif

package enum Pasteboard {
    @MainActor package static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
