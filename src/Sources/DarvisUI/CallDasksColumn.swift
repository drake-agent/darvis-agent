#if os(macOS)
import SwiftUI
import DarvisCore

package struct CallDasksColumn: View {
    @Bindable var model: DarvisViewModel
    @Bindable var call: CallWindowState
    @Bindable var dasks: DasksTurnsModel
    @Bindable var offers: PlateOfferDesk

    package init(model: DarvisViewModel, call: CallWindowState, dasks: DasksTurnsModel = .shared, offers: PlateOfferDesk = .shared) {
        self.model = model; self.call = call; self.dasks = dasks; self.offers = offers
    }

    package var body: some View {
        Group {
            if !dasks.enabled || !call.agentMode {
                CallHeardColumn(call: call)
            } else if dasks.listOpen {
                DasksTurnPanel(model: dasks, onBack: { dasks.listOpen = false }, onAskAll: askFromTop, reportsVoiceView: true)
                    .background(CallPalette.panel)
            } else {
                VStack(spacing: 0) {
                    CallHeardColumn(call: call)
                        .overlay(alignment: .topTrailing) {
                            DasksTurnsChip(model: dasks) { dasks.listOpen = true }.padding(.top, 52).darvisPadding(.trailing, .roomy)  // design-ok:
                        }
                    if let offer = offers.current {
                        PlateOfferCard(desk: offers, offer: offer, compact: true).darvisPadding(.horizontal, .regular).darvisPadding(.top, .regular)
                    }
                    if let turn = dasks.focused {
                        DasksDecisionCard(model: dasks, turn: turn, compact: true).darvisPadding(.regular)
                    }
                }
            }
        }
        .onChange(of: call.sentCount) { _, _ in fillDraftFromVoice() }
        .dasksPolling(dasks, shown: dasks.enabled && call.agentMode)
    }

    private func askFromTop() {
        guard let first = dasks.turns.first else { return }
        dasks.focus(first)
        dasks.listOpen = false
        model.sendHandsFree(dasks.askPrompt(first), shown: nil)
    }

    private func fillDraftFromVoice() {
        guard let line = call.heard.last(where: { if case .sent = $0.state { return true }; return false }) else { return }
        dasks.fillFromVoice(line.text, agentMode: call.agentMode)
    }
}
#endif
