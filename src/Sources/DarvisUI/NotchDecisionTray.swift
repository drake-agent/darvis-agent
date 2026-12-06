import SwiftUI
import DarvisCore

package struct NotchDecisionTray: View {
    static let expandedListMaxHeight: CGFloat = 180 // design-ok:

    let snapshot: DecisionTray.Snapshot
    @Bindable var model: DarvisViewModel
    @Bindable var inbox: AgentInboxModel
    let offers: PlateOfferDesk?
    let selectedTaskID: UUID?
    let onSelectTask: (UUID) -> Void
    let onOpenDasks: ((String) -> Void)?
    let onOpenGoal: ((UUID) -> Void)?
    let onOpenSession: ((AgentInbox.Session) -> Void)?

    @State private var index = 0
    @State private var listExpanded = false
    @State private var expandedApprovalID: UUID?
    @Environment(\.colorScheme) private var scheme

    package init(
        snapshot: DecisionTray.Snapshot,
        model: DarvisViewModel,
        inbox: AgentInboxModel,
        offers: PlateOfferDesk? = nil,
        selectedTaskID: UUID? = nil,
        onSelectTask: @escaping (UUID) -> Void,
        onOpenDasks: ((String) -> Void)? = nil,
        onOpenGoal: ((UUID) -> Void)? = nil,
        onOpenSession: ((AgentInbox.Session) -> Void)? = nil
    ) {
        self.snapshot = snapshot
        self.model = model
        self.inbox = inbox
        self.offers = offers
        self.selectedTaskID = selectedTaskID
        self.onSelectTask = onSelectTask
        self.onOpenDasks = onOpenDasks
        self.onOpenGoal = onOpenGoal
        self.onOpenSession = onOpenSession
    }

    package static func inlineChoices(for request: CodexInputRequest) -> (questionID: String, options: [CodexInputOption])? {
        guard request.questions.count == 1,
              let question = request.questions.first,
              (1...4).contains(question.options.count) else { return nil }
        return (question.id, question.options)
    }

    private var activeIndex: Int {
        guard !snapshot.items.isEmpty else { return 0 }
        return min(max(index, 0), snapshot.items.count - 1)
    }

    private var currentItem: DecisionItem? {
        guard !snapshot.items.isEmpty else { return nil }
        return snapshot.items[activeIndex]
    }

    private var showsContent: Bool {
        snapshot.hasWaiting || (snapshot.offer != nil && snapshot.offer?.needsAlex == false && offers != nil)
    }

    package var body: some View {
        if showsContent {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                header
                if listExpanded && snapshot.items.count > 1 {
                    expandedList
                } else if let item = currentItem {
                    card(for: item)
                        .id(item.id)
                        .transition(.opacity)
                } else if let offer = snapshot.offer, !offer.needsAlex, let offers {
                    PlateOfferCard(desk: offers, offer: offer, compact: true)
                }
            }
            .padding(.horizontal, DarvisTheme.notchInset)
            .darvisPadding(.vertical, .regular)
            .background(
                RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous)
                    .fill(DarvisTheme.notchSurface)
                    .padding(.horizontal, DarvisSpace.compact.value)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous)
                    .strokeBorder(.white.opacity(DarvisOpacity.edge.value), lineWidth: 1)
                    .padding(.horizontal, DarvisSpace.compact.value)
            )
            .darvisPadding(.bottom, .tight)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("결재함")
            .onChange(of: snapshot.items.map(\.id)) { _, ids in
                if ids.isEmpty { index = 0; listExpanded = false; expandedApprovalID = nil }
                else if index >= ids.count { index = ids.count - 1 }
            }
            .onChange(of: currentItem?.id) { _, _ in
                expandedApprovalID = nil
            }
        }
    }

    private var header: some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Circle()
                .fill(snapshot.hasWaiting ? DarvisTheme.attention(for: scheme) : DarvisTheme.accent(for: scheme))
                .frame(width: 8, height: 8) // design-ok:
                .accessibilityHidden(true)
            Text(verbatim: snapshot.hasWaiting ? "결재함 · \(snapshot.count)" : "제안")
                .font(.system(size: DarvisTextSize.caption.value, weight: .semibold))
                .foregroundStyle(snapshot.hasWaiting ? DarvisTheme.attention(for: scheme) : .white)
            if snapshot.quietCount > 0 {
                Text(verbatim: "· 자동 완료 \(snapshot.quietCount)")
                    .font(.system(size: DarvisTextSize.caption.value))
                    .foregroundStyle(.white.opacity(DarvisOpacity.disabled.value))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if snapshot.items.count > 1 {
                HStack(spacing: DarvisSpace.tight.value) {
                    Button { step(-1) } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("이전 항목")
                    Text(verbatim: "\(activeIndex + 1)/\(snapshot.items.count)")
                        .monospacedDigit()
                    Button { step(1) } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("다음 항목")
                }
                .font(.system(size: DarvisTextSize.caption.value))
                .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                Button(listExpanded ? "접기" : "목록") {
                    withAnimation(.easeOut(duration: 0.15)) { listExpanded.toggle() }
                }
                .buttonStyle(.plain)
                .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                .foregroundStyle(.white)
            }
        }
    }

    @ViewBuilder
    private func card(for item: DecisionItem) -> some View {
        switch item.source {
        case .agentAsk(let ask):
            AgentAskRow(inbox: inbox, ask: ask, insetsHorizontally: false)
        default:
            standardCard(item)
        }
    }

    private func standardCard(_ item: DecisionItem) -> some View {
        let approvalTask = approvalTask(for: item)
        let inputTask = inputTask(for: item)
        let choices = inputTask?.pendingInput.flatMap(Self.inlineChoices(for:))
        let approvalExpanded = approvalTask.map { expandedApprovalID == $0.id } ?? false

        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Text(verbatim: item.badge)
                    .font(.system(size: DarvisTextSize.caption.value, weight: .semibold))
                    .foregroundStyle(DarvisTheme.attention(for: scheme))
                    .lineLimit(1)
                if let deliverable = item.deliverableTitle, !deliverable.isEmpty {
                    Text(verbatim: deliverable)
                        .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                        .foregroundStyle(DarvisTheme.accent(for: scheme))
                        .darvisPadding(.horizontal, .tight)
                        .darvisPadding(.vertical, .hairline)
                        .background(
                            Capsule()
                                .fill(DarvisTheme.accent(for: scheme).opacity(DarvisOpacity.wash.value))
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if !item.context.isEmpty {
                    Text(verbatim: item.context)
                        .font(.system(size: DarvisTextSize.caption.value))
                        .foregroundStyle(.white.opacity(DarvisOpacity.half.value))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if item.macOnly {
                    Text("Mac 확인")
                        .font(.system(size: DarvisTextSize.caption.value))
                        .foregroundStyle(.white.opacity(DarvisOpacity.half.value))
                }
            }
            Text(verbatim: item.title)
                .font(.system(size: DarvisTextSize.body.value, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !item.detail.isEmpty {
                Text(verbatim: item.detail)
                    .font(.system(size: DarvisTextSize.callout.value))
                    .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
            if let recommendation = item.recommendation, !recommendation.isEmpty {
                Text(verbatim: recommendation)
                    .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                    .foregroundStyle(DarvisTheme.success(for: scheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let inputTask, let choices {
                inlineChoiceButtons(task: inputTask, questionID: choices.questionID, options: choices.options)
            }
            if approvalExpanded, let approvalTask, let approval = approvalTask.pendingApproval {
                CodexApprovalForm(
                    request: approval,
                    conversation: approvalTask.kind == .conversation,
                    agent: approvalTask.kind.codingAgent,
                    isEnabled: canActInline,
                    isSubmitting: model.decidingTaskID == approvalTask.id,
                    onDecision: { decision in
                        #if os(macOS)
                        model.decideApproval(task: approvalTask, decision: decision, wholeDraft: true)
                        #else
                        model.decideApproval(task: approvalTask, decision: decision, wholeDraft: false)
                        #endif
                    }
                )
            }
            HStack(spacing: DarvisSpace.compact.value) {
                let focused = isFocused(item)
                let quickApprove = approvalTask.map { QuickDecisionPolicy.canQuickApprove(task: $0, item: item) } ?? false
                if let approvalTask, !focused || approvalExpanded {
                    Button(approvalExpanded ? "접기" : "펼치기") {
                        withAnimation(.easeOut(duration: 0.15)) {
                            expandedApprovalID = approvalExpanded ? nil : approvalTask.id
                        }
                    }
                    .buttonStyle(.darvisPress)
                    .font(.system(size: DarvisTextSize.callout.value, weight: .semibold))
                    .foregroundStyle((approvalExpanded || quickApprove) ? Color.white.opacity(DarvisOpacity.secondary.value) : DarvisTheme.onAccent(for: .dark))
                    .darvisPadding(.horizontal, .regular)
                    .darvisPadding(.vertical, .tight)
                    .background(
                        RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                            .fill((approvalExpanded || quickApprove) ? .white.opacity(DarvisOpacity.line.value) : DarvisTheme.accent(for: .dark))
                    )
                    .accessibilityLabel(approvalExpanded ? "\(item.title) 접기" : "\(item.title) 펼치기")
                }
                if quickApprove, !approvalExpanded, let approvalTask {
                    Button("거절") {
                        model.decideApproval(task: approvalTask, decision: .decline, wholeDraft: true)
                    }
                    .buttonStyle(.darvisPress)
                    .font(.system(size: DarvisTextSize.callout.value, weight: .semibold))
                    .foregroundStyle(.white)
                    .darvisPadding(.horizontal, .regular)
                    .darvisPadding(.vertical, .tight)
                    .background(
                        RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                            .fill(.white.opacity(DarvisOpacity.line.value))
                    )
                    .disabled(!canActInline || model.decidingTaskID == approvalTask.id)

                    Button("허용") {
                        model.decideApproval(task: approvalTask, decision: .accept, wholeDraft: true)
                    }
                    .buttonStyle(.darvisPress)
                    .font(.system(size: DarvisTextSize.callout.value, weight: .semibold))
                    .foregroundStyle(DarvisTheme.onAccent(for: .dark))
                    .darvisPadding(.horizontal, .regular)
                    .darvisPadding(.vertical, .tight)
                    .background(
                        RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                            .fill(DarvisTheme.accent(for: .dark))
                    )
                    .disabled(!canActInline || model.decidingTaskID == approvalTask.id)
                }
                Spacer(minLength: 0)
                let secondaryStyle = focused || (approvalTask != nil && !focused) || choices != nil || quickApprove
                Button(focused ? "아래 확인" : "열기") { open(item) }
                    .buttonStyle(.darvisPress)
                    .font(.system(size: DarvisTextSize.callout.value, weight: .semibold))
                    .foregroundStyle(secondaryStyle ? Color.white.opacity(DarvisOpacity.secondary.value) : DarvisTheme.onAccent(for: .dark))
                    .darvisPadding(.horizontal, .regular)
                    .darvisPadding(.vertical, .tight)
                    .background(
                        RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                            .fill(secondaryStyle ? .white.opacity(DarvisOpacity.line.value) : DarvisTheme.accent(for: .dark))
                    )
                    .accessibilityLabel("\(item.title) 열기")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var canActInline: Bool {
        model.reachesMac && !model.isBusy && !model.isListening
    }

    private func approvalTask(for item: DecisionItem) -> TaskRecord? {
        guard case .taskApproval(let id) = item.source,
              let task = model.tasks.first(where: { $0.id == id }),
              task.status == .awaitingApproval, task.pendingApproval != nil else { return nil }
        return task
    }

    private func inputTask(for item: DecisionItem) -> TaskRecord? {
        guard case .taskInput(let id) = item.source,
              let task = model.tasks.first(where: { $0.id == id }),
              task.status == .awaitingInput, task.pendingInput != nil else { return nil }
        return task
    }

    private func inlineChoiceButtons(task: TaskRecord, questionID: String, options: [CodexInputOption]) -> some View {
        let disabled = !canActInline || model.answeringTaskID == task.id
        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            ForEach(options, id: \.label) { option in
                Button {
                    model.answer(task: task, answers: [questionID: option.label])
                } label: {
                    HStack(spacing: DarvisSpace.compact.value) {
                        Text(verbatim: option.label)
                            .font(.system(size: DarvisTextSize.callout.value, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if !option.description.isEmpty {
                            Text(verbatim: option.description)
                                .font(.system(size: DarvisTextSize.caption.value))
                                .foregroundStyle(.white.opacity(DarvisOpacity.half.value))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 0)
                    }
                    .darvisPadding(.horizontal, .compact)
                    .darvisPadding(.vertical, .tight)
                    .background(
                        RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                            .fill(.white.opacity(DarvisOpacity.line.value))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
                }
                .buttonStyle(.darvisPress)
                .disabled(disabled)
            }
        }
    }

    private var expandedList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
                ForEach(Array(snapshot.items.enumerated()), id: \.element.id) { offset, item in
                    Button {
                        index = offset
                        listExpanded = false
                        open(item)
                    } label: {
                        HStack(spacing: DarvisSpace.compact.value) {
                            Text(verbatim: item.badge)
                                .font(.system(size: DarvisTextSize.caption.value, weight: .semibold))
                                .foregroundStyle(DarvisTheme.attention(for: scheme))
                                .lineLimit(1)
                            if let deliverable = item.deliverableTitle, !deliverable.isEmpty {
                                Text(verbatim: deliverable)
                                    .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                                    .foregroundStyle(DarvisTheme.accent(for: scheme))
                                    .lineLimit(1)
                            }
                            Text(verbatim: item.title)
                                .font(.system(size: DarvisTextSize.callout.value, weight: .medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 0)
                            if !item.context.isEmpty {
                                Text(verbatim: item.context)
                                    .font(.system(size: DarvisTextSize.caption.value))
                                    .foregroundStyle(.white.opacity(DarvisOpacity.disabled.value))
                                    .lineLimit(1)
                            }
                        }
                        .darvisPadding(.vertical, .tight)
                        .darvisPadding(.horizontal, .compact)
                        .background(
                            RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                                .fill(.white.opacity(offset == activeIndex ? DarvisOpacity.line.value : DarvisOpacity.wash.value))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxHeight: Self.expandedListMaxHeight)
    }

    private func step(_ delta: Int) {
        guard !snapshot.items.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            index = (activeIndex + delta + snapshot.items.count) % snapshot.items.count
        }
    }

    private func isFocused(_ item: DecisionItem) -> Bool {
        switch item.source {
        case .taskApproval(let id), .taskInput(let id), .missionPerson(let id):
            return selectedTaskID == id
        default:
            return false
        }
    }

    private func open(_ item: DecisionItem) {
        switch item.source {
        case .taskApproval(let id), .taskInput(let id), .missionPerson(let id):
            onSelectTask(id)
        case .dasksTurn(let cardID):
            onOpenDasks?(cardID)
        case .goal(let id):
            onOpenGoal?(id)
        case .agentSession(let sessionID):
            if let session = inbox.summary.waiting.first(where: { $0.id == sessionID }) {
                onOpenSession?(session)
            } else {
                inbox.openFirst()
            }
        case .agentAsk:
            break
        }
    }
}

package struct NotchStarterChipsRow: View {
    @Bindable var model: DarvisViewModel

    package var body: some View {
        let chips = NotchStarterChips.suggestions(tasks: model.tasks)
        if !chips.isEmpty {
            HStack(spacing: DarvisSpace.compact.value) {
                ForEach(chips) { chip in
                    Button {
                        model.draft = chip.prompt
                    } label: {
                        Text(verbatim: chip.label)
                            .font(.system(size: DarvisTextSize.caption.value, weight: .medium))
                            .foregroundStyle(.white.opacity(DarvisOpacity.secondary.value))
                            .lineLimit(1)
                            .darvisPadding(.horizontal, .compact)
                            .darvisPadding(.vertical, .tight)
                            .background(
                                Capsule()
                                    .fill(.white.opacity(DarvisOpacity.wash.value))
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(.white.opacity(DarvisOpacity.line.value), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.darvisPress)
                    .accessibilityIdentifier("notch-starter-chip")
                }
            }
            .darvisPadding(.top, .compact)
            .darvisPadding(.horizontal, .regular)
        }
    }
}
