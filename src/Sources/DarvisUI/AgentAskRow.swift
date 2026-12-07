import SwiftUI
import DarvisCore

package struct AgentAskRow: View {
    @Bindable var inbox: AgentInboxModel
    var ask: AgentInbox.Ask?
    var insetsHorizontally = true
    @State private var sendingIDs: Set<String> = []
    @State private var page = 0
    @State private var opened: String?
    @Environment(\.colorScheme) private var scheme

    package init(inbox: AgentInboxModel, ask: AgentInbox.Ask? = nil, insetsHorizontally: Bool = true, openedFullView: String? = nil) {
        self.inbox = inbox; self.ask = ask; self.insetsHorizontally = insetsHorizontally
        _opened = State(initialValue: openedFullView)
    }

    package static let height: CGFloat = 92
    package static let fullViewHeight: CGFloat = 220

    package static func phoneCopy(_ ask: AgentInbox.Ask) -> Bool {
        ask.macOnly == true && (ask.detail == SecretText.Strict.hiddenLine || ask.detail == AgentInbox.fullViewLine)
    }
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
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(verbatim: Self.source(ask, more: more))
                        .font(.system(size: DarvisTextSize.callout.value))
                        .foregroundStyle(.primary.opacity(DarvisOpacity.half.value))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if let notice = inbox.notice {
                        Text(verbatim: notice).font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.primary.opacity(DarvisOpacity.half.value))
                    }
                    if Self.needsFullView(ask) {
                        Button(opened == ask.id ? "접기" : "전체 보기") {
                            withAnimation(.easeOut(duration: 0.15)) { opened = opened == ask.id ? nil : ask.id }
                        }
                        .buttonStyle(.darvisLink(small: false, tint: DarvisTheme.attention(for: scheme)))
                        .accessibilityLabel(opened == ask.id ? "전체 입력 접기" : "전체 입력 보기 · \(ask.tool)")
                    }
                }
                if Self.needsFullView(ask), opened == ask.id, let input = ask.input { fullInput(input) }
                let detail = Self.commandLine(ask.detail.isEmpty ? ask.tool : ask.detail)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(ask.detail)
                if Self.phoneCopy(ask) {
                    HStack(spacing: DarvisSpace.compact.value) {
                        detail
                        Text("Mac에서 확인").font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.primary.opacity(DarvisOpacity.secondary.value))
                    }
                } else {
                    let deny = DecisionAction("거절", accessibilityLabel: "거절 · \(ask.folderName) \(ask.tool)") { send(ask, .deny) }
                    let allow = DecisionAction("허용", accessibilityLabel: "이번 한 번 허용 · \(ask.folderName) \(ask.tool)",
                                               isEnabled: !Self.needsFullView(ask) || opened == ask.id) { send(ask, .allow) }
                    let line = ask.detail.isEmpty ? ask.tool : ask.detail
                    ViewThatFits(in: .horizontal) {
                        DecisionButtons(small: true, secondary: [deny], primary: allow, leading: {
                            Self.commandLine(line)
                                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        })
                        .wrapping(false)
                        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                            Self.commandLine(line)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                            DecisionButtons(small: true, secondary: [deny], primary: allow, leading: { Spacer(minLength: 0) })
                                .wrapping(false)
                        }
                    }
                    .disabled(sendingIDs.contains(ask.id))
                    if let hint = Self.allowHint(ask, opened: opened) {
                        Text(verbatim: hint)
                            .font(.system(size: DarvisTextSize.callout.value))
                            .foregroundStyle(.primary.opacity(DarvisOpacity.half.value))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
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
                Text(ask.isQuestion ? "질문" : "결정").font(.system(size: DarvisTextSize.caption.value, weight: .semibold))
                    .foregroundStyle(DarvisTheme.attention(for: scheme))
                Text(verbatim: Self.source(ask, more: 0))
                    .font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.primary.opacity(DarvisOpacity.half.value))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let notice = inbox.notice {
                    Text(verbatim: notice).font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.primary.opacity(DarvisOpacity.half.value))
                }
                if let position {
                    HStack(spacing: DarvisSpace.hairline.value) {
                        Button { turn(-1, count: position.count) } label: { Image(systemName: "chevron.left") }
                            .buttonStyle(.darvisIcon(size: DarvisSpace.loose.value, hitWidth: DarvisTarget.compactMac, hitHeight: DarvisTarget.compactMac))
                            .accessibilityLabel("이전 결정")
                        Text(verbatim: "\(position.index + 1)/\(position.count)").monospacedDigit()
                        Button { turn(1, count: position.count) } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(.darvisIcon(size: DarvisSpace.loose.value, hitWidth: DarvisTarget.compactMac, hitHeight: DarvisTarget.compactMac))
                            .accessibilityLabel("다음 결정")
                    }
                    .font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.primary.opacity(DarvisOpacity.secondary.value))
                }
            }
            Text(verbatim: ask.title ?? ask.tool)
                .font(.system(size: DarvisTextSize.body.value, weight: .semibold)).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !ask.detail.isEmpty {
                Text(verbatim: ask.detail).font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.primary.opacity(DarvisOpacity.secondary.value))
                    .lineLimit(1).truncationMode(.tail).help(ask.detail)
            }
            if Self.phoneCopy(ask) {
                Text("Mac에서 확인").font(.system(size: DarvisTextSize.callout.value)).foregroundStyle(.primary.opacity(DarvisOpacity.secondary.value))
            } else if ask.isQuestion {
                questionControls(ask)
            } else {
                DecisionButtons(small: true,
                                secondary: [DecisionAction("거절", accessibilityLabel: "거절 · \(ask.title ?? ask.tool)") { send(ask, .deny) }],
                                primary: DecisionAction("허용", accessibilityLabel: "허용 · \(ask.title ?? ask.tool)") { send(ask, .allow) },
                                leading: {
                                    Text(verbatim: ask.tool)
                                        .font(.system(size: DarvisTextSize.caption.value, design: .monospaced))
                                        .foregroundStyle(.primary.opacity(DarvisOpacity.secondary.value)).lineLimit(1)
                                        .darvisPadding(.horizontal, .tight).darvisPadding(.vertical, .hairline)
                                        .background(.primary.opacity(DarvisOpacity.wash.value), in: RoundedRectangle(cornerRadius: DarvisRadius.chip.value))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                })
                    .wrapping(false)
                    .disabled(sendingIDs.contains(ask.id))
            }
        }
        .darvisPadding(.regular)
        .background(.primary.opacity(DarvisOpacity.wash.value), in: RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).stroke(.primary.opacity(DarvisOpacity.edge.value)))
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

    private static func commandLine(_ line: String) -> some View {
        Text(verbatim: line)
            .font(.system(size: DarvisTextSize.callout.value, design: .monospaced))
            .foregroundStyle(.primary.opacity(DarvisOpacity.secondary.value))
    }

    package static func needsFullView(_ ask: AgentInbox.Ask) -> Bool { ask.fullView == true && ask.input != nil }

    package static let fullViewHint = "전체 보기 후 허용"

    package static func allowHint(_ ask: AgentInbox.Ask, opened: String?) -> String? {
        needsFullView(ask) && opened != ask.id ? fullViewHint : nil
    }

    private func fullInput(_ input: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                ForEach(Array(AgentInbox.fullFields(input).enumerated()), id: \.offset) { _, field in
                    Text(verbatim: field.key)
                        .font(.system(size: DarvisTextSize.caption.value, weight: .semibold))
                        .foregroundStyle(.primary.opacity(DarvisOpacity.half.value))
                    Text(verbatim: field.value)
                        .font(.system(size: DarvisTextSize.callout.value, design: .monospaced))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .darvisPadding(.compact)
        }
        .frame(maxHeight: Self.fullViewHeight)
        .background(.primary.opacity(DarvisOpacity.wash.value), in: RoundedRectangle(cornerRadius: DarvisRadius.control.value))
        .accessibilityLabel("전체 입력")
    }

    package static func title(_ ask: AgentInbox.Ask) -> String {
        if let title = ask.title { return ask.isQuestion ? "질문 · \(title)" : "결정 필요 · \(title)" }
        return "\(ask.tool) \(StatusWord.awaitingApproval)"
    }

    package static func source(_ ask: AgentInbox.Ask, more: Int) -> String {
        let base = "\(ask.folderName) · \(ask.agent.name)"
        return more > 0 ? base + " · 외 \(more)개" : base
    }

    private func questionControls(_ ask: AgentInbox.Ask) -> some View {
        let draftBinding = Binding<String>(
            get: { inbox.questionDrafts[ask.id] ?? "" },
            set: { inbox.questionDrafts[ask.id] = $0 }
        )
        let trimmedDraft = draftBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            if let options = ask.options, !options.isEmpty {
                VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                    ForEach(options, id: \.self) { option in
                        Button {
                            send(ask, .allow, text: option)
                        } label: {
                            Text(verbatim: option)
                                .font(.system(size: DarvisTextSize.callout.value, weight: .medium))
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .darvisPadding(.horizontal, .compact)
                                .darvisPadding(.vertical, .tight)
                                .background(.primary.opacity(DarvisOpacity.wash.value),
                                            in: RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                                    .stroke(.primary.opacity(DarvisOpacity.edge.value)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(option) · \(ask.title ?? ask.tool)")
                    }
                }
            }
            if ask.allowFreeform == true {
                let answerTooLong = trimmedDraft.count > AgentInbox.maxAnswerCharacters
                    || trimmedDraft.utf8.count > AgentInbox.maxAnswerUTF8Bytes
                VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                    HStack(spacing: DarvisSpace.compact.value) {
                        TextField("답변 입력", text: draftBinding)
                            .textFieldStyle(.plain)
                            .font(.system(size: DarvisTextSize.callout.value))
                            .darvisPadding(.horizontal, .compact)
                            .darvisPadding(.vertical, .tight)
                            .background(.primary.opacity(DarvisOpacity.wash.value),
                                        in: RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
                            .onSubmit {
                                guard !trimmedDraft.isEmpty, !answerTooLong else { return }
                                send(ask, .allow, text: trimmedDraft)
                            }
                        Button("보내기") {
                            guard !trimmedDraft.isEmpty, !answerTooLong else { return }
                            send(ask, .allow, text: trimmedDraft)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: DarvisTextSize.callout.value, weight: .semibold))
                        .foregroundStyle(DarvisTheme.accent(for: scheme))
                        .disabled(trimmedDraft.isEmpty || answerTooLong)
                    }
                    if answerTooLong {
                        Text(verbatim: "답변 길이 초과 (최대 \(AgentInbox.maxAnswerCharacters)자 · \(AgentInbox.maxAnswerUTF8Bytes)B)")
                            .font(.system(size: DarvisTextSize.caption.value))
                            .foregroundStyle(DarvisTheme.error(for: scheme))
                    }
                }
            }
            HStack(spacing: DarvisSpace.compact.value) {
                Text(verbatim: ask.tool)
                    .font(.system(size: DarvisTextSize.caption.value, design: .monospaced))
                    .foregroundStyle(.primary.opacity(DarvisOpacity.secondary.value)).lineLimit(1)
                    .darvisPadding(.horizontal, .tight).darvisPadding(.vertical, .hairline)
                    .background(.primary.opacity(DarvisOpacity.wash.value), in: RoundedRectangle(cornerRadius: DarvisRadius.chip.value))
                Spacer(minLength: 0)
                Button("취소") { send(ask, .deny) }
                    .buttonStyle(.plain)
                    .font(.system(size: DarvisTextSize.callout.value))
                    .foregroundStyle(.primary.opacity(DarvisOpacity.secondary.value))
                    .accessibilityLabel("취소 · \(ask.title ?? ask.tool)")
            }
        }
        .disabled(sendingIDs.contains(ask.id))
    }

    private func send(_ ask: AgentInbox.Ask, _ decision: AgentInbox.Decision, text: String? = nil) {
        guard sendingIDs.insert(ask.id).inserted else { return }
        Task { @MainActor in
            _ = await inbox.answer(ask, decision, text: text)
            sendingIDs.remove(ask.id)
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
            Text(verbatim: receipt.line).foregroundStyle(.primary.opacity(DarvisOpacity.half.value)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .font(.system(size: DarvisTextSize.callout.value))
        .padding(.horizontal, insetsHorizontally ? DarvisTheme.notchInset : DarvisSpace.regular.value)
        .frame(minHeight: Self.height)
        .accessibilityElement(children: .combine)
    }
}
