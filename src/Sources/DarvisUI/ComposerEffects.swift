import SwiftUI

extension View {
    package func composerEffects(listening: Bool, working: Bool, cornerRadius: Double) -> some View {
        modifier(FadingEffect(active: working && !listening) { fade in
            ComposerBeam(cornerRadius: cornerRadius, fade: fade)
        })
        .modifier(ComposerGlowEffect(listening: listening, cornerRadius: cornerRadius))
    }

    package func effectsFrozen(at time: Double) -> some View {
        environment(\.effectsFrozenTime, time)
    }
}

private struct EffectsFrozenTimeKey: EnvironmentKey {
    static let defaultValue: Double? = nil
}

extension EnvironmentValues {
    var effectsFrozenTime: Double? {
        get { self[EffectsFrozenTimeKey.self] }
        set { self[EffectsFrozenTimeKey.self] = newValue }
    }
}

struct FadingEffect<Effect: View>: ViewModifier {
    var active: Bool
    @ViewBuilder var effect: (EffectFade) -> Effect
    @State private var presence: EffectPresence

    init(active: Bool, @ViewBuilder effect: @escaping (EffectFade) -> Effect) {
        self.active = active
        self.effect = effect
        _presence = State(initialValue: EffectPresence(active: active))
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if presence.mounted {
                    effect(presence.fade).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .onAppear { presence.appear(active: active, at: Date()) }
            .onChange(of: active) { _, nowActive in
                presence.set(active: nowActive, at: Date())
                guard !nowActive else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + EffectFade.fadeOut + 0.02) { presence.settle(at: Date()) }
            }
    }
}

private struct ComposerGlowEffect: ViewModifier {
    var listening: Bool
    var cornerRadius: Double
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.modifier(FadingEffect(active: listening) { fade in
            ComposerVoiceGlow(level: { MicLevel.shared.value }, dark: colorScheme == .dark, cornerRadius: cornerRadius, fade: fade)
        })
    }
}

package struct MetalSendFace<Label: View>: View {
    var enabled: Bool
    var fill: Color
    var diameter: CGFloat
    @ViewBuilder var label: () -> Label

    package init(enabled: Bool, fill: Color, diameter: CGFloat, @ViewBuilder label: @escaping () -> Label) {
        self.enabled = enabled; self.fill = fill; self.diameter = diameter; self.label = label
    }

    package var body: some View {
        label().frame(width: diameter, height: diameter)
            .background(enabled ? fill : Color.clear, in: Circle())
    }
}

package struct NotchListeningGlow: View {
    var listening: Bool
    var width: CGFloat
    package static let height: CGFloat = 56

    package init(listening: Bool, width: CGFloat) {
        self.listening = listening
        self.width = width
    }

    package var body: some View {
        Color.clear
            .frame(width: width, height: Self.height)
            .modifier(FadingEffect(active: listening) { fade in
                ComposerVoiceGlow(level: { MicLevel.shared.value }, dark: true, cornerRadius: 0, fade: fade, filled: true)  // design-ok:
            })
            .scaleEffect(x: 1, y: -1)
            .mask {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.45),
                                       .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                               .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                       startPoint: .leading, endPoint: .trailing)
                    }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
