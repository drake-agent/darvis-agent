import SwiftUI
import DarvisCore

public enum PhonePrefs {
    public static let themeKey = "darvis.phone.theme"
    public static let deskFaceKey = "darvis.phone.deskFace"
    public static let deskFaceDefault = false
    public static let speechLanguageKey = "darvis.phone.speechLanguage"
    public static let answerSourceKey = "darvis.phone.answerSource"
    public static let workDetailsKey = "darvis.phone.workDetails"
    public static let hapticsKey = "darvis.phone.haptics"

    package static let themes: [(id: String, title: String)] = [("auto", "자동"), ("night", "밤"), ("day", "낮")]

    public static func speechCode(_ store: UserDefaults = .standard) -> String {
        if let stored = store.string(forKey: speechLanguageKey),
           SpeechLanguages.options.contains(where: { $0.code == stored }) {
            return stored
        }
        return SpeechLanguages.current(store)[0]
    }

    public static func speechLocale(_ store: UserDefaults = .standard) -> String {
        let code = speechCode(store)
        return SpeechLanguages.options.first { $0.code == code }?.locale ?? "ko-KR"
    }

    public static func saveSpeechCode(_ code: String, to store: UserDefaults = .standard) {
        guard SpeechLanguages.options.contains(where: { $0.code == code }) else { return }
        store.set(code, forKey: speechLanguageKey)
    }

    public static func colorScheme(_ theme: String) -> ColorScheme? {
        switch theme {
        case "auto": nil
        case "day": .light
        default: .dark
        }
    }
}

#if os(iOS)
import UIKit

public struct PhoneThemeModifier: ViewModifier {
    @AppStorage(PhonePrefs.themeKey) private var theme = "night"
    public init() {}
    public func body(content: Content) -> some View { content.preferredColorScheme(PhonePrefs.colorScheme(theme)) }
}

extension View {
    public func phoneTheme() -> some View { modifier(PhoneThemeModifier()) }
}

package enum PhoneKeyboard {
    @MainActor package static func dismiss() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

package struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    package init() {}
    package var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {  // design-ok:
                ForEach(0..<3, id: \.self) { index in
                    let phase = (t / 1.2 - Double(index) * 0.125).truncatingRemainder(dividingBy: 1)
                    let lift = reduceMotion ? 0 : max(0, sin(phase * 2 * .pi / 0.5)) * (phase < 0.5 ? 1 : 0)
                    Circle().fill(Color.secondary)
                        .frame(width: 7, height: 7)
                        .offset(y: -3.5 * lift)
                        .opacity(reduceMotion ? 0.6 : 0.35 + 0.6 * lift)
                }
            }
        }
        .frame(height: 20)
        .accessibilityElement()
        .accessibilityLabel("처리 중")
    }
}
#endif
