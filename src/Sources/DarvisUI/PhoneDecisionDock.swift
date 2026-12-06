import SwiftUI
import DarvisCore

package enum QuickDecisionPolicy {
    package static func canQuickApprove(task: TaskRecord, item: DecisionItem, now: Date = Date()) -> Bool {
        guard !item.macOnly,
              task.status == .awaitingApproval,
              let approval = task.pendingApproval,
              approval.expiresAt > now,
              !approval.hidesFieldOnPhone,
              !approval.acceptsOnlyWholeDraft else { return false }
        return BubbleBar.isSafe(approval, project: task.projectPath)
    }
}

#if os(iOS)
public struct PhoneDecisionDock: View {
    @Bindable var model: DarvisViewModel
    @Bindable var inbox: AgentInboxModel
    var onJumpToTask: (UUID) -> Void
    var onOpenTasks: (() -> Void)?
    var onOpenDasks: ((String) -> Void)?

    @Bindable private var dasks = DasksTurnsModel.shared
    @State private var index = 0
    @State private var clockTick = Date()
    @Environment(\.colorScheme) private var scheme

    public init(
        model: DarvisViewModel,
        inbox: AgentInboxModel,
        onJumpToTask: @escaping (UUID) -> Void,
        onOpenTasks: (() -> Void)? = nil,
        onOpenDasks: ((String) -> Void)? = nil
    ) {
        self.model = model
        self.inbox = inbox
        self.onJumpToTask = onJumpToTask
        self.onOpenTasks = onOpenTasks
        self.onOpenDasks = onOpenDasks
    }

    private var snapshot: DecisionTray.Snapshot {
        DecisionTray.snapshot(.init(
            tasks: model.tasks,
            asks: inbox.asks,
            sessions: inbox.summary.waiting,
            dasks: DarvisProfile.isGuest ? [] : dasks.turns,
            now: clockTick
        ))
    }

    private var activeIndex: Int {
        guard !snapshot.items.isEmpty else { return 0 }
        return min(max(index, 0), snapshot.items.count - 1)
    }

    private var currentItem: DecisionItem? {
        guard !snapshot.items.isEmpty else { return nil }
        return snapshot.items[activeIndex]
    }

    private var canActInline: Bool {
        model.reachesMac && !model.isBusy && !model.isListening
    }

    public var body: some View {
        let tray = snapshot
        let hasReceipt = inbox.receipt != nil
        if tray.hasWaiting || hasReceipt {
            VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
                if tray.hasWaiting, let item = currentItem {
                    dockCard(tray: tray, item: item)
                }
                if let receipt = inbox.receipt {
                    AgentDecisionReceiptRow(receipt: receipt, insetsHorizontally: false)
                        .background(
                            RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
                                .fill(DarvisTheme.cardFill(for: scheme))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous)
                                .strokeBorder(Color.primary.opacity(DarvisOpacity.edge.value), lineWidth: 1)
                        )
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, DarvisTheme.horizontalPadding)
            .darvisPadding(.bottom, .compact)
            .task(id: tray.nextExpiry) {
                guard let expiry = tray.nextExpiry else { return }
                let delay = max(0.05, expiry.timeIntervalSinceNow + 0.05) // pattern-ok:
                try? await Task.sleep(for: .seconds(delay))
                clockTick = Date()
            }
            .onChange(of: tray.items.map(\.id)) { _, ids in
                if ids.isEmpty { index = 0 }
                else if index >= ids.count { index = ids.count - 1 }
            }
            .onChange(of: model.taskFlags) { _, _ in clockTick = Date() }
            .onChange(of: inbox.asks.count) { _, _ in clockTick = Date() }
        }
    }

    private func dockCard(tray: DecisionTray.Snapshot, item: DecisionItem) -> some View {
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            dockHeader(tray: tray)
            switch item.source {
            case .agentAsk(let ask):
                AgentAskRow(inbox: inbox, ask: ask, insetsHorizontally: false)
            default:
                standardRow(item)
            }
        }
        .darvisPadding(.vertical, .compact)
        .background(
            RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous)
                .fill(DarvisTheme.cardFill(for: scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous)
                .strokeBorder(DarvisTheme.attention(for: scheme).opacity(DarvisOpacity.line.value), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("결재함")
    }

    private func dockHeader(tray: DecisionTray.Snapshot) -> some View {
        HStack(spacing: DarvisSpace.compact.value) {
            Circle()
                .fill(DarvisTheme.attention(for: scheme))
                .frame(width: 8, height: 8) // design-ok:
                .accessibilityHidden(true)
            Text(verbatim: "결재함 · \(tray.count)")
                .darvisFont(.caption, weight: .semibold)
                .foregroundStyle(DarvisTheme.attention(for: scheme))
            Spacer(minLength: 0)
            if tray.items.count > 1 {
                HStack(spacing: DarvisSpace.tight.value) {
                    Button { step(-1, count: tray.items.count) } label: {
                        Image(systemName: "chevron.left")
                            .frame(minWidth: DarvisSpace.section.value, minHeight: DarvisSpace.section.value)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("이전 항목")
                    Text(verbatim: "\(activeIndex + 1)/\(tray.items.count)")
                        .monospacedDigit()
                    Button { step(1, count: tray.items.count) } label: {
                        Image(systemName: "chevron.right")
                            .frame(minWidth: DarvisSpace.section.value, minHeight: DarvisSpace.section.value)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("다음 항목")
                }
                .darvisFont(.caption)
                .foregroundStyle(.darvisSecondary)
                if let onOpenTasks {
                    Button("목록", action: onOpenTasks)
                        .buttonStyle(.plain)
                        .darvisFont(.caption, weight: .medium)
                        .foregroundStyle(.darvisSecondary)
                        .accessibilityLabel("작업 목록 열기")
                }
            }
        }
        .darvisPadding(.horizontal, .regular)
    }

    private func standardRow(_ item: DecisionItem) -> some View {
        let approvalTask = approvalTask(for: item)
        let inputTask = inputTask(for: item)
        let choices = inputTask?.pendingInput.flatMap(NotchDecisionTray.inlineChoices(for:))
        let quickApprove = approvalTask.map { QuickDecisionPolicy.canQuickApprove(task: $0, item: item, now: clockTick) } ?? false
        let openSecondary = quickApprove || choices != nil

        return VStack(alignment: .leading, spacing: DarvisSpace.tight.value) {
            HStack(spacing: DarvisSpace.compact.value) {
                Text(verbatim: item.badge)
                    .darvisFont(.caption, weight: .semibold)
                    .foregroundStyle(DarvisTheme.attention(for: scheme))
                    .lineLimit(1)
                if !item.context.isEmpty {
                    Text(verbatim: item.context)
                        .darvisFont(.caption)
                        .foregroundStyle(.darvisSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if item.macOnly {
                    Text("Mac 확인")
                        .darvisFont(.caption)
                        .foregroundStyle(.darvisSecondary)
                }
            }
            Text(verbatim: item.title)
                .darvisFont(.body, weight: .semibold)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !item.detail.isEmpty {
                Text(verbatim: item.detail)
                    .darvisFont(.callout)
                    .foregroundStyle(.darvisSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let recommendation = item.recommendation, !recommendation.isEmpty {
                Text(verbatim: recommendation)
                    .darvisFont(.caption, weight: .medium)
                    .foregroundStyle(DarvisTheme.success(for: scheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let inputTask, let choices {
                HStack(spacing: DarvisSpace.compact.value) {
                    ForEach(choices.options, id: \.label) { option in
                        Button {
                            PhoneHaptics.play(.sent)
                            model.answer(task: inputTask, answers: [choices.questionID: option.label])
                        } label: {
                            Text(verbatim: option.label)
                                .darvisFont(.callout, weight: .semibold)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .darvisPadding(.horizontal, .compact)
                                .frame(minHeight: DarvisTarget.minimum)
                                .background(
                                    RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                                        .fill(Color.primary.opacity(DarvisOpacity.line.value))
                                )
                        }
                        .buttonStyle(.darvisPress)
                        .disabled(!canActInline || model.answeringTaskID == inputTask.id)
                    }
                }
            }
            HStack(spacing: DarvisSpace.compact.value) {
                Button("열기") { open(item) }
                    .buttonStyle(.darvisPress)
                    .darvisFont(.callout, weight: .semibold)
                    .foregroundStyle(openSecondary ? AnyShapeStyle(.darvisSecondary) : AnyShapeStyle(DarvisTheme.onAccent(for: scheme)))
                    .darvisPadding(.horizontal, .regular)
                    .frame(minHeight: DarvisTarget.minimum)
                    .background(
                        RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                            .fill(openSecondary ? Color.primary.opacity(DarvisOpacity.line.value) : DarvisTheme.accent(for: scheme))
                    )
                    .accessibilityLabel("\(item.title) 열기")
                Spacer(minLength: 0)
                if quickApprove, let approvalTask {
                    Button("거절") {
                        PhoneHaptics.play(.sent)
                        model.decideApproval(task: approvalTask, decision: .decline, wholeDraft: false)
                    }
                    .buttonStyle(.darvisPress)
                    .darvisFont(.callout, weight: .semibold)
                    .foregroundStyle(.primary)
                    .darvisPadding(.horizontal, .regular)
                    .frame(minHeight: DarvisTarget.minimum)
                    .background(
                        RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                            .fill(Color.primary.opacity(DarvisOpacity.line.value))
                    )
                    .disabled(!canActInline || model.decidingTaskID == approvalTask.id)

                    Button("허용") {
                        PhoneHaptics.play(.sent)
                        model.decideApproval(task: approvalTask, decision: .accept, wholeDraft: false)
                    }
                    .buttonStyle(.darvisPress)
                    .darvisFont(.callout, weight: .semibold)
                    .foregroundStyle(DarvisTheme.onAccent(for: scheme))
                    .darvisPadding(.horizontal, .roomy)
                    .frame(minHeight: DarvisTarget.minimum)
                    .background(
                        RoundedRectangle(cornerRadius: DarvisRadius.control.value, style: .continuous)
                            .fill(DarvisTheme.accent(for: scheme))
                    )
                    .disabled(!canActInline || model.decidingTaskID == approvalTask.id)
                }
            }
        }
        .darvisPadding(.horizontal, .regular)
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

    private func step(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            index = (activeIndex + delta + count) % count
        }
    }

    private func open(_ item: DecisionItem) {
        switch item.source {
        case .taskApproval(let id), .taskInput(let id), .missionPerson(let id):
            onJumpToTask(id)
        case .dasksTurn(let cardID):
            onOpenDasks?(cardID)
        case .agentSession, .goal:
            onOpenTasks?()
        case .agentAsk:
            break
        }
    }
}
#endif
