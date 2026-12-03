#if os(macOS)
import AppKit
import SwiftUI
import DarvisCore

package struct CallHeardColumn: View {
    @Bindable var call: CallWindowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    package init(call: CallWindowState) { self.call = call }

    static let shownLines = 30

    package var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("들은 말").font(.body.weight(.medium)).foregroundStyle(CallPalette.star)
                    .accessibilityLabel("들은 말 \(call.heardCount)개, 보낸 말 \(call.sentCount)개")
                Spacer(minLength: 8)
            }
            .darvisPadding(.horizontal, .loose).darvisPadding(.top, .loose).darvisPadding(.bottom, .regular)
            Rectangle().fill(CallPalette.line).frame(height: 1)
            feed.frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { heardGround }
        .overlay(alignment: .leading) { Rectangle().fill(CallPalette.line).frame(width: 1) }
    }

    private var shown: [AddresseeGate.Line] {
        let lines = call.showsIgnored ? call.heard : call.heard.filter { if case .ignored = $0.state { return false }; return true }
        return Array(lines.suffix(Self.shownLines))
    }

    private var feed: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { lines.fixedSize(horizontal: false, vertical: true) }
            .clipped()
    }

    private var lines: some View {
        VStack(spacing: DarvisSpace.compact.value) {
            if shown.isEmpty {
                Text("들은 말 없음")
                    .font(.callout).foregroundStyle(CallPalette.faint).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).darvisPadding(.bottom, .compact)
            }
            ForEach(shown) { line in
                CallHeardLine(line: line, hovered: call.previewHeardHover == line.id, animates: call.animates(reduceMotion: reduceMotion),
                              onSend: { call.onHeardSend?(line.id) }, onDismiss: { call.onHeardDismiss?(line.id) })
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
            }
        }
        .darvisPadding(.horizontal, .roomy).darvisPadding(.top, .roomy).darvisPadding(.bottom, .loose)
        .frame(maxWidth: .infinity, alignment: .bottom)
        .animation(call.isStill ? nil : (reduceMotion ? DarvisNotchMotion.reducedFade : DarvisNotchMotion.strongEaseOut(duration: 0.2)),
                   value: call.heard)
    }

    @ViewBuilder private var heardGround: some View {
        if reduceTransparency {
            CallPalette.panelOpaque
        } else if call.lightScene {
            Rectangle().fill(.ultraThinMaterial).background(CallPalette.panel)
        } else {
            Rectangle().fill(.ultraThinMaterial).overlay(CallPalette.panelOpaque.opacity(0.78))
        }
    }
}

struct CallHeardLine: View {
    let line: AddresseeGate.Line
    let hovered: Bool
    let animates: Bool
    let onSend: () -> Void
    let onDismiss: () -> Void
    @State private var hovering = false

    static let ink = CallPalette.sentInk

    var body: some View {
        switch line.state {
        case .sent(let note):
            let shownNote = note == AddresseeReason.toMe ? nil : note
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                text(Self.ink)
                if shownNote != nil || line.tag != nil {
                    HStack(spacing: DarvisSpace.compact.value) {
                        if let shownNote { Circle().fill(Self.ink.opacity(0.5)).frame(width: 5, height: 5); Text(shownNote) }
                        if let tag = line.tag {
                            Text(tag).font(.callout.weight(.medium)).foregroundStyle(Self.ink.opacity(0.7))
                                .darvisPadding(.horizontal, .compact).padding(.vertical, 1)  // design-ok:
                                .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous).fill(Self.ink.opacity(0.08)))
                        }
                    }
                        .font(.callout).foregroundStyle(Self.ink.opacity(0.5)).lineLimit(1)
                }
            }
            .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
            .background(UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14,
                                               style: .continuous).fill(CallPalette.star))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("보냄: \(line.text)" + (line.tag.map { ", \($0)" } ?? ""))
        case .reply:
            text(CallPalette.star)
                .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
                .background(UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4, bottomTrailingRadius: 14, topTrailingRadius: 14,
                                                   style: .continuous).fill(CallPalette.graphite))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Darvis: \(line.text)")
        case .ignored(let reason):
            let open = hovering || hovered
            VStack(alignment: .trailing, spacing: DarvisSpace.tight.value) {
                text(open ? CallPalette.star.opacity(0.72) : CallPalette.dim).multilineTextAlignment(.trailing)
                HStack(spacing: DarvisSpace.compact.value) {
                    Text(reason).font(.callout).foregroundStyle(CallPalette.dim)
                    pill("보내기", filled: false, action: onSend)
                        .opacity(open ? 1 : 0.55)
                        .accessibilityLabel("이 말 보내기: \(line.text)")
                }
            }
            .darvisPadding(.horizontal, .tight).darvisPadding(.vertical, .hairline)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("무시함, \(reason): \(line.text)")
        case .judging:
            CallJudgingText(text: line.text, animates: animates)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .darvisPadding(.horizontal, .tight).darvisPadding(.vertical, .hairline)
                .accessibilityLabel("판단 중: \(line.text)")
        case .unsure(let reason):
            VStack(alignment: .trailing, spacing: 0) {
                text(CallPalette.star).multilineTextAlignment(.trailing)
                Text(reason).font(.callout).foregroundStyle(CallPalette.corona).darvisPadding(.top, .tight)
                HStack(spacing: DarvisSpace.compact.value) {
                    pill("아니", filled: false, action: onDismiss).accessibilityLabel("아니, 보내지 않기")
                    pill("보내기", filled: true, action: onSend).accessibilityLabel("보내기: \(line.text)")
                }
                .darvisPadding(.top, .compact)
            }
            .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .compact)
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.corona.opacity(0.45)))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("애매함, \(reason): \(line.text). 나한테 한 말이에요?")
        }
    }

    private func text(_ color: Color) -> some View {
        Text(line.text).font(.body).lineSpacing(DarvisLeading.tight.value).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    private func pill(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.callout)
                .foregroundStyle(filled ? Self.ink : CallPalette.star)
                .darvisPadding(.horizontal, .regular).darvisPadding(.vertical, .tight)
                .background(Capsule().fill(filled ? CallPalette.star : Color.clear))
                .overlay(Capsule().strokeBorder(filled ? Color.clear : CallPalette.line))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

struct CallJudgingText: View {
    let text: String
    let animates: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
            if animates { ProgressView().controlSize(.small) }
            Text(text).font(.body).lineSpacing(DarvisLeading.tight.value).multilineTextAlignment(.trailing)
                .foregroundStyle(CallPalette.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
