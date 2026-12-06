import SwiftUI

package enum DarvisSpace: CGFloat, CaseIterable, Sendable {
    case hairline = 2
    case tight = 4
    case compact = 8
    case regular = 12
    case roomy = 16
    case loose = 20
    case section = 24
    case gutter = 32
    case page = 40

    package var value: CGFloat { rawValue }
}

package enum DarvisRadius: CGFloat, CaseIterable, Sendable {
    case chip = 4
    case control = 8
    case field = 12
    case card = 16
    case panel = 20

    package var value: CGFloat { rawValue }
}

package enum DarvisTextSize: CGFloat, CaseIterable, Sendable {
    case caption = 11
    case callout = 12
    case body = 13
    case heading = 18
    case title = 20
    case display = 26

    package var value: CGFloat { rawValue }
}

package enum DarvisLeading: CGFloat, CaseIterable, Sendable {
    case tight = 2
    case prose = 3

    package var value: CGFloat { rawValue }
}

package enum DarvisTarget {
    package static let compactMac: CGFloat = 28
    package static let minimum: CGFloat = 44
}

package enum DarvisOpacity: Double, CaseIterable, Sendable {
    case wash = 0.06
    case edge = 0.08
    case line = 0.12
    case hover = 0.16
    case pressed = 0.24
    case disabled = 0.45
    case half = 0.5
    case secondary = 0.6

    package var value: Double { rawValue }
}

extension View {
    package func darvisPadding(_ space: DarvisSpace) -> some View {
        padding(space.value)
    }

    package func darvisPadding(_ edges: Edge.Set, _ space: DarvisSpace) -> some View {
        padding(edges, space.value)
    }

    package func darvisCorner(_ radius: DarvisRadius) -> some View {
        clipShape(RoundedRectangle(cornerRadius: radius.value, style: .continuous))
    }

    package func darvisFont(_ size: DarvisTextSize, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        font(.system(size: size.value, weight: weight, design: design))
    }
}
