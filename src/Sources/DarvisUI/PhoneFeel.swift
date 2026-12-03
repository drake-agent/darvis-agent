#if os(iOS)
import SwiftUI

package enum PhoneMotion {
    package static let release = Animation.interactiveSpring(response: 0.28, dampingFraction: 0.7)
    package static let settle = Animation.spring(response: 0.38, dampingFraction: 0.84)
    package static let rise = Animation.spring(response: 0.42, dampingFraction: 0.86)
    package static let fade = Animation.easeOut(duration: 0.2)

    @MainActor private static var entered: Set<String> = []

    @MainActor package static func claimEntrance(_ key: String, createdAt: Date?, window: TimeInterval = 6) -> Bool {
        guard entered.insert(key).inserted else { return false }
        guard let createdAt else { return true }
        return Date().timeIntervalSince(createdAt) < window
    }
}

package struct PhoneRowPressStyle: ButtonStyle {
    var cornerRadius: CGFloat
    package init(cornerRadius: CGFloat = 14) { self.cornerRadius = cornerRadius }
    package func makeBody(configuration: Configuration) -> some View {
        Row(label: configuration.label, isPressed: configuration.isPressed, cornerRadius: cornerRadius)
    }

    private struct Row<Label: View>: View {
        let label: Label
        let isPressed: Bool
        let cornerRadius: CGFloat
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var scheme
        var body: some View {
            label
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                        .opacity(isPressed ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .scaleEffect(isPressed && !reduceMotion ? 0.98 : 1)
                .opacity(isEnabled ? 1 : 0.5)
                .animation(isPressed ? .easeOut(duration: 0.08) : PhoneMotion.release, value: isPressed)
                .onChange(of: isPressed) { _, down in if down && isEnabled { PhoneHaptics.play(.tap) } }
        }
    }
}

extension ButtonStyle where Self == PhoneRowPressStyle {
    package static var phoneRow: PhoneRowPressStyle { PhoneRowPressStyle() }
    package static func phoneRow(cornerRadius: CGFloat) -> PhoneRowPressStyle { PhoneRowPressStyle(cornerRadius: cornerRadius) }
}

package struct PhoneEntrance: ViewModifier {
    let offset: CGFloat
    let scale: CGFloat
    let anchor: UnitPoint
    @State private var shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(key: String, createdAt: Date?, offset: CGFloat, scale: CGFloat, anchor: UnitPoint) {
        self.offset = offset; self.scale = scale; self.anchor = anchor
        _shown = State(initialValue: !MainActor.assumeIsolated { PhoneMotion.claimEntrance(key, createdAt: createdAt) })
    }

    package func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : scale, anchor: anchor)
            .offset(y: shown || reduceMotion ? 0 : offset)
            .onAppear {
                guard !shown else { return }
                Task { @MainActor in
                    withAnimation(reduceMotion ? PhoneMotion.fade : PhoneMotion.rise) { shown = true }
                }
            }
    }
}

package struct PhoneAttentionEntrance: ViewModifier {
    @State private var shown: Bool
    @State private var glow = 0.0

    init(key: String) {
        _shown = State(initialValue: !MainActor.assumeIsolated { PhoneMotion.claimEntrance("attention-" + key, createdAt: nil) })
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    package func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous)
                    .strokeBorder(DarvisTheme.attention(for: scheme), lineWidth: 1.5)
                    .shadow(color: DarvisTheme.attention(for: scheme).opacity(0.6), radius: 8)
                    .padding(-6)  // design-ok:
                    .opacity(glow)
                    .allowsHitTesting(false)
            }
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 18)
            .onAppear {
                guard !shown else { return }
                Task { @MainActor in
                    withAnimation(reduceMotion ? PhoneMotion.fade : .spring(response: 0.45, dampingFraction: 0.78)) { shown = true }
                    withAnimation(.easeOut(duration: 0.25).delay(0.15)) { glow = 0.9 }
                    try? await Task.sleep(for: .milliseconds(650))
                    withAnimation(.easeInOut(duration: 0.7)) { glow = 0 }
                }
            }
    }
}

extension View {
    package func phoneEntrance(_ key: String, createdAt: Date?, offset: CGFloat = 8, scale: CGFloat = 1,
                               anchor: UnitPoint = .bottom) -> some View {
        modifier(PhoneEntrance(key: key, createdAt: createdAt, offset: offset, scale: scale, anchor: anchor))
    }

    package func phoneAttentionEntrance(_ key: String) -> some View { modifier(PhoneAttentionEntrance(key: key)) }

    package func phoneSelectionHaptic<V: Equatable>(_ value: V) -> some View {
        onChange(of: value) { _, _ in PhoneHaptics.play(.selection) }
    }
}
#endif
