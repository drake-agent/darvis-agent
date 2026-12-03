import Foundation
import SwiftUI
import DarvisCore

public struct PlateOfferCard: View {
    @Bindable var desk: PlateOfferDesk
    let offer: PlateOffer
    let compact: Bool

    public init(desk: PlateOfferDesk, offer: PlateOffer, compact: Bool = false) {
        self.desk = desk; self.offer = offer; self.compact = compact
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            DasksBadge(text: offer.tag)
            Text(verbatim: offer.question).font(.system(compact ? DasksStyle.body : DasksStyle.title, weight: .medium))
                .lineLimit(compact ? 3 : 4).fixedSize(horizontal: false, vertical: true)
            reason
            DecisionButtons(
                links: [DecisionAction("나중에", isEnabled: !desk.starting) { desk.later(offer.id) }],
                secondary: [DecisionAction("안 함", isEnabled: !desk.starting) { desk.never(offer.id) }],
                primary: DecisionAction("맡기기", isEnabled: canTake) { let id = offer.id; Task { await desk.take(id) } },
                leading: { EmptyView() },
                accessory: { if desk.starting { ProgressView().controlSize(.small) } })
            if offer.needsAlex {
                Text(PlateOfferDesk.approvalNote).font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.corona)
            } else if desk.alreadyStarted {
                Text("이미 맡김 · 작업 목록에서 보기").font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.dim)
            }
            if let error = desk.error {
                Text("시작 실패 · \(error)").font(.system(DasksStyle.caption)).foregroundStyle(DasksStyle.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.white)
        .padding(compact ? DarvisSpace.regular.value : DarvisSpace.roomy.value)
        .dasksGlass(radius: DarvisRadius.panel.value)
        .onAppear { desk.shown() }
        .onChange(of: offer.id) { _, _ in desk.shown() }
        .accessibilityElement(children: .contain)
    }

    private var canTake: Bool { !offer.needsAlex && !desk.alreadyStarted && !desk.starting }

    private var reason: some View {
        HStack(alignment: .firstTextBaseline, spacing: DarvisSpace.tight.value) {
            Text("왜 저인가요").font(.system(DasksStyle.caption, weight: .medium)) // copy:voice
            Text(verbatim: "· \(offer.reason)").font(.system(DasksStyle.caption))
        }
        .foregroundStyle(DasksStyle.dim)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
