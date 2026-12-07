import SwiftUI
import DarvisCore
import DarvisUI

struct NotchControlBar: View {
    let bar: BubbleBar.Bar
    var controller: NotchPanelController
    let reduceMotion: Bool

    var body: some View {
        Group {
            if controller.hardwareNotchWidth > 0 { wings } else { row }
        }
        .frame(width: controller.size.width, height: controller.size.height, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { controller.touchBar() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var row: some View {
        HStack(spacing: NotchPanelController.liveSpacing) {
            glyph
            text.layoutPriority(1)
            Spacer(minLength: max(0, NotchPanelController.barButtonGap - 2 * NotchPanelController.liveSpacing))
            buttons
        }
        .frame(width: max(0, controller.liveContentWidth), alignment: .leading)
        .padding(.leading, controller.liveLeading)
    }

    private var wings: some View {
        HStack(spacing: 0) {
            HStack(spacing: NotchPanelController.liveSpacing) { glyph; text }
                .padding(.trailing, NotchPanelController.wingGap)
                .frame(width: max(0, controller.liveContentWidth), alignment: .trailing)
            Color.clear.frame(width: controller.hardwareNotchWidth)
            buttons
                .padding(.leading, NotchPanelController.wingGap)
                .frame(width: max(0, controller.liveContentWidth), alignment: .leading)
        }
    }

    private var glyph: some View {
        AgentGlyph(letter: bar.glyph, name: bar.glyph, size: NotchPanelController.liveGlyphSize,
                   font: .system(size: DarvisTextSize.caption.value, weight: .medium))
            .environment(\.colorScheme, .dark)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var text: some View {
        Group {
            if bar.content == .running && bar.phase == .asking {
                runningText
            } else if case .done(let done) = bar.phase, done.hasPrefix("✓") {
                HStack(spacing: 0) {
                    Image(systemName: "checkmark").foregroundStyle(DarvisTheme.success(for: .dark))
                    Text(verbatim: String(done.dropFirst()))
                }
            } else {
                Text(verbatim: BubbleBar.text(bar))
                    .truncationMode(isCommand ? .middle : .tail)
            }
        }
        .font(Font(NotchPanelController.stripFont))
        .foregroundStyle(.white)
        .lineLimit(1)
        .frame(width: controller.barTextWidth, alignment: .leading)
        .id(bar.phase)
        .transition(DarvisNotchMotion.swap(reduceMotion: reduceMotion))
        .animation(reduceMotion ? DarvisNotchMotion.reducedFade : DarvisNotchMotion.swapTiming, value: bar.phase)
        .accessibilityHidden(true)
    }

    private var isCommand: Bool {
        switch bar.content {
        case .approve: return true
        case .agentAsk(let ask): return !ask.isDecision
        default: return false
        }
    }

    private var runningText: some View {
        HStack(spacing: NotchPanelController.liveTimerGap) {
            Text(verbatim: controller.barVerb)
            TimelineView(.periodic(from: controller.barStartedAt, by: 1)) { context in
                Text(verbatim: AgentLiveCard.elapsed(context.date.timeIntervalSince(controller.barStartedAt)))
                    .font(Font(NotchPanelController.liveTimerFont))
                    .monospacedDigit()
                    .foregroundStyle(DarvisNotchStyle.tertiaryText)
            }
            .fixedSize()
        }
    }

    @ViewBuilder private var buttons: some View {
        let titles = NotchPanelController.barButtons(bar)
        if case .reply(_, let mode, _, _) = bar.content {
            NotchReplyControls(bar: bar, mode: mode, controller: controller, reduceMotion: reduceMotion)
        } else if !titles.isEmpty {
            HStack(spacing: NotchPanelController.barButtonSpacing) {
                ForEach(titles, id: \.self) { title in
                    Button { action(title) } label: { buttonTitle(title) }
                        .buttonStyle(BarButtonStyle(primary: title == "허용" || title == "열기",
                                                    width: NotchPanelController.barButtonWidth(title)))
                        .accessibilityLabel(buttonLabel(title))
                }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder private func buttonTitle(_ title: String) -> some View {
        if title == "■ 멈춤" {
            HStack(spacing: DarvisSpace.tight.value) {
                Image(systemName: "stop.fill")
                Text(verbatim: "멈춤")
            }
        } else {
            Text(verbatim: title)
        }
    }

    private func action(_ title: String) {
        switch title {
        case "허용": controller.barDecide(.accept)
        case "거절": controller.barDecide(.decline)
        case "■ 멈춤": controller.barStop()
        default: controller.barOpen()
        }
    }

    private func buttonLabel(_ title: String) -> String {
        switch title {
        case "허용": return "이번 한 번 허용"
        case "거절": return "거절"
        case "■ 멈춤": return "\(bar.kind.agentTitle) 작업 멈추기"
        default: return "패널에서 열기"
        }
    }

    private var accessibilityLabel: String {
        switch (bar.content, bar.phase) {
        case (.reply(let question, _, _, _), .asking): return "\(agentName) 질문: \(question)"
        case (.approve(let command, _, _), .asking): return "\(agentName) 실행 확인: \(command)"
        case (.agentAsk(let ask), .asking): return "\(ask.agent.name) 확인: \(ask.title ?? ask.detail)"
        case (.running, .asking): return "\(agentName) \(controller.barVerb)"
        default: return "\(agentName) \(BubbleBar.text(bar))"
        }
    }

    private var agentName: String { bar.kind.isCodingAgent ? bar.kind.agentTitle : "Darvis" }
}

private struct NotchReplyControls: View {
    let bar: BubbleBar.Bar
    let mode: BubbleBar.ReplyMode
    @Bindable var controller: NotchPanelController
    let reduceMotion: Bool
    @FocusState private var focused: Bool

    private var asking: Bool { bar.phase == .asking }

    var body: some View {
        HStack(spacing: NotchPanelController.barButtonSpacing) {
            switch mode {
            case .chips(let labels):
                if asking {
                    ForEach(labels, id: \.self) { label in
                        Button { controller.barSendReply(label) } label: { Text(verbatim: label) }
                            .buttonStyle(BarButtonStyle(primary: false, width: NotchPanelController.barButtonWidth(label)))
                            .accessibilityLabel("\(label)(으)로 답하기")
                    }
                    .transition(.opacity)
                }
            case .field:
                if asking {
                    field.transition(.opacity)
                }
                if asking {
                    send.transition(reduceMotion ? .opacity
                                    : .asymmetric(insertion: .opacity,
                                                  removal: .modifier(active: PlaneFlight(dx: 18, dy: -14, opacity: 0),
                                                                     identity: PlaneFlight(dx: 0, dy: 0, opacity: 1))))
                }
            }
        }
        .animation(reduceMotion ? DarvisNotchMotion.reducedFade : DarvisNotchMotion.strongEaseOut(duration: 0.12), value: bar.phase)
    }

    @ViewBuilder private var field: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(controller.replyTyping ? 0.2 : 0.12))
            if controller.replyTyping {
                TextField("", text: $controller.replyText, prompt: Text("답장…").foregroundStyle(DarvisNotchStyle.tertiaryText))
                    .textFieldStyle(.plain)
                    .font(Font(NotchPanelController.barButtonFont).weight(.regular))
                    .foregroundStyle(.white)
                    .focused($focused)
                    .darvisPadding(.horizontal, .regular)
                    .onChange(of: controller.replyText) { _, _ in controller.barReplyEdited() }
                    .task { focused = true }
                    .accessibilityLabel("답장")
            } else {
                Button { controller.barStartTyping() } label: {
                    Text(verbatim: "답장…")
                        .font(Font(NotchPanelController.barButtonFont).weight(.regular))
                        .foregroundStyle(DarvisNotchStyle.tertiaryText)
                        .darvisPadding(.horizontal, .regular)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .contentShape(Capsule())
                }
                .buttonStyle(.darvisPress)
                .accessibilityLabel("답장 입력")
            }
        }
        .frame(width: NotchPanelController.replyFieldWidth, height: NotchPanelController.barButtonHeight)
    }

    private var send: some View {
        Button {
            if controller.replyTyping { controller.barSendReply() } else { controller.barStartTyping() }
        } label: {
            Image(systemName: "paperplane.fill")
                .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                .foregroundStyle(.black)
                .frame(width: NotchPanelController.replySendSize, height: NotchPanelController.replySendSize)
                .background(Circle().fill(DarvisNotchStyle.accent.opacity(canSend ? 1 : DarvisOpacity.disabled.value)))
                .contentShape(Circle())
        }
        .buttonStyle(.darvisPress)
        .accessibilityLabel("답장 보내기")
    }

    private var canSend: Bool { !controller.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

private struct PlaneFlight: ViewModifier {
    let dx: CGFloat
    let dy: CGFloat
    let opacity: Double
    func body(content: Content) -> some View { content.offset(x: dx, y: dy).opacity(opacity) }
}

private struct BarButtonStyle: ButtonStyle {
    let primary: Bool
    let width: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        BarButtonBody(configuration: configuration, primary: primary, width: width)
    }

    private struct BarButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let primary: Bool
        let width: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
        @Environment(\.darvisNotchReducedMotion) private var forcedReduceMotion
        @State private var hovering = false

        private var reduced: Bool { systemReduceMotion || forcedReduceMotion }
        private var isPressed: Bool { configuration.isPressed && isEnabled }
        private var isHovered: Bool { hovering && isEnabled }

        var body: some View {
            let fill: Color = primary
                ? DarvisNotchStyle.accent
                : Color.white.opacity(isPressed ? DarvisOpacity.pressed.value : (isHovered ? 0.24 : DarvisOpacity.hover.value)) // design-ok:
            configuration.label
                .font(Font(NotchPanelController.barButtonFont))
                .foregroundStyle(primary ? Color.black : Color.white)
                .lineLimit(1)
                .frame(width: width, height: NotchPanelController.barButtonHeight)
                .background(Capsule().fill(fill))
                .overlay(Capsule().strokeBorder(Color.white.opacity(!primary && isHovered ? DarvisOpacity.pressed.value : 0), lineWidth: 1).allowsHitTesting(false))
                .contentShape(Capsule())
                .brightness(primary ? (isPressed ? -0.10 : (isHovered ? 0.08 : 0)) : 0)
                .scaleEffect(isPressed && !reduced ? 0.95 : 1)
                .opacity(isEnabled ? 1 : DarvisOpacity.disabled.value)
                .animation(isPressed ? DarvisButtonMotion.pressDown : DarvisButtonMotion.release, value: isPressed)
                .animation(DarvisButtonMotion.hover, value: hovering)
                .onHover { hovering = $0 }
        }
    }
}
