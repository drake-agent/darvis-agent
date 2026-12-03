import Foundation
import SwiftUI
import DarvisCore

@MainActor @Observable
public final class HomeDeckModel {
    public private(set) var cards: [HomeCard]
    public let dayLine: String
    public var greeting: String { HomeDeck.greeting(count: cards.count) }

    @ObservationIgnored public var act: @MainActor (HomeCard) -> Void = { _ in }
    @ObservationIgnored public var later: @MainActor (HomeCard) -> Void = { _ in }
    @ObservationIgnored public var close: @MainActor () -> Void = {}
    @ObservationIgnored public var hover: @MainActor (Bool) -> Void = { _ in }

    public init(cards: [HomeCard], dayLine: String) {
        self.cards = cards; self.dayLine = dayLine
    }

    func press(_ card: HomeCard) { act(card) }

    func putOff(_ card: HomeCard) {
        later(card)
        withAnimation(.easeOut(duration: 0.2)) { cards.removeAll { $0.id == card.id } }
        if cards.isEmpty { close() }
    }
}

public struct HomeDeckView: View {
    @Bindable var model: HomeDeckModel
    public static let cardWidth: CGFloat = 248 // design-ok:

    public init(model: HomeDeckModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.roomy.value) {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                Text(verbatim: model.dayLine)
                    .font(.system(DasksStyle.caption))
                    .foregroundStyle(DasksStyle.dim)
                Text(verbatim: model.greeting)
                    .font(.system(DasksStyle.title, weight: .semibold))
            }
            .accessibilityElement(children: .combine)
            HStack(alignment: .top, spacing: DarvisSpace.regular.value) {
                ForEach(model.cards) { card in
                    HomeCardView(card: card, act: { model.press(card) }, later: { model.putOff(card) })
                        .frame(width: Self.cardWidth)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .transition(.opacity)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Text("그대로 두면 10초 뒤 접힘")
                .font(.system(DasksStyle.caption))
                .foregroundStyle(DasksStyle.dim)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .foregroundStyle(.white)
        .darvisPadding(.section)
        .background(DarvisNotchStyle.canvas, in: RoundedRectangle(cornerRadius: DarvisRadius.panel.value, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.panel.value, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 1))
        .environment(\.colorScheme, .dark)
        .onHover { model.hover($0) }
        .homeDeckExit { model.close() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Darvis 홈"))
    }
}

struct HomeCardView: View {
    let card: HomeCard
    let act: () -> Void
    let later: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            Text(verbatim: card.source)
                .font(.system(DasksStyle.caption, weight: .medium))
                .foregroundStyle(card.kind == .goal ? DasksStyle.dim : DasksStyle.corona)
                .lineLimit(1)
            Text(verbatim: card.title)
                .font(.system(DasksStyle.body, weight: .semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !card.body.isEmpty {
                Text(verbatim: card.body)
                    .font(.system(DasksStyle.caption))
                    .foregroundStyle(DasksStyle.dim)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DarvisSpace.compact.value)
            DecisionButtons(
                small: true,
                links: [DecisionAction(card.secondary.title, accessibilityLabel: "\(card.title) · \(card.secondary.title)", action: later)],
                primary: DecisionAction(card.primary.title, accessibilityLabel: "\(card.title) · \(card.primary.title)", action: act),
                leading: { EmptyView() }, accessory: { EmptyView() })
        }
        .darvisPadding(.roomy)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .dasksGlass(radius: DarvisRadius.card.value)
        .accessibilityElement(children: .contain)
    }
}

private extension View {
    @ViewBuilder func homeDeckExit(_ close: @escaping () -> Void) -> some View {
        #if os(macOS)
        onExitCommand(perform: close)
        #else
        self
        #endif
    }
}
