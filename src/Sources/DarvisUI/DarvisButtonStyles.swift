import SwiftUI

package enum DarvisButtonMotion {
    package static let pressDown = Animation.easeOut(duration: 0.07)
    package static let hover = Animation.easeOut(duration: 0.10)
    package static let release = Animation.interactiveSpring(response: 0.22, dampingFraction: 0.78)
}

package enum DarvisActionRole: Sendable, Equatable {
    case primary
    case secondary
    case destructive
    case ghost
}

package enum DarvisActionSize: Sendable, Equatable {
    case compact
    case regular
    case roomy
}

package enum DarvisActionShape: Sendable, Equatable {
    case chip
    case control
    case capsule
}

package struct DarvisActionButtonStyle: ButtonStyle {
    package var role: DarvisActionRole
    package var size: DarvisActionSize
    package var shape: DarvisActionShape
    package var tall: Bool
    package var pending: Bool

    package init(
        _ role: DarvisActionRole = .secondary,
        size: DarvisActionSize = .regular,
        shape: DarvisActionShape = .control,
        tall: Bool = false,
        pending: Bool = false
    ) {
        self.role = role
        self.size = size
        self.shape = shape
        self.tall = tall
        self.pending = pending
    }

    package func makeBody(configuration: Configuration) -> some View {
        ActionBody(
            configuration: configuration,
            role: role,
            size: size,
            shape: shape,
            tall: tall,
            pending: pending
        )
    }

    private struct ActionBody: View {
        let configuration: ButtonStyleConfiguration
        let role: DarvisActionRole
        let size: DarvisActionSize
        let shape: DarvisActionShape
        let tall: Bool
        let pending: Bool

        @Environment(\.colorScheme) private var scheme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
        @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
        #if os(macOS)
        @State private var hovering = false
        #endif

        private var reduced: Bool { systemReduceMotion || forcedReduceMotion }
        private var isPressed: Bool { configuration.isPressed && isEnabled }
        private var isHovered: Bool {
            #if os(macOS)
            hovering && isEnabled
            #else
            false
            #endif
        }

        private var buttonShape: AnyShape {
            switch shape {
            case .chip: AnyShape(RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous))
            case .control: AnyShape(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
            case .capsule: AnyShape(Capsule())
            }
        }

        private var horizontalSpace: DarvisSpace {
            switch size {
            case .compact: .compact
            case .regular: .regular
            case .roomy: .roomy
            }
        }

        private var verticalSpace: DarvisSpace {
            switch size {
            case .compact: .tight
            case .regular: .tight
            case .roomy: .compact
            }
        }

        private var textSize: DarvisTextSize {
            switch size {
            case .compact: .caption
            case .regular, .roomy: .callout
            }
        }

        private var foreground: Color {
            switch role {
            case .primary:
                return DarvisTheme.onAccent(for: scheme)
            case .secondary:
                return scheme == .dark
                    ? Color.white.opacity(isHovered || isPressed ? 1 : 0.9) // design-ok:
                    : Color.primary
            case .destructive:
                return DarvisTheme.error(for: scheme)
            case .ghost:
                return scheme == .dark
                    ? Color.white.opacity(isHovered || isPressed ? 1 : DarvisOpacity.secondary.value)
                    : Color.primary.opacity(isHovered || isPressed ? 1 : DarvisOpacity.secondary.value)
            }
        }

        private var backgroundFill: Color {
            let ink = scheme == .dark ? Color.white : Color.primary
            switch role {
            case .primary:
                return DarvisTheme.accent(for: scheme)
            case .secondary:
                let alpha = isPressed ? DarvisOpacity.pressed.value
                    : (isHovered ? DarvisOpacity.hover.value : DarvisOpacity.line.value)
                return ink.opacity(alpha)
            case .destructive:
                let err = DarvisTheme.error(for: scheme)
                let alpha = isPressed ? DarvisOpacity.pressed.value
                    : (isHovered ? DarvisOpacity.hover.value : DarvisOpacity.line.value)
                return err.opacity(alpha)
            case .ghost:
                let alpha = isPressed ? DarvisOpacity.hover.value
                    : (isHovered ? DarvisOpacity.edge.value : 0)
                return ink.opacity(alpha)
            }
        }

        private var borderStroke: Color {
            let ink = scheme == .dark ? Color.white : Color.primary
            switch role {
            case .primary:
                return .clear
            case .secondary:
                return ink.opacity(isHovered || isPressed ? DarvisOpacity.pressed.value : DarvisOpacity.edge.value)
            case .destructive:
                return DarvisTheme.error(for: scheme).opacity(isHovered || isPressed ? DarvisOpacity.half.value : DarvisOpacity.pressed.value)
            case .ghost:
                return isHovered || isPressed ? ink.opacity(DarvisOpacity.line.value) : .clear
            }
        }

        private var primaryBrightness: Double {
            guard role == .primary, isEnabled else { return 0 }
            if isPressed { return scheme == .dark ? -0.10 : -0.12 }
            if isHovered { return scheme == .dark ? 0.08 : -0.05 }
            return 0
        }

        @ViewBuilder private var backgroundSurface: some View {
            switch shape {
            case .chip:
                RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous).fill(backgroundFill)
            case .control:
                RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).fill(backgroundFill)
            case .capsule:
                Capsule().fill(backgroundFill)
            }
        }

        @ViewBuilder private var borderOverlay: some View {
            switch shape {
            case .chip:
                RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous).strokeBorder(borderStroke, lineWidth: 1)
            case .control:
                RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).strokeBorder(borderStroke, lineWidth: 1)
            case .capsule:
                Capsule().strokeBorder(borderStroke, lineWidth: 1)
            }
        }

        var body: some View {
            HStack(spacing: DarvisSpace.tight.value) {
                if pending {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(foreground)
                }
                configuration.label
            }
            .darvisFont(textSize, weight: role == .primary ? .semibold : .medium)
            .foregroundStyle(foreground)
            .darvisPadding(.horizontal, horizontalSpace)
            .darvisPadding(.vertical, verticalSpace)
            .frame(minHeight: tall ? DarvisTarget.minimum : nil)
            .background(backgroundSurface)
            .overlay(borderOverlay.allowsHitTesting(false))
            .contentShape(tall ? AnyShape(Rectangle()) : buttonShape)
            .brightness(primaryBrightness)
            .scaleEffect(isPressed && !reduced ? 0.97 : 1)
            .opacity(isEnabled || pending ? (reduced && isPressed ? 0.85 : 1) : DarvisOpacity.disabled.value)
            .animation(isPressed ? DarvisButtonMotion.pressDown : DarvisButtonMotion.release, value: isPressed)
            #if os(macOS)
            .animation(DarvisButtonMotion.hover, value: hovering)
            .onHover { hovering = $0 }
            #else
            .onChange(of: configuration.isPressed) { _, down in
                if down && isEnabled { PhoneHaptics.play(.tap) }
            }
            #endif
        }
    }
}

package struct DarvisIconButtonStyle: ButtonStyle {
    package var visualSize: CGFloat
    package var hitWidth: CGFloat
    package var hitHeight: CGFloat
    package var active: Bool
    package var fill: Color?
    package var ring: Color?
    package var capsule: Bool

    package init(
        visualSize: CGFloat = DarvisTarget.compactMac,
        hitWidth: CGFloat? = nil,
        hitHeight: CGFloat? = nil,
        active: Bool = false,
        fill: Color? = nil,
        ring: Color? = nil,
        capsule: Bool = false
    ) {
        self.visualSize = visualSize
        self.hitWidth = hitWidth ?? visualSize
        self.hitHeight = hitHeight ?? visualSize
        self.active = active
        self.fill = fill
        self.ring = ring
        self.capsule = capsule
    }

    package func makeBody(configuration: Configuration) -> some View {
        IconBody(
            configuration: configuration,
            visualSize: visualSize,
            hitWidth: hitWidth,
            hitHeight: hitHeight,
            active: active,
            fill: fill,
            ring: ring,
            capsule: capsule
        )
    }

    private struct IconBody: View {
        let configuration: ButtonStyleConfiguration
        let visualSize: CGFloat
        let hitWidth: CGFloat
        let hitHeight: CGFloat
        let active: Bool
        let fill: Color?
        let ring: Color?
        let capsule: Bool

        @Environment(\.colorScheme) private var scheme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
        @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
        #if os(macOS)
        @State private var hovering = false
        #endif

        private var reduced: Bool { systemReduceMotion || forcedReduceMotion }
        private var isPressed: Bool { configuration.isPressed && isEnabled }
        private var isHovered: Bool {
            #if os(macOS)
            hovering && isEnabled
            #else
            false
            #endif
        }

        private var surfaceFill: Color {
            if let fill { return fill }
            if active { return DarvisTheme.accent(for: scheme) }
            let ink = scheme == .dark ? Color.white : Color.primary
            if isPressed { return ink.opacity(DarvisOpacity.pressed.value) }
            if isHovered { return ink.opacity(DarvisOpacity.hover.value) }
            return ink.opacity(DarvisOpacity.wash.value)
        }

        private var borderColor: Color {
            if fill != nil { return .clear }
            if active { return DarvisTheme.accent(for: scheme) }
            if let ring { return ring }
            let ink = scheme == .dark ? Color.white : Color.primary
            return ink.opacity(isHovered || isPressed ? DarvisOpacity.pressed.value : DarvisOpacity.edge.value)
        }

        private var solidBrightness: Double {
            guard (fill != nil || active), isEnabled else { return 0 }
            if isPressed { return -0.10 }
            if isHovered { return 0.08 }
            return 0
        }

        @ViewBuilder private var iconBackground: some View {
            if capsule {
                Capsule().fill(surfaceFill)
            } else {
                Circle().fill(surfaceFill)
            }
        }

        @ViewBuilder private var iconBorder: some View {
            let width: CGFloat = ring == nil ? 0.5 : 1.5
            if capsule {
                Capsule().strokeBorder(borderColor, lineWidth: width)
            } else {
                Circle().strokeBorder(borderColor, lineWidth: width)
            }
        }

        var body: some View {
            configuration.label
                .frame(width: capsule ? hitWidth : visualSize, height: visualSize)
                .background(iconBackground)
                .overlay(iconBorder.allowsHitTesting(false))
                .brightness(solidBrightness)
                .scaleEffect(isPressed && !reduced ? 0.94 : 1)
                .frame(width: hitWidth, height: hitHeight)
                .contentShape(Rectangle())
                .opacity(isEnabled ? (reduced && isPressed ? 0.85 : 1) : DarvisOpacity.disabled.value)
                .animation(isPressed ? DarvisButtonMotion.pressDown : DarvisButtonMotion.release, value: isPressed)
                #if os(macOS)
                .animation(DarvisButtonMotion.hover, value: hovering)
                .onHover { hovering = $0 }
                #else
                .onChange(of: configuration.isPressed) { _, down in
                    if down && isEnabled { PhoneHaptics.play(.tap) }
                }
                #endif
        }
    }
}

package struct DarvisRowButtonStyle: ButtonStyle {
    package var cornerRadius: CGFloat
    package var selected: Bool
    package var clipsHover: Bool

    package init(cornerRadius: CGFloat = DarvisRadius.control.value, selected: Bool = false, clipsHover: Bool = true) {
        self.cornerRadius = cornerRadius
        self.selected = selected
        self.clipsHover = clipsHover
    }

    package func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, cornerRadius: cornerRadius, selected: selected, clipsHover: clipsHover)
    }

    private struct RowBody: View {
        let configuration: ButtonStyleConfiguration
        let cornerRadius: CGFloat
        let selected: Bool
        let clipsHover: Bool

        @Environment(\.colorScheme) private var scheme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
        @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
        #if os(macOS)
        @State private var hovering = false
        #endif

        private var reduced: Bool { systemReduceMotion || forcedReduceMotion }
        private var isPressed: Bool { configuration.isPressed && isEnabled }
        private var isHovered: Bool {
            #if os(macOS)
            hovering && isEnabled
            #else
            false
            #endif
        }

        private var overlayAlpha: Double {
            if isPressed { return DarvisOpacity.line.value }
            if isHovered { return DarvisOpacity.edge.value }
            return 0
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let ink = scheme == .dark ? Color.white : Color.black
            configuration.label
                .overlay {
                    if clipsHover {
                        shape
                            .fill(ink.opacity(overlayAlpha))
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(shape)
                .scaleEffect(isPressed && !reduced ? 0.985 : 1)
                .opacity(isEnabled ? 1 : DarvisOpacity.disabled.value)
                .animation(isPressed ? DarvisButtonMotion.pressDown : DarvisButtonMotion.release, value: isPressed)
                #if os(macOS)
                .animation(DarvisButtonMotion.hover, value: hovering)
                .onHover { hovering = $0 }
                #else
                .onChange(of: configuration.isPressed) { _, down in
                    if down && isEnabled { PhoneHaptics.play(.tap) }
                }
                #endif
        }
    }
}

package struct DarvisLinkButtonStyle: ButtonStyle {
    package var small: Bool
    package var tall: Bool
    package var tint: Color?

    package init(small: Bool = false, tall: Bool = false, tint: Color? = nil) {
        self.small = small
        self.tall = tall
        self.tint = tint
    }

    package func makeBody(configuration: Configuration) -> some View {
        LinkBody(configuration: configuration, small: small, tall: tall, tint: tint)
    }

    private struct LinkBody: View {
        let configuration: ButtonStyleConfiguration
        let small: Bool
        let tall: Bool
        let tint: Color?

        @Environment(\.colorScheme) private var scheme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
        @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
        #if os(macOS)
        @State private var hovering = false
        #endif

        private var reduced: Bool { systemReduceMotion || forcedReduceMotion }
        private var isPressed: Bool { configuration.isPressed && isEnabled }
        private var isHovered: Bool {
            #if os(macOS)
            hovering && isEnabled
            #else
            false
            #endif
        }

        var body: some View {
            let ink = scheme == .dark ? Color.white : Color.primary
            let pill = RoundedRectangle(cornerRadius: DarvisRadius.chip.value, style: .continuous)
            let hoverAlpha = isPressed ? DarvisOpacity.line.value : (isHovered ? DarvisOpacity.edge.value : 0)
            configuration.label
                .darvisFont(small ? .caption : .callout, weight: .medium)
                .foregroundStyle(tint ?? ink.opacity(isHovered || isPressed ? 1 : DarvisOpacity.secondary.value))
                .lineLimit(1)
                .darvisPadding(.horizontal, .compact)
                .darvisPadding(.vertical, small ? .tight : .compact)
                .frame(minHeight: tall ? DarvisTarget.minimum : DarvisTarget.compactMac)
                .background(pill.fill(ink.opacity(hoverAlpha)))
                .contentShape(Rectangle())
                .scaleEffect(isPressed && !reduced ? 0.97 : 1)
                .opacity(isEnabled ? (isPressed && reduced ? DarvisOpacity.secondary.value : 1) : DarvisOpacity.disabled.value)
                .animation(isPressed ? DarvisButtonMotion.pressDown : DarvisButtonMotion.release, value: isPressed)
                #if os(macOS)
                .animation(DarvisButtonMotion.hover, value: hovering)
                .onHover { hovering = $0 }
                #else
                .onChange(of: configuration.isPressed) { _, down in
                    if down && isEnabled { PhoneHaptics.play(.tap) }
                }
                #endif
        }
    }
}

extension ButtonStyle where Self == DarvisActionButtonStyle {
    package static func darvisAction(
        _ role: DarvisActionRole = .secondary,
        size: DarvisActionSize = .regular,
        shape: DarvisActionShape = .control,
        tall: Bool = false,
        pending: Bool = false
    ) -> DarvisActionButtonStyle {
        DarvisActionButtonStyle(role, size: size, shape: shape, tall: tall, pending: pending)
    }
}

extension ButtonStyle where Self == DarvisIconButtonStyle {
    package static func darvisIcon(
        size: CGFloat = DarvisTarget.compactMac,
        hitWidth: CGFloat? = nil,
        hitHeight: CGFloat? = nil,
        active: Bool = false,
        fill: Color? = nil,
        ring: Color? = nil,
        capsule: Bool = false
    ) -> DarvisIconButtonStyle {
        DarvisIconButtonStyle(visualSize: size, hitWidth: hitWidth, hitHeight: hitHeight, active: active, fill: fill, ring: ring, capsule: capsule)
    }
}

extension ButtonStyle where Self == DarvisRowButtonStyle {
    package static var darvisRow: DarvisRowButtonStyle { DarvisRowButtonStyle() }
    package static func darvisRow(cornerRadius: CGFloat = DarvisRadius.control.value, selected: Bool = false, clipsHover: Bool = true) -> DarvisRowButtonStyle {
        DarvisRowButtonStyle(cornerRadius: cornerRadius, selected: selected, clipsHover: clipsHover)
    }
}

extension ButtonStyle where Self == DarvisLinkButtonStyle {
    package static var darvisLink: DarvisLinkButtonStyle { DarvisLinkButtonStyle() }
    package static func darvisLink(small: Bool = false, tall: Bool = false, tint: Color? = nil) -> DarvisLinkButtonStyle {
        DarvisLinkButtonStyle(small: small, tall: tall, tint: tint)
    }
}

#if os(macOS)
struct CallRoundPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CallRoundPressBody(configuration: configuration)
    }

    private struct CallRoundPressBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        private var isPressed: Bool { configuration.isPressed && isEnabled }
        private var isHovered: Bool { hovering && isEnabled }

        var body: some View {
            configuration.label
                .brightness(isPressed ? -0.10 : (isHovered ? 0.10 : 0))
                .scaleEffect(reduceMotion || !isPressed ? 1 : 0.95)
                .opacity(isEnabled ? (reduceMotion && isPressed ? 0.8 : 1) : DarvisOpacity.disabled.value) // design-ok:
                .animation(reduceMotion ? nil : (isPressed ? DarvisButtonMotion.pressDown : DarvisButtonMotion.release), value: isPressed)
                .animation(DarvisButtonMotion.hover, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}
#endif

struct DasksPillButton: ButtonStyle {
    var primary: Bool
    var small = false
    var selected = false
    var tall = false
    func makeBody(configuration: Configuration) -> some View {
        DasksPill(configuration: configuration, primary: primary, small: small, selected: selected, tall: tall)
    }
}

private struct DasksPill: View {
    let configuration: ButtonStyleConfiguration
    let primary: Bool
    let small: Bool
    let selected: Bool
    let tall: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
    #if os(macOS)
    @State private var hovering = false
    #endif

    private var reduced: Bool { systemReduceMotion || forcedReduceMotion }
    private var isPressed: Bool { configuration.isPressed && isEnabled }
    private var isHovered: Bool {
        #if os(macOS)
        hovering && isEnabled
        #else
        false
        #endif
    }

    var body: some View {
        let ink = scheme == .dark ? Color.white : Color.primary
        let fill: Color = primary
            ? DarvisTheme.accent(for: scheme)
            : ink.opacity(isPressed ? DarvisOpacity.pressed.value : (isHovered ? DarvisOpacity.hover.value : (selected ? 0.2 : DarvisOpacity.edge.value))) // design-ok:
        let strokeAlpha: Double = primary ? 0 : (isHovered || isPressed ? 0.38 : (selected ? 0.35 : 0.2)) // design-ok:
        let primaryBrightness: Double = primary && isEnabled
            ? (isPressed ? (scheme == .dark ? -0.10 : -0.12) : (isHovered ? (scheme == .dark ? 0.08 : -0.05) : 0))
            : 0
        configuration.label
            .font(.system(small ? DasksStyle.caption : DasksStyle.body, weight: primary ? .medium : .regular))
            .foregroundStyle(primary ? DarvisTheme.onAccent(for: scheme) : ink)
            .padding(.horizontal, DarvisSpace.regular.value).padding(.vertical, small ? DarvisSpace.tight.value : DarvisSpace.compact.value)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(ink.opacity(strokeAlpha), lineWidth: 1).allowsHitTesting(false))
            .frame(minHeight: tall ? DarvisTarget.minimum : nil)
            .contentShape(tall ? AnyShape(Rectangle()) : AnyShape(Capsule()))
            .brightness(primaryBrightness)
            .scaleEffect(isPressed && !reduced ? 0.97 : 1)
            .opacity(isEnabled ? (reduced && isPressed ? 0.85 : 1) : DarvisOpacity.disabled.value) // design-ok:
            .animation(isPressed ? DarvisButtonMotion.pressDown : DarvisButtonMotion.release, value: isPressed)
            #if os(macOS)
            .animation(DarvisButtonMotion.hover, value: hovering)
            .onHover { hovering = $0 }
            #else
            .onChange(of: configuration.isPressed) { _, down in
                if down && isEnabled { PhoneHaptics.play(.tap) }
            }
            #endif
    }
}
