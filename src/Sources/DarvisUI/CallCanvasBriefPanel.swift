#if os(macOS)
import SwiftUI
import DarvisCore

struct CallCanvasBriefPanel: View {
    let brief: CanvasBoardBrief
    @Bindable var call: CallWindowState
    private var open: Bool { call.canvasBriefOpen }

    static let width: CGFloat = 300

    var body: some View {
        if !brief.isEmpty {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                Button { call.canvasBriefOpen.toggle() } label: {
                    HStack(spacing: DarvisSpace.tight.value) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption2).foregroundStyle(CallPalette.dim)
                        Text(CanvasBoardBrief.heading).font(.caption.weight(.semibold)).foregroundStyle(CallPalette.star)
                        Text("정한 것 \(brief.decisions.count) · 질문 \(brief.questions.count) · 지시 \(brief.instructions.count)")
                            .font(.caption2).foregroundStyle(CallPalette.dim).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(open ? "보드 브리프 접기" : "보드 브리프 펼치기")
                if open {
                    section("정한 것", brief.decisions.map(\.text))
                    section("남은 질문", brief.questions.map(\.text))
                    section("최근 지시", brief.instructions)
                }
            }
            .darvisPadding(.regular)
            .frame(width: Self.width, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.line))
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ lines: [String]) -> some View {
        if !lines.isEmpty {
            Text(title).font(.caption2).foregroundStyle(CallPalette.dim)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text("· \(line)").font(.caption).foregroundStyle(CallPalette.silver).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
