import SwiftUI
import DarvisUI

struct NotchSpeakingRow: View {
    var model: DarvisViewModel
    var controller: NotchPanelController

    var body: some View {
        Group {
            if controller.hardwareNotchWidth > 0 { wings } else { row }
        }
        .frame(width: controller.size.width, height: controller.size.height, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.isSpeechMuted ? "답을 소리 없이 읽는 중" : "답을 읽는 중")
    }

    private var row: some View {
        HStack(spacing: 0) {
            SpeakingWave(muted: model.isSpeechMuted)
            Spacer(minLength: NotchPanelController.barButtonGap)
            buttons
        }
        .frame(width: max(0, controller.liveContentWidth), alignment: .leading)
        .padding(.leading, controller.liveLeading)
    }

    private var wings: some View {
        HStack(spacing: 0) {
            SpeakingWave(muted: model.isSpeechMuted)
                .padding(.trailing, NotchPanelController.wingGap)
                .frame(width: max(0, controller.liveContentWidth), alignment: .trailing)
            Color.clear.frame(width: controller.hardwareNotchWidth)
            buttons
                .padding(.leading, NotchPanelController.wingGap)
                .frame(width: max(0, controller.liveContentWidth), alignment: .leading)
        }
    }

    private var buttons: some View {
        HStack(spacing: NotchPanelController.speakButtonSpacing) {
            ForEach(controller.speakActions, id: \.self) { action in
                Button { controller.speakAction(action) } label: {
                    Image(systemName: action.symbol(muted: model.isSpeechMuted))
                }
                .buttonStyle(SpeakButtonStyle(stop: action == .stop, on: action == .mute && model.isSpeechMuted))
                .accessibilityLabel(action.label(muted: model.isSpeechMuted))
            }
        }
    }
}

private struct SpeakingWave: View {
    private static let heights: [CGFloat] = [6, 10, 13, 9, 5]
    let muted: Bool

    var body: some View {
        HStack(alignment: .center, spacing: DarvisSpace.hairline.value) {
            ForEach(0..<5, id: \.self) { index in
                Capsule().fill(.white)
                    .frame(width: 2.5, height: muted ? 3 : Self.heights[index])
            }
        }
        .frame(width: NotchPanelController.speakWaveWidth, height: 14)
        .opacity(muted ? 0.3 : 0.85)
        .accessibilityHidden(true)
    }
}

private struct SpeakButtonStyle: ButtonStyle {
    let stop: Bool
    let on: Bool
    func makeBody(configuration: Configuration) -> some View {
        SpeakButtonBody(configuration: configuration, light: stop || on)
    }

    private struct SpeakButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let light: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
        @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
        @State private var hovering = false

        private var reduced: Bool { systemReduceMotion || forcedReduceMotion }
        private var isPressed: Bool { configuration.isPressed && isEnabled }
        private var isHovered: Bool { hovering && isEnabled }

        var body: some View {
            let fill: Color = light
                ? DarvisNotchStyle.accent
                : Color.white.opacity(isPressed ? DarvisOpacity.pressed.value : (isHovered ? 0.24 : DarvisOpacity.hover.value)) // design-ok:
            configuration.label
                .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                .foregroundStyle(light ? Color.black : Color.white)
                .frame(width: NotchPanelController.speakButtonSize, height: NotchPanelController.speakButtonSize)
                .background(Circle().fill(fill))
                .overlay(Circle().strokeBorder(Color.white.opacity(!light && isHovered ? DarvisOpacity.pressed.value : 0), lineWidth: 1).allowsHitTesting(false))
                .brightness(light ? (isPressed ? -0.10 : (isHovered ? 0.08 : 0)) : 0)
                .scaleEffect(isPressed && !reduced ? 0.93 : 1)
                .frame(width: NotchPanelController.speakButtonHit, height: NotchPanelController.speakButtonHit)
                .contentShape(Rectangle())
                .animation(isPressed ? DarvisButtonMotion.pressDown : DarvisButtonMotion.release, value: isPressed)
                .animation(DarvisButtonMotion.hover, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}
