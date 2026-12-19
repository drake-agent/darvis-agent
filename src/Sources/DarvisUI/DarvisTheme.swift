import Foundation
import SwiftUI
import DarvisCore

package enum DarvisTheme {
    static let canvasLight = Color(red: 245/255, green: 246/255, blue: 247/255)
    package static let canvasDarkRGB = (19, 20, 23)
    package static let accentLightRGB = (20, 19, 29)
    package static let accentDarkRGB = (232, 232, 240)
    static let canvasDark = srgb(canvasDarkRGB)
    package static let accentLight = srgb(accentLightRGB)
    package static let accentDark = srgb(accentDarkRGB)
    private static func srgb(_ c: (Int, Int, Int)) -> Color {
        Color(red: Double(c.0) / 255, green: Double(c.1) / 255, blue: Double(c.2) / 255)
    }
    static let surfaceLight = Color.white
    static let surfaceDark = Color(red: 33/255, green: 36/255, blue: 41/255)
    package static let notchCanvas = Color(red: 5/255, green: 5/255, blue: 6/255)
    package static let notchSurface = Color(red: 18/255, green: 18/255, blue: 20/255)
    package static let work = Color(red: 0x6E/255, green: 0xA8/255, blue: 1)
    package static let slate = Color(red: 0x8F/255, green: 0x91/255, blue: 0xA6/255)
    package static let redlineRGB = (red: 0.89, green: 0.16, blue: 0.16)
    package static let redline = Color(red: redlineRGB.red, green: redlineRGB.green, blue: redlineRGB.blue)
    package static let redlineSoft = Color(red: 0.94, green: 0.58, blue: 0.58)

    package static let horizontalPadding: CGFloat = DarvisSpace.roomy.value
    package static let notchInset: CGFloat = DarvisSpace.section.value
    package static let sectionSpacing: CGFloat = DarvisSpace.regular.value
    package static let fieldRadius: CGFloat = DarvisRadius.field.value
    package static let fieldFill = Color.primary.opacity(0.045)
    package static let fieldEdge = Color.primary.opacity(0.08)
    package static let macTitleSize: CGFloat = DarvisTextSize.title.value
    package static let decisionHeading = Font.title3.weight(.semibold)
    package static let pairSpacing: CGFloat = DarvisSpace.tight.value
    package static let iconColumn: CGFloat = 22

    package static func canvas(for scheme: ColorScheme) -> Color {
        scheme == .dark ? canvasDark : canvasLight
    }

    package static func screen(for scheme: ColorScheme) -> Color {
        #if os(iOS)
        scheme == .dark ? notchCanvas : canvasLight
        #else
        canvas(for: scheme)
        #endif
    }

    package static func phoneSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark ? notchSurface : surfaceLight
    }

    package static func phoneSwitch(for scheme: ColorScheme) -> Color {
        scheme == .dark ? slate : accentLight
    }

    package static func cardFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? surfaceDark : surfaceLight
    }

    package static func accent(for scheme: ColorScheme) -> Color {
        scheme == .dark ? accentDark : accentLight
    }

    package static func onAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark ? canvasDark : .white
    }

    package static func attention(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 1, green: 193/255, blue: 108/255) : Color(red: 155/255, green: 91/255, blue: 0)
    }

    package static func success(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 114/255, green: 217/255, blue: 141/255) : Color(red: 40/255, green: 122/255, blue: 65/255)
    }

    package static func error(for scheme: ColorScheme) -> Color { .red }

    static func statusColor(_ status: TaskStatus, for scheme: ColorScheme) -> Color {
        switch status {
        case .queued, .awaitingInput, .awaitingApproval, .cancelling: return attention(for: scheme)
        case .running: return accent(for: scheme)
        case .cancelled: return .secondary
        case .completed: return success(for: scheme)
        case .failed: return error(for: scheme)
        case .unknown: return .secondary
        }
    }

    static func kindSymbol(_ kind: TaskKind) -> String {
        switch kind {
        case .conversation: return "bubble.left.and.bubble.right"
        case .claude: return "c.square"
        case .codex: return "x.square"
        case .acp: return "a.square"
        case .launchApp:
            return "app.badge"
        case .appControl: return "macwindow.on.rectangle"
        case .calculate:
            return "plus.forwardslash.minus"
        case .browser:
            return "globe"
        case .readPage, .readChromeTab:
            return "doc.text.magnifyingglass"
        case .research: return "text.magnifyingglass"
        case .mission: return "globe"
        case .workPlan: return "list.bullet.rectangle"
        }
    }

    static func kindTitle(_ kind: TaskKind) -> String {
        switch kind {
        case .conversation: return "대화"
        case .codex:
            return "코딩 작업"
        case .claude:
            return "코딩 작업 · Claude"
        case .acp:
            return "코딩 작업 · ACP 에이전트"
        case .launchApp:
            return "앱 열기"
        case .appControl: return "앱 제어"
        case .calculate:
            return "계산"
        case .browser:
            return "브라우저"
        case .readPage:
            return "페이지 읽기"
        case .readChromeTab:
            return "Chrome 탭"
        case .research: return "검색·비교"
        case .mission: return "임무"
        case .workPlan: return "작업 묶음"
        }
    }
}

private struct DarvisReducedTransparencyKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    package var darvisReducedTransparency: Bool {
        get { self[DarvisReducedTransparencyKey.self] }
        set { self[DarvisReducedTransparencyKey.self] = newValue }
    }
    package var darvisSolidSurface: Bool {
        accessibilityReduceTransparency || darvisReducedTransparency || colorSchemeContrast == .increased
    }
}

struct DarvisGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.darvisNotch) private var notch
    @AppStorage(DarvisNotchLook.glassIntensity) private var glassIntensity: Double
    @Environment(\.isEnabled) private var isEnabled
    var shape: S
    @Environment(\.darvisSolidSurface) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    private var intensity: Double {
        min(1, max(0, glassIntensity.isFinite ? glassIntensity : 0.55))
    }

    static func tintOpacity(_ intensity: Double) -> Double { max(0.30, 0.94 - intensity * 0.88) }

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency || !isEnabled {
            content
                .contentShape(shape)
                .background(DarvisTheme.cardFill(for: colorScheme), in: shape)
                .overlay(shape.stroke(DarvisTheme.fieldEdge, lineWidth: 0.5).allowsHitTesting(false))
                .opacity(isEnabled ? 1 : 0.55)
        } else {
            content.contentShape(shape)
                .glassEffect(notch ? Glass.regular.interactive() : Glass.clear.interactive(), in: shape)
                .background(DarvisTheme.cardFill(for: colorScheme).opacity(Self.tintOpacity(intensity)), in: shape)
                .overlay(shape.stroke(DarvisTheme.fieldEdge, lineWidth: 0.5).allowsHitTesting(false))
        }
    }
}

extension View {
    @ViewBuilder package func phoneTapTick() -> some View {
        #if os(iOS)
        simultaneousGesture(TapGesture().onEnded { PhoneHaptics.play(.tap) })
        #else
        self
        #endif
    }
}

private struct DarvisPrimaryAction: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.darvisSolidSurface) private var reduceTransparency
    var shape: ButtonBorderShape

    @ViewBuilder func body(content: Content) -> some View {
        if !isEnabled {
            content.buttonStyle(.plain)
                .foregroundStyle(Color.secondary)
                .frame(minWidth: 44, minHeight: 44)
                .background(DarvisTheme.cardFill(for: scheme), in: shape)
        } else if reduceTransparency {
            content.buttonStyle(.borderedProminent).buttonBorderShape(shape)
                .tint(DarvisTheme.accent(for: scheme))
                .foregroundStyle(isEnabled ? DarvisTheme.onAccent(for: scheme) : Color.primary)
                .phoneTapTick()
        } else {
            content.buttonStyle(.glassProminent).buttonBorderShape(shape)
                .tint(DarvisTheme.accent(for: scheme))
                .foregroundStyle(isEnabled ? DarvisTheme.onAccent(for: scheme) : Color.primary)
                .phoneTapTick()
        }
    }
}

package struct DarvisMenuActionStyle: ButtonStyle {
    package static let inset: CGFloat = 10
    package init() {}
    package func makeBody(configuration: Configuration) -> some View {
        MenuRow(configuration: configuration)
    }

    private struct MenuRow: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false
        let configuration: ButtonStyleConfiguration
        var body: some View {
            let highlighted = isEnabled && (hovering || configuration.isPressed)
            configuration.label.font(.body)
                .foregroundStyle(highlighted ? AnyShapeStyle(DarvisTheme.onAccent(for: scheme)) : AnyShapeStyle(.primary))
                .padding(.horizontal, DarvisMenuActionStyle.inset)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
                .background(highlighted ? AnyShapeStyle(DarvisTheme.accent(for: scheme)) : AnyShapeStyle(.clear),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovering = $0 }
        }
    }
}

private struct DarvisSelectionSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var selected: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius)
        content.background(selected ? DarvisTheme.accent(for: scheme).opacity(0.10) : DarvisTheme.fieldFill, in: shape)
            .overlay(shape.strokeBorder(selected ? DarvisTheme.accent(for: scheme) : DarvisTheme.fieldEdge,
                                        lineWidth: selected ? 1 : 0.5).allowsHitTesting(false))
    }
}

struct DarvisCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) { Divider() }
    }
}

private struct DarvisCanvasModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background(DarvisTheme.canvas(for: scheme))
            .tint(DarvisTheme.accent(for: scheme))
    }
}

extension View {
    package func darvisCanvas() -> some View { modifier(DarvisCanvasModifier()) }
    package func darvisPrimaryAction(shape: ButtonBorderShape = .capsule) -> some View {
        modifier(DarvisPrimaryAction(shape: shape))
    }
    package func darvisSelectionSurface(selected: Bool) -> some View {
        modifier(DarvisSelectionSurface(selected: selected))
    }
    package func darvisFieldSurface() -> some View {
        self.background(DarvisTheme.fieldFill, in: RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius))
            .overlay(RoundedRectangle(cornerRadius: DarvisTheme.fieldRadius).stroke(DarvisTheme.fieldEdge, lineWidth: 0.5).allowsHitTesting(false))
    }
    package func darvisGlass<S: Shape>(in shape: S) -> some View {
        modifier(DarvisGlassModifier(shape: shape))
    }

    package func darvisCardSurface() -> some View {
        modifier(DarvisCardSurface())
    }
}

package struct DarvisPressStyle: ButtonStyle {
    package init() {}
    package func makeBody(configuration: Configuration) -> some View {
        Pressed(label: configuration.label, isPressed: configuration.isPressed)
    }
}

package struct DarvisGlassButtonStyle<S: Shape>: ButtonStyle {
    let shape: S
    package init(_ shape: S) { self.shape = shape }
    package func makeBody(configuration: Configuration) -> some View {
        Pressed(label: configuration.label.darvisGlass(in: shape), isPressed: configuration.isPressed)
    }
}

private struct Pressed<Label: View>: View {
    let label: Label
    let isPressed: Bool
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    @Environment(\.isEnabled) private var isEnabled
    #if os(macOS)
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    #endif
    var body: some View {
        let reduced = systemReduceMotion || forcedReduceMotion
        #if os(iOS)
        label
            .scaleEffect(isPressed && !reduced ? 0.96 : 1)
            .opacity(isPressed ? 0.75 : (isEnabled ? 1 : 0.5))
            .animation(isPressed ? .easeOut(duration: 0.08) : PhoneMotion.release, value: isPressed)
            .onChange(of: isPressed) { _, down in if down && isEnabled { PhoneHaptics.play(.tap) } }
        #else
        let pressBrightness: Double = isEnabled && isPressed ? (scheme == .dark ? -0.07 : -0.09)
            : (isEnabled && hovering ? (scheme == .dark ? 0.08 : -0.04) : 0)
        label
            .brightness(pressBrightness)
            .scaleEffect(isPressed && isEnabled && !reduced ? 0.97 : 1)
            .opacity(isEnabled ? (reduced && isPressed ? 0.85 : 1) : 0.45)
            .animation(isPressed ? .easeOut(duration: 0.07) : .interactiveSpring(response: 0.22, dampingFraction: 0.78), value: isPressed)
            .animation(.easeOut(duration: 0.1), value: hovering)
            .onHover { hovering = $0 }
        #endif
    }
}

extension ButtonStyle where Self == DarvisPressStyle {
    package static var darvisPress: DarvisPressStyle { DarvisPressStyle() }
}

extension ButtonStyle {
    package static func darvisGlass<S: Shape>(_ shape: S) -> DarvisGlassButtonStyle<S> where Self == DarvisGlassButtonStyle<S> {
        DarvisGlassButtonStyle(shape)
    }
}
