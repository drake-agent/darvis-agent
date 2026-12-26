#if os(macOS)
import SwiftUI
import DarvisCore

package struct CanvasRouteChip: Identifiable, Equatable, Sendable {
    package let id: UUID
    package var nodeID: String?
    package var text: String
    package var at: Date
    package var anchor: CGPoint?

    package init(id: UUID = UUID(), nodeID: String?, text: String, at: Date = Date(), anchor: CGPoint? = nil) {
        self.id = id; self.nodeID = nodeID; self.text = text; self.at = at; self.anchor = anchor
    }

    package func faded(now: Date) -> Double {
        min(1, max(0, now.timeIntervalSince(at) / CanvasMark.fadeSeconds))
    }
}

package struct CanvasContextNote: Identifiable, Equatable, Sendable {
    package let id: UUID
    package var nodeID: String?
    package var panel: CanvasLayoutContext.Panel
    package var at: Date
    package var anchor: CGPoint?

    package init(id: UUID = UUID(), nodeID: String?, panel: CanvasLayoutContext.Panel, at: Date = Date(), anchor: CGPoint? = nil) {
        self.id = id; self.nodeID = nodeID; self.panel = panel; self.at = at; self.anchor = anchor
    }

    package func faded(now: Date) -> Double {
        min(1, max(0, now.timeIntervalSince(at) / CanvasMark.fadeSeconds))
    }
}

struct CallCanvasRouteChips: View {
    let chips: [CanvasRouteChip]
    var context: CanvasContextNote? = nil
    let nodes: [String: CanvasNodeFrame]
    let viewport: CallCanvasViewport
    let now: Date

    var body: some View {
        let shown = chips.filter { $0.faded(now: now) < 1 }
        ZStack(alignment: .topLeading) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, chip in
                let above = shown[..<index].filter { $0.nodeID == chip.nodeID }.count
                CallCanvasRouteChipView(text: chip.text)
                    .opacity(1 - chip.faded(now: now))
                    .offset(place(chip, row: above))
            }
            if let context, context.faded(now: now) < 1 {
                let probe = CanvasRouteChip(id: context.id, nodeID: context.nodeID, text: "", at: context.at, anchor: context.anchor)
                CallCanvasContextPanel(panel: context.panel)
                    .opacity(1 - context.faded(now: now))
                    .offset(place(probe, row: shown.filter { $0.nodeID == context.nodeID }.count))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func place(_ chip: CanvasRouteChip, row: Int) -> CGSize {
        let node = chip.nodeID.flatMap { nodes[$0] }
            ?? (chip.nodeID == nil ? nodes.values.filter { $0.kind == .turn }.max { $0.frame.minX < $1.frame.minX } : nil)
        guard let corner = node.map({ CGPoint(x: $0.frame.maxX, y: $0.frame.minY) }) ?? chip.anchor else {
            return CGSize(width: DarvisSpace.section.value, height: DarvisSpace.section.value)
        }
        return CGSize(width: corner.x * viewport.scale + viewport.pan.width + DarvisSpace.compact.value,
                      height: corner.y * viewport.scale + viewport.pan.height + CGFloat(row) * DarvisSpace.section.value * 1.2)
    }
}

struct CallCanvasContextPanel: View {
    let panel: CanvasLayoutContext.Panel

    static let width: CGFloat = 280

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            Text("에이전트에게 가는 맥락").font(.caption.weight(.semibold)).foregroundStyle(CallPalette.corona)
            ForEach(panel.rows) { row in
                HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.compact.value) {
                    Text(row.label).font(.caption2).foregroundStyle(CallPalette.dim)
                        .frame(width: DarvisSpace.section.value * 2.5, alignment: .leading)
                    Text(row.items).font(.caption).foregroundStyle(row.leftOut ? CallPalette.dim : CallPalette.silver)
                        .strikethrough(row.leftOut, color: CallPalette.dim)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(panel.count).font(.caption2).foregroundStyle(CallPalette.dim)
        }
        .darvisPadding(.regular)
        .frame(width: Self.width, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.line))
        .accessibilityElement(children: .combine)
    }
}

struct CallCanvasRouteChipView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold)).foregroundStyle(CallPalette.onAccent)
            .lineLimit(1).fixedSize()
            .darvisPadding(.horizontal, .compact).darvisPadding(.vertical, .tight)
            .background(Capsule().fill(CallPalette.corona))
            .accessibilityLabel(text)
    }
}
#endif
