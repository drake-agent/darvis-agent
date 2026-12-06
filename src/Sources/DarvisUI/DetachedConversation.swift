import SwiftUI
import DarvisCore

#if os(macOS)
package struct DetachedConversationView: View {
    @Bindable var model: DarvisViewModel
    @Binding var selectedTaskID: UUID?
    let dasks: DasksTurnsModel?
    let goals: [Goal]
    let offers: PlateOfferDesk?
    let onOpenDasks: ((String) -> Void)?
    let onOpenGoal: ((UUID) -> Void)?
    let onDock: () -> Void
    let onClose: () -> Void

    package init(model: DarvisViewModel, selectedTaskID: Binding<UUID?>,
                 dasks: DasksTurnsModel? = nil, goals: [Goal] = [], offers: PlateOfferDesk? = nil,
                 onOpenDasks: ((String) -> Void)? = nil, onOpenGoal: ((UUID) -> Void)? = nil,
                 onDock: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.model = model
        self._selectedTaskID = selectedTaskID
        self.dasks = dasks
        self.goals = goals
        self.offers = offers
        self.onOpenDasks = onOpenDasks
        self.onOpenGoal = onOpenGoal
        self.onDock = onDock
        self.onClose = onClose
    }

    package var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.white.opacity(DarvisOpacity.edge.value)).frame(height: 1) // design-ok:
            DarvisNotchWorkspace(model: model, expanded: true, presentsPrompts: true, selectedTaskID: $selectedTaskID,
                                 dasks: dasks, goals: goals, offers: offers,
                                 onOpenDasks: onOpenDasks, onOpenGoal: onOpenGoal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .darvisPadding(.bottom, .regular)
        }
        .background(DarvisNotchStyle.canvas.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .environment(\.darvisNotch, true)
        .environment(\.darvisLongComposer, true)
    }

    private var header: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Text(verbatim: "Darvis").font(.headline)
            Spacer(minLength: 0)
            control("arrow.up.to.line", label: "노치로 돌려놓기", action: onDock)
            control("xmark", label: "창 닫기", action: onClose)
        }
        .darvisPadding(.leading, .loose)
        .darvisPadding(.trailing, .regular)
        .frame(height: DarvisTarget.minimum + DarvisSpace.compact.value)
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
    }

    private func control(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: DarvisTextSize.caption.value, weight: .semibold))
                .foregroundStyle(.darvisSecondary)
                .frame(width: 28, height: 28) // design-ok:
                .background(Circle().fill(DarvisTheme.notchSurface))
                .overlay(Circle().strokeBorder(Color.white.opacity(DarvisOpacity.edge.value)))
                .frame(width: DarvisTarget.minimum, height: DarvisTarget.minimum)
                .contentShape(Rectangle())
        }.buttonStyle(.darvisPress).accessibilityLabel(label).help(label)
    }
}

#endif

package enum DetachedConversationDock {
    package static let tearDistance: CGFloat = 56
    package static let armDepth: CGFloat = 40
    package static let defaultSize = CGSize(width: 560, height: 680)

    package static func arms(window: CGRect, visible: CGRect) -> Bool {
        window.maxY < visible.maxY - armDepth
    }

    package static func docks(window: CGRect, visible: CGRect, screen: CGRect) -> Bool {
        window.maxY >= visible.maxY - DarvisSpace.hairline.value && abs(window.midX - screen.midX) <= window.width / 2
    }

    package static func tornFrame(pointer: CGPoint, size: CGSize, headerHeight: CGFloat, visible: CGRect) -> CGRect {
        let x = min(max(pointer.x - size.width / 2, visible.minX), visible.maxX - size.width)
        let y = min(max(pointer.y + headerHeight / 2 - size.height, visible.minY), visible.maxY - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    package static func followedOrigin(pointer: CGPoint, grab: CGPoint, height: CGFloat, visible: CGRect) -> CGPoint {
        CGPoint(x: pointer.x - grab.x, y: min(pointer.y - grab.y, visible.maxY - height))
    }
}

private struct DarvisLongComposerKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    package var darvisLongComposer: Bool {
        get { self[DarvisLongComposerKey.self] }
        set { self[DarvisLongComposerKey.self] = newValue }
    }
}
