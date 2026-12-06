#if os(macOS)
import SwiftUI
import AppKit
import DarvisCore

package enum CallPalette {
    package static let space = Color(red: 7 / 255, green: 8 / 255, blue: 15 / 255)
    package static let graphite = tone(night: (34, 36, 46), day: (222, 226, 218))
    package static let silver = tone(night: (201, 202, 214), day: (74, 77, 88))
    package static let star = tone(night: (243, 242, 250), day: (42, 44, 52))
    package static let corona = tone(night: (255, 182, 92), day: (168, 92, 10))
    package static let ok = tone(night: (127, 214, 155), day: (30, 122, 66))
    package static let run = tone(night: (156, 184, 255), day: (46, 82, 196))
    package static let red = tone(night: (255, 90, 82), day: (196, 44, 36))
    package static let accent = tone(night: DarvisTheme.accentDarkRGB, day: DarvisTheme.accentLightRGB)
    package static let onAccent = tone(night: DarvisTheme.canvasDarkRGB, day: (255, 255, 255))
    package static let sentInk = tone(night: (11, 12, 20), day: (246, 247, 242))
    package static let stickyFill = tone(night: (238, 214, 134), day: (246, 224, 146))
    package static let stickyInk = tone(night: (24, 22, 16), day: (28, 24, 14))
    package static let browserCursor = tone(night: (92, 200, 255), day: (14, 132, 212))

    package static let groupHues: [Color] = [
        tone(night: (181, 146, 255), day: (104, 62, 196)), tone(night: (86, 206, 214), day: (14, 116, 124)),
        tone(night: (248, 130, 188), day: (176, 44, 110)), tone(night: (214, 222, 112), day: (110, 116, 14)),
    ]

    private static func tone(night: (Int, Int, Int), day: (Int, Int, Int), nightAlpha: CGFloat = 1, dayAlpha: CGFloat = 1) -> Color {
        func color(_ c: (Int, Int, Int), _ alpha: CGFloat) -> NSColor {
            NSColor(srgbRed: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: alpha)
        }
        let nightColor = color(night, nightAlpha), dayColor = color(day, dayAlpha)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? dayColor : nightColor })
    }
    package static let line = tone(night: (243, 242, 250), day: (42, 44, 52), nightAlpha: 0.10, dayAlpha: 0.18)
    package static let dim = tone(night: (243, 242, 250), day: (42, 44, 52), nightAlpha: 0.55, dayAlpha: 0.82)
    package static let faint = tone(night: (243, 242, 250), day: (42, 44, 52), nightAlpha: 0.55, dayAlpha: 0.82)
    package static let panel = tone(night: (13, 14, 20), day: (240, 243, 236), nightAlpha: 0.92, dayAlpha: 0.86)
    package static let panelOpaque = tone(night: (13, 14, 20), day: (240, 243, 236))

    package static func light(_ state: DarvisCharacterState) -> DarvisRGB {
        switch state {
        case .idle: return DarvisRGB(red: 201 / 255, green: 202 / 255, blue: 214 / 255)
        case .listening, .thinking: return DarvisRGB(red: 156 / 255, green: 184 / 255, blue: 1)
        case .speaking: return DarvisRGB(red: 243 / 255, green: 242 / 255, blue: 250 / 255)
        case .needsYou: return DarvisRGB(red: 1, green: 182 / 255, blue: 92 / 255)
        case .done: return DarvisRGB(red: 127 / 255, green: 214 / 255, blue: 155 / 255)
        case .error: return DarvisRGB(red: 1, green: 90 / 255, blue: 82 / 255)
        }
    }
}
#endif
