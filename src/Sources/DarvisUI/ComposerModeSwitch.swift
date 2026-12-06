import SwiftUI
import DarvisCore

struct ComposerModeSwitch: View {
    @Bindable var model: DarvisViewModel
    @Environment(\.darvisNotch) private var notch
    @Environment(\.colorScheme) private var colorScheme

    private var darkSurface: Bool { notch || colorScheme == .dark }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ComposerMode.allCases, id: \.self) { mode in
                segment(mode)
            }
        }
        .darvisPadding(.hairline)
        .background(Capsule().fill((darkSurface ? Color.white : Color.black).opacity(DarvisOpacity.edge.value)))
        #if os(macOS)
        .background {
            Button("") { model.setComposerMode(model.composerMode == .chat ? .work : .chat) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .help("chat: Darvis가 답 · work: 코딩 에이전트에게 작업 (⌘⇧W)")
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel("보내기 모드")
    }

    private func segment(_ mode: ComposerMode) -> some View {
        let on = model.composerMode == mode
        let neutralFill = (darkSurface ? Color.white : Color.black).opacity(DarvisOpacity.line.value * 2)
        let fill: Color = on ? (mode == .work ? DarvisTheme.work : neutralFill) : .clear
        let inactiveInk: Color = notch ? DarvisNotchStyle.secondaryText : .secondary
        let ink: Color = on ? (mode == .work ? DarvisTheme.notchCanvas : (darkSurface ? .white : .primary)) : inactiveInk
        return Button {
            #if os(iOS)
            if model.composerMode != mode { PhoneHaptics.play(.selection) }
            #endif
            model.setComposerMode(mode)
        } label: {
            Text(verbatim: mode.title)
                .font(.captionFloor.weight(on ? .semibold : .regular))
                .foregroundStyle(ink)
                .darvisPadding(.horizontal, .regular)
                .frame(minHeight: DarvisSpace.section.value)
                .background(Capsule().fill(fill))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode == .chat ? "chat: Darvis가 답" : "work: 코딩 에이전트에게 작업")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
