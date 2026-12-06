import SwiftUI
import DarvisCore

package enum DarvisNotchLook: String, CaseIterable, Sendable {
    case black, glass
    package var title: String { self == .black ? "검정" : "유리" }
    package static let glassIntensity = Setting("darvis.notch.glassIntensity", default: 0.55)

    package static func current(_ display: DarvisNotchLookTiles.Display, defaults: UserDefaults = .standard) -> DarvisNotchLook {
        DarvisNotchLook(rawValue: display.setting.value(in: defaults)) ?? .glass
    }
}

package struct DarvisNotchLookTiles: View {
    var glassIntensity: Double
    @AppStorage(Display.notched.setting) private var notched: String
    @AppStorage(Display.plain.setting) private var plain: String
    @AppStorage(Display.external.setting) private var external: String
    @Environment(\.colorScheme) private var colorScheme
    @State private var width: CGFloat = 0
    package init(glassIntensity: Double) { self.glassIntensity = glassIntensity }

    private func selection(_ display: Display) -> Binding<String> {
        switch display { case .notched: $notched; case .plain: $plain; case .external: $external }
    }

    package enum Display: CaseIterable {
        case notched, plain, external
        var title: String {
            switch self { case .notched: "노치 있는 화면"; case .plain: "노치 없는 화면"; case .external: "외부 화면" }
        }
        var aspect: CGFloat { 1.6 }
        var folded: (width: CGFloat, height: CGFloat) {
            switch self { case .notched: (0.24, 0.085); case .plain: (0.26, 0.06); case .external: (0.16, 0.04) }
        }
        var menuBar: Bool { self != .notched }
        package var storageKey: String {
            switch self { case .notched: "darvis.notch.look.notched"; case .plain: "darvis.notch.look.plain"; case .external: "darvis.notch.look.external" }
        }
        package var setting: Setting<String> { Setting(storageKey, default: DarvisNotchLook.glass.rawValue) }
    }

    package var body: some View {
        let labelWidth: CGFloat = 36, spacing: CGFloat = 10
        let tileWidth = max(60, (width - labelWidth - spacing * 3) / 3)
        Grid(horizontalSpacing: spacing, verticalSpacing: 6) {
            GridRow {
                Color.clear.frame(width: labelWidth, height: 1)
                ForEach(Display.allCases, id: \.self) { display in
                    Text(display.title).font(.caption).foregroundStyle(.darvisSecondary).multilineTextAlignment(.center)
                        .frame(width: tileWidth)
                }
            }
            ForEach(DarvisNotchLook.allCases, id: \.self) { look in
                GridRow {
                    Text(look.title).font(.caption).foregroundStyle(.darvisSecondary)
                        .frame(width: labelWidth, alignment: .leading)
                    ForEach(Display.allCases, id: \.self) { display in
                        tile(display, look).frame(width: tileWidth, height: tileWidth / display.aspect + 6)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .darvisPadding(.regular)
    }

    private func tile(_ display: Display, _ look: DarvisNotchLook) -> some View {
        let chosen = (DarvisNotchLook(rawValue: selection(display).wrappedValue) ?? .glass) == look
        let accent = DarvisTheme.accent(for: colorScheme)
        return Button { selection(display).wrappedValue = look.rawValue } label: {
            NotchLookScreen(display: display, look: look, glassIntensity: glassIntensity)
                .darvisPadding(.tight)
                .overlay(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                    .strokeBorder(chosen ? accent : Color.secondary.opacity(0.25), lineWidth: chosen ? 2 : 1))
                .overlay(alignment: .topTrailing) {
                    if chosen {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.callout)
                            .symbolRenderingMode(.palette).foregroundStyle(colorScheme == .dark ? Color.black : Color.white, accent)
                            .darvisPadding(.compact)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(display.title) 펼친 노치 \(look.title)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct NotchLookScreen: View {
    let display: DarvisNotchLookTiles.Display
    let look: DarvisNotchLook
    let glassIntensity: Double
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.darvisReducedTransparency) private var forcedReduceTransparency

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .top) {
                wallpaper(size)
                if display.menuBar {
                    Rectangle().fill(.white.opacity(0.18)).frame(height: max(3, size.width * 0.04))
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                if look == .glass { glassShell(size) } else { blackShell(size) }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).strokeBorder(.secondary.opacity(0.35), lineWidth: 0.5))
        }
        .aspectRatio(display.aspect, contentMode: .fit)
    }

    private func wallpaper(_ size: CGSize) -> some View {
        ZStack {
            Color(white: 0.42) // design-ok:
            Rectangle().fill(.white.opacity(0.35))
                .frame(width: size.width * 0.25, height: size.height * 3)
                .rotationEffect(.degrees(25))
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func blackShell(_ size: CGSize) -> some View {
        let width = size.width * 0.78, height = size.height * 0.72
        return ZStack(alignment: .top) {
            DarvisNotchShape().fill(.black)
            DarvisNotchShape.edge.stroke(.white.opacity(0.28), lineWidth: 0.5)
            Capsule().fill(.white.opacity(0.7)).frame(width: width * 0.3, height: max(2, height * 0.05))
                .padding(.top, height * 0.12)
        }
        .frame(width: width, height: height)
    }

    private func glassShell(_ size: CGSize) -> some View {
        let width = size.width * 0.78, height = size.height * 0.72
        let reduced = systemReduceTransparency || forcedReduceTransparency
        return ZStack(alignment: .top) {
            if reduced {
                DarvisNotchShape().fill(DarvisNotchStyle.surface)
            } else {
                wallpaper(size).blur(radius: 4)
                    .frame(width: width, height: height, alignment: .top).clipShape(DarvisNotchShape())
                DarvisNotchShape().fill(DarvisNotchStyle.canvas.opacity(DarvisNotchStyle.shellOpacity(glassIntensity)))
                LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: DarvisNotchStyle.blackFadeEnd(glassIntensity)),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .frame(height: height * 0.72) // design-ok:
                .frame(maxHeight: .infinity, alignment: .top)
                .mask(DarvisNotchShape())
                DarvisNotchShape.edge.stroke(.white.opacity(0.22), lineWidth: 0.5) // design-ok:
            }
            Capsule().fill(.white.opacity(0.7)).frame(width: width * 0.3, height: max(2, height * 0.05))
                .padding(.top, height * 0.12)
        }
        .frame(width: width, height: height)
    }
}
