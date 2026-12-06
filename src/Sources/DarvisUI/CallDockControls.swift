#if os(macOS)
import SwiftUI
import DarvisCore

struct CallModeSwitch: View {
    let isWork: Bool
    var compact: Bool = false
    let onToggle: () -> Void
    @Namespace private var thumbSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            segment(title: "chat", active: !isWork, work: false)
            segment(title: "work", active: isWork, work: true)
        }
        .darvisPadding(.hairline)
        .background(Capsule().fill(CallPalette.star.opacity(DarvisOpacity.wash.value)))
        .overlay(Capsule().strokeBorder(CallPalette.line, lineWidth: 1))
        .background {
            Button("") {
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : DarvisButtonMotion.release) { onToggle() }
            }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .fixedSize()
        .help("에이전트 작업 모드 켜기/끄기 (⌘⇧W) · work: Dasks·에이전트 도구 활성화")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("에이전트 작업 모드")
    }

    private func segment(title: String, active: Bool, work: Bool) -> some View {
        let fill: Color = work ? DarvisTheme.work : CallPalette.accent
        let ink: Color = active ? (work ? DarvisTheme.notchCanvas : CallPalette.onAccent) : CallPalette.silver
        return Button {
            if !active {
                withAnimation(reduceMotion ? .easeOut(duration: 0.12) : DarvisButtonMotion.release) { onToggle() }
            }
        } label: {
            Text(verbatim: title)
                .darvisFont(.caption, weight: active ? .semibold : .regular)
                .foregroundStyle(ink)
                .darvisPadding(.horizontal, compact ? .compact : .regular)
                .frame(minHeight: compact ? DarvisSpace.loose.value : DarvisSpace.section.value)
                .background {
                    if active {
                        Capsule()
                            .fill(fill)
                            .matchedGeometryEffect(id: "call-mode-thumb", in: thumbSpace)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.darvisPress)
        .accessibilityLabel(work ? "에이전트 작업 모드 켜기" : "일반 통화 모드")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct CallNotchButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DarvisSpace.tight.value) {
                Image(systemName: "rectangle.topthird.inset.filled")
                    .darvisFont(.caption, weight: .medium)
                Text("노치로")
                    .darvisFont(.caption, weight: .medium)
            }
            .foregroundStyle(hovering ? CallPalette.star : CallPalette.silver)
            .darvisPadding(.horizontal, .compact)
            .frame(height: 26) // design-ok:
            .background(Capsule().fill(CallPalette.star.opacity(hovering ? DarvisOpacity.hover.value : DarvisOpacity.wash.value)))
            .overlay(Capsule().strokeBorder(hovering ? CallPalette.star.opacity(DarvisOpacity.pressed.value) : CallPalette.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.darvisPress)
        .animation(DarvisButtonMotion.hover, value: hovering)
        .onHover { hovering = $0 }
        .fixedSize()
        .accessibilityLabel("노치로")
        .help("통화를 상단 노치로 올리기")
    }
}

struct CallCapsuleDock: View {
    let model: DarvisViewModel
    @Bindable var call: CallWindowState
    let compact: Bool
    let onMute: () -> Void
    let onShareScreen: () -> Void
    let onEnd: () -> Void

    var body: some View {
        HStack(spacing: DarvisSpace.tight.value) {
            dockButton(
                symbol: call.muted ? "mic.slash.fill" : "mic.fill",
                on: !call.muted,
                label: call.muted ? "마이크 켜기" : "마이크 끄기",
                action: onMute
            )
            dockButton(
                symbol: call.sharesScreen ? "eye.fill" : "eye.slash",
                on: call.sharesScreen,
                label: call.sharesScreen ? "화면 같이 보기 끄기" : "화면 같이 보기 켜기",
                action: onShareScreen
            )
            dockButton(
                symbol: "keyboard",
                on: call.showsKeyboard,
                label: call.showsKeyboard ? "글로 쓰기 닫기" : "글로 쓰기"
            ) { call.showsKeyboard.toggle() }

            if showsToolsGroup {
                dockDivider
                if let redline = call.onRedline, call.realtime == .off {
                    dockButton(
                        symbol: "pencil",
                        on: false,
                        tint: call.lightScene ? DarvisTheme.redline : DarvisTheme.redlineSoft,
                        label: "리드라인 펜 · ⌃⌥L",
                        action: redline
                    )
                }
                if !compact, let canvas = call.onCanvas {
                    dockButton(
                        symbol: "rectangle.3.group",
                        on: false,
                        label: "캔버스 열기"
                    ) { canvas(true) }
                        .overlay(alignment: .topTrailing) { CallCanvasBadge(model: model, call: call) }
                }
            }

            dockDivider

            Button(action: onEnd) {
                Image(systemName: "phone.down.fill")
                    .darvisFont(.callout, weight: .semibold)
                    .foregroundStyle(.white)
            }
            .buttonStyle(.darvisIcon(size: 36, hitWidth: 40, hitHeight: 36, fill: CallPalette.red, capsule: true)) // design-ok:
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("통화 끝내기")
            .help("통화 끝내기 · esc")
        }
        .darvisPadding(.tight)
        .background(Capsule().fill(CallPalette.panelOpaque.opacity(call.facesYou ? DarvisOpacity.secondary.value : 1)))
        .overlay(Capsule().strokeBorder(CallPalette.line, lineWidth: 1))
    }

    private var showsToolsGroup: Bool {
        (call.onRedline != nil && call.realtime == .off) || (!compact && call.onCanvas != nil)
    }

    private var dockDivider: some View {
        Rectangle()
            .fill(CallPalette.line)
            .frame(width: 1, height: 18) // design-ok:
            .darvisPadding(.horizontal, .hairline)
            .accessibilityHidden(true)
    }

    private func dockButton(
        symbol: String,
        on: Bool,
        tint: Color? = nil,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .darvisFont(.callout, weight: .medium)
                .foregroundStyle(tint ?? (on ? CallPalette.onAccent : CallPalette.star))
        }
        .buttonStyle(.darvisIcon(size: 36, hitWidth: 36, hitHeight: 36, active: on, fill: on ? CallPalette.accent : nil)) // design-ok:
        .accessibilityLabel(label)
        .help(label)
    }
}
#endif
