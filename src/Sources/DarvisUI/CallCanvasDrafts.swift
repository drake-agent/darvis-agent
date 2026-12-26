#if os(macOS)
import SwiftUI
import DarvisCore

enum CallCanvasDraftMetrics {
    static let cardWidth: CGFloat = 300
    static let cardStep: CGFloat = 320
    static let cardTop: CGFloat = 760
    static let panelWidth: CGFloat = 340
    static let shownDrafts = 5
}

struct CallCanvasCardNode: View {
    let card: DasksCard
    let onOpen: ((URL) -> Void)?

    private var tint: Color {
        switch card.status {
        case "done": return CallPalette.ok
        case "doing": return CallPalette.run
        case "review": return CallPalette.corona
        case "cancelled": return CallPalette.dim
        default: return CallPalette.silver
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.tight.value) {
                Circle().fill(tint).frame(width: 7, height: 7)
                Text("카드 · \(DasksCard.statusWord(card.status))").font(.caption).foregroundStyle(CallPalette.dim)
                Spacer(minLength: 0)
                if let pr = card.pr.flatMap(URL.init(string:)), pr.scheme == "https" {
                    Button { onOpen?(pr) } label: {
                        Label("PR", systemImage: "arrow.up.right.square").font(.caption).foregroundStyle(CallPalette.silver)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("PR 열기")
                }
            }
            Text(card.titleKo ?? card.title).font(.callout).foregroundStyle(CallPalette.star)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Text(card.id).font(.caption2.monospaced()).foregroundStyle(CallPalette.dim).lineLimit(1)
        }
        .darvisPadding(.regular)
        .frame(width: CallCanvasDraftMetrics.cardWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(tint.opacity(0.6)))
        .accessibilityElement(children: .combine)
    }
}

struct CallCanvasCardRow: View {
    let cards: [DasksCard]
    @Bindable var call: CallWindowState
    let scale: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                CallCanvasCardNode(card: card, onOpen: call.onOpenLink)
                    .canvasMovable("card-\(card.id)", at: CGPoint(x: CallCanvasMetrics.origin.x + CGFloat(index) * CallCanvasDraftMetrics.cardStep,
                                                                  y: CallCanvasDraftMetrics.cardTop),
                                   store: call, scale: scale, name: card.titleKo ?? card.title)
            }
        }
    }
}

struct CallCanvasDraftPanel: View {
    @Bindable var call: CallWindowState

    var body: some View {
        let drafts = call.canvasBoard?.drafts ?? []
        let batch = call.canvasBoard?.pendingBatch
        if !drafts.isEmpty || batch != nil {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                if let batch {
                    Text("카드 \(batch.cards.count)장 만들기").font(.callout.weight(.semibold)).foregroundStyle(CallPalette.star)
                    ForEach(batch.cards) { card in
                        Text("· \(card.title)").font(.caption).foregroundStyle(CallPalette.silver).lineLimit(1)
                    }
                    HStack(spacing: DarvisSpace.compact.value) {
                        Button("만들기") { call.onBatchApprove?() }
                            .buttonStyle(.borderedProminent).disabled(call.canvasBatchBusy)
                        Button("취소") { call.onBatchDecline?() }
                            .buttonStyle(.bordered).disabled(call.canvasBatchBusy)
                    }
                } else {
                    Text("초안 \(drafts.count)").font(.callout.weight(.semibold)).foregroundStyle(CallPalette.star)
                    ForEach(drafts.suffix(CallCanvasDraftMetrics.shownDrafts)) { draft in
                        Text("· \(draft.words)").font(.caption).foregroundStyle(CallPalette.silver).lineLimit(1)
                    }
                    Text("‘카드로 정리해’로 카드 만들기").font(.caption2).foregroundStyle(CallPalette.dim)
                }
                if let note = call.canvasBatchNote {
                    Text(note).font(.caption).foregroundStyle(CallPalette.corona).fixedSize(horizontal: false, vertical: true)
                }
            }
            .darvisPadding(.regular)
            .frame(width: CallCanvasDraftMetrics.panelWidth, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(CallPalette.panelOpaque))
            .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).strokeBorder(CallPalette.line))
        }
    }
}
#endif
