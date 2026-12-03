#if os(macOS)
import SwiftUI
import AppKit
import AVFoundation
import CoreImage
import DarvisCore

package enum CallLiveWord {
    package static func word(for state: DarvisCharacterState, speaking: Bool) -> String {
        if speaking { return "말하는 중" }
        switch state {
        case .listening: return "듣는 중"
        case .thinking: return "생각하는 중"
        case .speaking: return "말하는 중"
        case .needsYou: return StatusWord.awaitingApproval
        case .error: return "문제 있음"
        case .idle, .done: return "통화 중"
        }
    }
}

package struct CallLiveBadge: View {
    let state: DarvisCharacterState
    let speaking: Bool
    let showsWord: Bool

    package init(state: DarvisCharacterState, speaking: Bool, showsWord: Bool = true) {
        self.state = state; self.speaking = speaking; self.showsWord = showsWord
    }

    package var body: some View {
        let light = CallPalette.light(speaking ? .speaking : state)
        let tint = Color(red: light.red, green: light.green, blue: light.blue)
        let word = CallLiveWord.word(for: state, speaking: speaking)
        HStack(spacing: DarvisSpace.compact.value) {
            Circle().fill(tint).frame(width: 7, height: 7)
            if showsWord { Text(word).font(.callout.weight(.medium)).foregroundStyle(CallPalette.star.opacity(0.9)) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Darvis \(word)")
    }
}

package struct CallWave: View {
    let state: DarvisCharacterState
    let speaking: Bool
    let animates: Bool
    var bars = 28

    package init(state: DarvisCharacterState, speaking: Bool, animates: Bool) {
        self.state = state; self.speaking = speaking; self.animates = animates
    }

    package var body: some View {
        let listening = !speaking && state == .listening
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !animates || !listening)) { timeline in
            let t = animates ? timeline.date.timeIntervalSinceReferenceDate : 1.3
            let level: Double = listening ? (animates ? MicLevel.shared.value : 0.4) : 0
            HStack(alignment: .center, spacing: DarvisSpace.hairline.value) {
                ForEach(0..<bars, id: \.self) { index in
                    let x = Double(index) / Double(bars - 1)
                    let envelope = sin(.pi * x)
                    let wave = 0.5 + 0.5 * sin(t * 7 + Double(index) * 0.7) * cos(t * 3.1 + Double(index) * 0.23)
                    let height = level > 0.02 ? 3 + 17 * level * envelope * wave : 2
                    Capsule().fill(CallPalette.star.opacity(level > 0.02 ? 0.85 : 0.4)).frame(width: 2, height: height)
                }
            }
            .frame(height: 22)
        }
        .accessibilityHidden(true)
    }
}

package struct CallBubble: View {
    @Bindable var model: DarvisViewModel
    @Bindable var call: CallWindowState
    let faceState: DarvisCharacterState
    let darvisLine: String?
    let stateLine: String
    let timer: String
    let onMute: () -> Void
    let onEnd: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package var body: some View {
        let speaking = model.isSpeaking || call.previewSpeaking
        let light = CallPalette.light(speaking ? .speaking : faceState)
        let tint = Color(red: light.red, green: light.green, blue: light.blue)
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Circle().fill(tint).frame(width: 7, height: 7)
                Text("Darvis").font(.callout).foregroundStyle(CallPalette.dim)
                Text(CallLiveWord.word(for: faceState, speaking: speaking)).font(.callout).foregroundStyle(CallPalette.faint)
                Spacer(minLength: 4)
                Text(timer).font(.system(.callout, design: .monospaced)).foregroundStyle(CallPalette.dim)
                    .accessibilityLabel("통화 시간 \(timer)")
            }
            Text(darvisLine ?? stateLine)
                .font(.body).foregroundStyle(CallPalette.star).lineSpacing(DarvisLeading.tight.value)
                .lineLimit(2).frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)
            Spacer(minLength: 0)
            HStack(spacing: DarvisSpace.compact.value) {
                CallWave(state: faceState, speaking: speaking, animates: call.animates(reduceMotion: reduceMotion))
                Spacer(minLength: 4)
                if let move = call.onMoveCall {
                    Button { move(.lite) } label: {
                        Image(systemName: "rectangle.topthird.inset.filled").font(.system(size: DarvisTextSize.callout.value, weight: .medium))
                            .foregroundStyle(CallPalette.star).frame(width: 30, height: 30)
                            .background(Circle().fill(CallPalette.star.opacity(0.08)))
                            .overlay(Circle().strokeBorder(CallPalette.line))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("노치로")
                    .help("노치로")
                }
                if let redline = call.onRedline, call.realtime == .off {
                    Button(action: redline) {
                        Image(systemName: "pencil").font(.system(size: DarvisTextSize.callout.value, weight: .medium))
                            .foregroundStyle(CallPalette.red).frame(width: 30, height: 30)
                            .background(Circle().fill(CallPalette.star.opacity(0.08)))
                            .overlay(Circle().strokeBorder(CallPalette.red, lineWidth: 1.5))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("리드라인")
                    .help("리드라인 · ⌃⌥L")
                }
                Button(action: onMute) {
                    Image(systemName: call.muted ? "mic.slash.fill" : "mic.fill").font(.system(size: DarvisTextSize.callout.value, weight: .medium))
                        .foregroundStyle(CallPalette.star).frame(width: 30, height: 30)
                        .background(Circle().fill(CallPalette.star.opacity(0.08)))
                        .overlay(Circle().strokeBorder(CallPalette.line))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(call.muted ? "마이크 켜기" : "마이크 끄기")
                .help(call.muted ? "마이크 켜기" : "마이크 끄기")
                Button(action: onEnd) {
                    Image(systemName: "phone.down.fill").font(.system(size: DarvisTextSize.callout.value, weight: .medium))
                        .foregroundStyle(.white).frame(width: 30, height: 30)
                        .background(Circle().fill(CallPalette.red))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("통화 끝내기")
                .help("통화 끝내기 · esc")
            }
        }
        .darvisPadding(.horizontal, .roomy).darvisPadding(.vertical, .regular)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

package struct CallGlassBlur: NSViewRepresentable {
    package init() {}
    package func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }
    package func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

extension View {
    @ViewBuilder func callVideoPlate(_ on: Bool, vertical: CGFloat = 8) -> some View {
        if on {
            padding(.horizontal, 12).padding(.vertical, vertical)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panel))
        } else { self }
    }
}

#endif
