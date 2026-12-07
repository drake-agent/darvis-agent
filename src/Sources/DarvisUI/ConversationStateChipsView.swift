import SwiftUI
import DarvisCore

package struct ConversationStateChipStrip: View {
    let chips: [ConversationStateChip]
    let overflow: Int
    @Environment(\.colorScheme) private var colorScheme

    package init(chips: [ConversationStateChip], overflow: Int = 0) {
        self.chips = chips
        self.overflow = overflow
    }

    package var body: some View {
        StateChipFlowLayout(horizontalSpacing: DarvisSpace.compact.value, verticalSpacing: DarvisSpace.tight.value) {
            ForEach(chips) { chip in
                chipPill(chip)
            }
            if overflow > 0 {
                Text(verbatim: "+\(overflow)")
                    .font(.captionFloor.weight(.medium))
                    .foregroundStyle(.darvisSecondary)
                    .darvisPadding(.horizontal, .compact)
                    .darvisPadding(.vertical, .tight)
                    .background(DarvisTheme.fieldFill, in: Capsule())
                    .accessibilityLabel("외 \(overflow)건")
            }
        }
    }

    private func chipPill(_ chip: ConversationStateChip) -> some View {
        let tint = color(for: chip.tone)
        return HStack(spacing: DarvisSpace.tight.value) {
            Image(systemName: chip.symbol)
                .font(.captionFloor.weight(.semibold))
                .accessibilityHidden(true)
            Text(verbatim: chip.text)
                .font(.captionFloor.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .darvisPadding(.horizontal, .compact)
        .darvisPadding(.vertical, .tight)
        .background(tint.opacity(DarvisOpacity.line.value), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chip.text)
    }

    private func color(for tone: ConversationStateChip.Tone) -> Color {
        switch tone {
        case .success: DarvisTheme.success(for: colorScheme)
        case .warning: DarvisTheme.attention(for: colorScheme)
        case .error: DarvisTheme.error(for: colorScheme)
        case .neutral: DarvisTheme.accent(for: colorScheme)
        }
    }
}

private struct StateChipFlowLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
        var totalHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0 && rowWidth + horizontalSpacing + size.width > maxWidth {
                totalWidth = max(totalWidth, rowWidth)
                totalHeight += rowHeight + verticalSpacing
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth = rowWidth == 0 ? size.width : rowWidth + horizontalSpacing + size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        totalWidth = max(totalWidth, rowWidth)
        totalHeight += rowHeight
        return CGSize(width: totalWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

extension DasksTurnsModel {
    public func syncExternalAnswers(_ keys: [String], board: URL) async {
        guard enabled, !isPreview, board == self.board else { return }
        for key in keys { answeredKeys.insert(key) }
        turns.removeAll { answeredKeys.contains($0.answerKey) }
        if let id = focusedID, !turns.contains(where: { $0.id == id }) { focusedID = nil }
        await refresh()
    }
}
