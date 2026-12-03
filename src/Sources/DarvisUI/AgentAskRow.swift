import SwiftUI
import DarvisCore

package struct AgentAskRow: View {
    @Bindable var inbox: AgentInboxModel
    var ask: AgentInbox.Ask?
    var insetsHorizontally = true
    @State private var sending = false
    @State private var page = 0
    @Environment(\.colorScheme) private var scheme

    package init(inbox: AgentInboxModel, ask: AgentInbox.Ask? = nil, insetsHorizontally: Bool = true) {
        self.inbox = inbox; self.ask = ask; self.insetsHorizontally = insetsHorizontally
    }

    package static let height: CGFloat = 92
    package static let decisionHeight: CGFloat = 136

    package static func height(_ ask: AgentInbox.Ask?) -> CGFloat { ask?.isDecision == true ? decisionHeight : height }

    package static func front(_ asks: [AgentInbox.Ask]) -> AgentInbox.Ask? { asks.first { !$0.isDecision } ?? asks.first }

    package var body: some View {
        if let ask {
            if ask.isDecision { decisionCard(ask, position: nil) } else { permissionRow(ask, more: 0) }
        } else if let permission = inbox.asks.first(where: { !$0.isDecision }) {
            permissionRow(permission, more: inbox.asks.count - 1)
        } else {
            let decisions = inbox.asks.filter(\.isDecision)
            if !decisions.isEmpty {
                let index = min(page, decisions.count - 1)
                decisionCard(decisions[index], position: decisions.count > 1 ? (index, decisions.count) : nil)
                    .id(decisions[index].id)
                    .transition(.opacity)
            }
        }
    }

    private func turn(_ step: Int, count: Int) {
        withAnimation(.easeOut(duration: 0.2)) { page = (min(page, count - 1) + step + count) % count }
    }

    private func permissionRow(_ ask: AgentInbox.Ask, more: Int) -> some View {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                HStack(spacing: DarvisSpace.compact.value) {
                    Circle().fill(DarvisTheme.attention(for: scheme)).frame(width: 8, height: 8)  // design-ok:
                        .accessibilityHidden(true)
                    Text(verbatim: Self.title(ask))
                        .font(.system(size: DarvisTextSize.body.value, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                    Text(verbatim: Self.source(ask, more: more))
                        .font(.system(size: DarvisTextSize.callout.value))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if let notice = inbox.notice {
                        Text(verbatim: notice).font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.white.opacity(0.5))
                    }
                }
                let detail = Text(verbatim: ask.detail.isEmpty ? ask.tool : ask.detail)
                    .font(.system(size: DarvisTextSize.callout.value, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(ask.detail)
                if ask.macOnly == true && ask.detail == SecretText.Strict.hiddenLine {
                    HStack(spacing: DarvisSpace.compact.value) {
                        detail
                        Text("Mac에서 확인").font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.white.opacity(0.6))
                    }
                } else {
                    DecisionButtons(small: true,
                                    secondary: [DecisionAction("거절", accessibilityLabel: "거절 · \(ask.folderName) \(ask.tool)") { send(ask, .deny) }],
                                    primary: DecisionAction("허용", accessibilityLabel: "이번 한 번 허용 · \(ask.folderName) \(ask.tool)") { send(ask, .allow) },
                                    leading: { detail })
                        .wrapping(false)
                        .disabled(sending)
                }
            }
            .padding(.horizontal, insetsHorizontally ? DarvisTheme.notchInset : DarvisSpace.regular.value)
            .padding(.vertical, DarvisSpace.compact.value)
            .frame(minHeight: Self.height)
            .accessibilityElement(children: .contain)
    }

    private func decisionCard(_ ask: AgentInbox.Ask, position: (index: Int, count: Int)?) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Text("결정").font(.system(size: DarvisTextSize.caption.value, weight: .semibold))
                    .foregroundStyle(DarvisTheme.attention(for: scheme))
                Text(verbatim: Self.source(ask, more: 0))
                    .font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let notice = inbox.notice {
                    Text(verbatim: notice).font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.white.opacity(0.5))
                }
                if let position {
                    HStack(spacing: DarvisSpace.tight.value) {
                        Button { turn(-1, count: position.count) } label: { Image(systemName: "chevron.left") }
                            .buttonStyle(.plain).accessibilityLabel("이전 결정")
                        Text(verbatim: "\(position.index + 1)/\(position.count)").monospacedDigit()
                        Button { turn(1, count: position.count) } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(.plain).accessibilityLabel("다음 결정")
                    }
                    .font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.white.opacity(0.7))
                }
            }
            Text(verbatim: ask.title ?? ask.tool)
                .font(.system(size: DarvisTextSize.body.value, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !ask.detail.isEmpty {
                Text(verbatim: ask.detail).font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1).truncationMode(.tail).help(ask.detail)
            }
            if ask.macOnly == true && ask.detail == SecretText.Strict.hiddenLine {
                Text("Mac에서 확인").font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.white.opacity(0.6))
            } else {
                DecisionButtons(small: true,
                                secondary: [DecisionAction("거절", accessibilityLabel: "거절 · \(ask.title ?? ask.tool)") { send(ask, .deny) }],
                                primary: DecisionAction("허용", accessibilityLabel: "허용 · \(ask.title ?? ask.tool)") { send(ask, .allow) },
                                leading: {
                                    Text(verbatim: ask.tool)
                                        .font(.system(size: DarvisTextSize.caption.value, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                                        .darvisPadding(.horizontal, .tight).darvisPadding(.vertical, .hairline)
                                        .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: DarvisRadius.chip.value))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                })
                    .wrapping(false)
                    .disabled(sending)
            }
        }
        .darvisPadding(.regular)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).stroke(.white.opacity(0.08)))
        .padding(.horizontal, insetsHorizontally ? DarvisTheme.notchInset : DarvisSpace.regular.value)
        .padding(.vertical, DarvisSpace.compact.value)
        .frame(minHeight: Self.decisionHeight)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: DarvisSpace.loose.value).onEnded { drag in
            guard let position, abs(drag.translation.width) > abs(drag.translation.height) else { return }
            turn(drag.translation.width < 0 ? 1 : -1, count: position.count)
        })
        .accessibilityElement(children: .contain)
    }

    package static func title(_ ask: AgentInbox.Ask) -> String {
        if let title = ask.title { return "결정 필요 · \(title)" }
        return "\(ask.tool) \(StatusWord.awaitingApproval)"
    }

    package static func source(_ ask: AgentInbox.Ask, more: Int) -> String {
        let base = "\(ask.folderName) · \(ask.agent.name)"
        return more > 0 ? base + " · 외 \(more)개" : base
    }

    private func send(_ ask: AgentInbox.Ask, _ decision: AgentInbox.Decision) {
        sending = true
        Task { @MainActor in
            await inbox.answer(ask, decision)
            sending = false
        }
    }
}

package struct AgentDecisionReceiptRow: View {
    let receipt: AgentInboxModel.Receipt
    var insetsHorizontally = true
    @Environment(\.colorScheme) private var scheme
    package init(receipt: AgentInboxModel.Receipt, insetsHorizontally: Bool = true) {
        self.receipt = receipt; self.insetsHorizontally = insetsHorizontally
    }
    package static let height: CGFloat = 32

    package var body: some View {
        HStack(spacing: DarvisSpace.tight.value) {
            if receipt.allowed {
                Image(systemName: "checkmark").foregroundStyle(DarvisTheme.success(for: scheme)).accessibilityHidden(true)
            }
            Text(verbatim: receipt.line).foregroundStyle(.white.opacity(0.55)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .font(.system(size: DarvisTextSize.callout.value))
        .padding(.horizontal, insetsHorizontally ? DarvisTheme.notchInset : DarvisSpace.regular.value)
        .frame(minHeight: Self.height)
        .accessibilityElement(children: .combine)
    }
}
