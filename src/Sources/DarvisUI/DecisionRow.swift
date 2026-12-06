import SwiftUI

package struct DecisionAction: Identifiable {
    package var title: String
    package var accessibilityLabel: String?
    package var identifier: String?
    package var shortcut: KeyboardShortcut?
    package var isEnabled: Bool
    package var action: () -> Void
    package var id: String { title }

    package init(_ title: String, accessibilityLabel: String? = nil, identifier: String? = nil,
                 shortcut: KeyboardShortcut? = nil, isEnabled: Bool = true, action: @escaping () -> Void) {
        self.title = title; self.accessibilityLabel = accessibilityLabel; self.identifier = identifier
        self.shortcut = shortcut; self.isEnabled = isEnabled; self.action = action
    }
}

package struct DecisionRow<Leading: View, Accessory: View>: View {
    var context: String?
    var question: String?
    var buttons: DecisionButtons<Leading, Accessory>

    package init(context: String? = nil, question: String? = nil, small: Bool = false,
                 links: [DecisionAction] = [], secondary: [DecisionAction] = [], primary: DecisionAction? = nil,
                 @ViewBuilder leading: () -> Leading, @ViewBuilder accessory: () -> Accessory) {
        self.context = context; self.question = question
        buttons = DecisionButtons(small: small, links: links, secondary: secondary, primary: primary, leading: leading, accessory: accessory)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            if let context {
                Text(verbatim: context).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let question {
                Text(verbatim: question).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            }
            buttons
        }
    }
}

extension DecisionRow where Leading == EmptyView, Accessory == EmptyView {
    package init(context: String? = nil, question: String? = nil, small: Bool = false,
                 links: [DecisionAction] = [], secondary: [DecisionAction] = [], primary: DecisionAction? = nil) {
        self.init(context: context, question: question, small: small, links: links, secondary: secondary, primary: primary,
                  leading: { EmptyView() }, accessory: { EmptyView() })
    }
}

extension DecisionRow where Leading == EmptyView {
    package init(context: String? = nil, question: String? = nil, small: Bool = false,
                 links: [DecisionAction] = [], secondary: [DecisionAction] = [], primary: DecisionAction? = nil,
                 @ViewBuilder accessory: () -> Accessory) {
        self.init(context: context, question: question, small: small, links: links, secondary: secondary, primary: primary,
                  leading: { EmptyView() }, accessory: accessory)
    }
}

package struct DecisionButtons<Leading: View, Accessory: View>: View {
    var small: Bool
    var links: [DecisionAction]
    var secondary: [DecisionAction]
    var primary: DecisionAction?
    let leading: Leading
    let accessory: Accessory

    package init(small: Bool = false, links: [DecisionAction] = [], secondary: [DecisionAction] = [], primary: DecisionAction? = nil,
                 @ViewBuilder leading: () -> Leading, @ViewBuilder accessory: () -> Accessory) {
        self.small = small; self.links = links; self.secondary = secondary; self.primary = primary
        self.leading = leading(); self.accessory = accessory()
    }

    package var macTall = false
    private var tall: Bool {
        #if os(iOS)
        true
        #else
        macTall
        #endif
    }

    package var wraps = true

    package var body: some View {
        if wraps {
            ViewThatFits(in: .horizontal) {
                oneLine
                twoLines
            }
        } else {
            oneLine
        }
    }

    private var oneLine: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            linkViews
            Spacer(minLength: DarvisSpace.compact.value)
            pillViews
        }
    }

    private var twoLines: some View {
        VStack(alignment: .trailing, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Spacer(minLength: 0)
                pillViews
            }
            HStack(spacing: DarvisSpace.compact.value) {
                linkViews
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder private var linkViews: some View {
        ForEach(links) { link in
            Button(action: link.action) { Text(verbatim: link.title) }
                .buttonStyle(DecisionLinkStyle(small: small, tall: tall))
                .decisionAction(link)
        }
        leading
    }

    @ViewBuilder private var pillViews: some View {
        accessory
        ForEach(secondary) { item in
            Button(action: item.action) { Text(verbatim: item.title).lineLimit(1) }
                .buttonStyle(DasksPillButton(primary: false, small: small, tall: tall))
                .fixedSize()
                .decisionAction(item)
        }
        if let primary {
            Button(action: primary.action) { Text(verbatim: primary.title).lineLimit(1) }
                .buttonStyle(DasksPillButton(primary: true, small: small, tall: tall))
                .fixedSize()
                .decisionAction(primary)
        }
    }
}

extension DecisionButtons {
    package func wrapping(_ wraps: Bool) -> Self { var copy = self; copy.wraps = wraps; return copy }
    package func tallOnMac(_ on: Bool) -> Self { var copy = self; copy.macTall = on; return copy }
}

extension DecisionButtons where Leading == EmptyView, Accessory == EmptyView {
    package init(small: Bool = false, links: [DecisionAction] = [], secondary: [DecisionAction] = [], primary: DecisionAction? = nil) {
        self.init(small: small, links: links, secondary: secondary, primary: primary, leading: { EmptyView() }, accessory: { EmptyView() })
    }
}

extension DecisionButtons where Accessory == EmptyView {
    package init(small: Bool = false, links: [DecisionAction] = [], secondary: [DecisionAction] = [], primary: DecisionAction? = nil,
                 @ViewBuilder leading: () -> Leading) {
        self.init(small: small, links: links, secondary: secondary, primary: primary, leading: leading, accessory: { EmptyView() })
    }
}

package struct DecisionLinkStyle: ButtonStyle {
    var small = false
    var tall = false
    package init(small: Bool = false, tall: Bool = false) { self.small = small; self.tall = tall }
    package func makeBody(configuration: Configuration) -> some View {
        DecisionLinkBody(configuration: configuration, small: small, tall: tall)
    }

    private struct DecisionLinkBody: View {
        let configuration: ButtonStyleConfiguration
        let small: Bool
        let tall: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var scheme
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
            DecisionLinkLabel(small: small, tall: tall) { configuration.label }
                .foregroundStyle(isHovered || isPressed ? AnyShapeStyle(ink) : AnyShapeStyle(.secondary))
                .darvisPadding(.horizontal, .tight)
                .background(pill.fill(ink.opacity(hoverAlpha)))
                .contentShape(Rectangle())
                .scaleEffect(isPressed && !reduced ? 0.97 : 1)
                .opacity(isPressed && reduced ? DarvisOpacity.secondary.value : 1)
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

package struct DecisionLinkLabel<Content: View>: View {
    var small = false
    var tall = false
    let content: Content
    @Environment(\.isEnabled) private var isEnabled
    package init(small: Bool = false, tall: Bool = false, @ViewBuilder content: () -> Content) {
        self.small = small; self.tall = tall; self.content = content()
    }
    package var body: some View {
        content
            .font(.system(small ? DasksStyle.caption : DasksStyle.body))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .darvisPadding(.vertical, small ? .tight : .compact)
            .frame(minHeight: tall ? DarvisTarget.minimum : nil)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
    }
}

private extension View {
    func decisionAction(_ action: DecisionAction) -> some View {
        self.keyboardShortcut(action.shortcut)
            .disabled(!action.isEnabled)
            .accessibilityLabel(action.accessibilityLabel ?? action.title)
            .accessibilityIdentifier(action.identifier ?? "")
    }
}
